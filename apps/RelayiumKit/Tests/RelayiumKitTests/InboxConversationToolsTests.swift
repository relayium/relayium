#if os(macOS)
import XCTest
import SwiftUI
@testable import RelayiumAppKit

final class InboxConversationToolsTests: XCTestCase {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func received(_ urls: [URL]) -> InboxTimelineEntry {
        .received(taskID: "received", peerDeviceID: "peer", peerNameSnapshot: "Mac", kind: .files,
                  at: Date(), files: urls.map { .init(url: $0) }, byteCount: 5)
    }

    @MainActor
    func testPinsFavoritesAndRemindersAreLocalToTheAccountAndSurviveReopen() async throws {
        let name = "InboxLibraryTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let a = InboxLibrary(account: "a", defaults: defaults)
        let entry = received([try folder().appendingPathComponent("private.pdf")])
        a.togglePin("second")
        a.toggleFavorite(entry)
        a.remind("second", true)
        let other = InboxLibrary(account: "b", defaults: defaults)
        XCTAssertFalse(other.reminder("second"))
        XCTAssertFalse(other.pinned("second"))
        XCTAssertFalse(other.favorite(entry))
        let reopened = InboxLibrary(account: "a", defaults: defaults)
        let peers = ["first", "second", "third"].map { InboxConversationPeer(id: $0, candidate: nil, conversation: nil) }
        XCTAssertEqual(reopened.ordered(peers).map(\.id), ["second", "first", "third"])
        XCTAssertTrue(reopened.favorite(entry))
        XCTAssertTrue(reopened.reminder("second"))
        XCTAssertFalse(String(describing: defaults.persistentDomain(forName: name)).contains("private.pdf"))
        reopened.remind("second", false)
        reopened.togglePin("second")
        reopened.forget([entry.id])
        XCTAssertFalse(reopened.favorite(entry))
        XCTAssertFalse(reopened.reminder("second"))
        XCTAssertEqual(reopened.ordered(peers).map(\.id), peers.map(\.id))
    }

    @MainActor
    func testPastingUsesPrivateDraftStorageAndNeverDeletesChosenOriginals() async throws {
        let root = try folder()
        let original = root.appendingPathComponent("Screenshot-original.png")
        try Data([1, 2]).write(to: original)
        let draft = InboxConversationDraft(root: root, account: "account", peer: "device")
        draft.message = "keep"
        try draft.paste(files: [original], images: [Data([3, 4])])
        XCTAssertTrue(draft.validateFilesForSending())
        let pasted = try XCTUnwrap(draft.selection.roots.last)
        XCTAssertNotEqual(pasted, original)
        let attributes = try FileManager.default.attributesOfItem(atPath: pasted.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertThrowsError(try draft.paste(files: [root.appendingPathComponent("missing")], images: [Data([2])]))
        XCTAssertEqual(draft.selection.roots.count, 2)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: pasted.deletingLastPathComponent().path).count, 1)
        XCTAssertTrue(InboxConversationDraft(root: root, account: "other", peer: "device").selection.isEmpty)
        let restored = InboxConversationDraft(root: root, account: "account", peer: "device")
        XCTAssertEqual(restored.message, "keep")
        XCTAssertTrue(restored.validateFilesForSending())
        restored.committedFiles(revision: restored.selection.revision)
        XCTAssertFalse(FileManager.default.fileExists(atPath: pasted.path))
        XCTAssertEqual(try Data(contentsOf: original), Data([1, 2]))
        restored.retire()
        XCTAssertThrowsError(try restored.paste(images: [Data([1])]))
    }

    func testOnlyExplicitWebLinksPreserveLiteralMessageAndUnicode() {
        let text = "📎 示例 https://example.org/a?x=1&b=2 and http://example.net/path. " +
            "file:///tmp/example.txt relayium://open example.com https://user:pass@example.org " +
            "[literal](javascript:alert(1))"
        let value = InboxMessagePresentation.linkedText(text)
        XCTAssertEqual(String(value.characters), text)
        XCTAssertEqual(value.runs.compactMap { $0.link?.absoluteString },
                       ["https://example.org/a?x=1&b=2", "http://example.net/path"])
    }

    func testGalleryFollowsConversationOrderAndIndexesWithinBatch() throws {
        let urls = ["A.png", "B.pdf", "C.jpg"].map { URL(fileURLWithPath: "/tmp/" + $0) }
        let batch = received(urls)
        let other = InboxTimelineEntry.received(taskID: "other", peerDeviceID: "other",
            peerNameSnapshot: "", kind: .files, at: Date(), files: [.init(url: urls[0])], byteCount: 1)
        let sent = InboxTimelineEntry.sent(jobID: "sent", peerDeviceID: "peer", peerNameSnapshot: "",
            kind: .files, at: Date(), byteCount: 1, files: [.init(name: "D.png", size: 1)])
        let latest = InboxTimelineEntry.received(taskID: "next", peerDeviceID: "peer",
            peerNameSnapshot: "", kind: .files, at: Date(), files: [.init(url: urls[0])], byteCount: 1)
        let c = InboxConversation(peerDeviceID: "peer", peerNameSnapshot: "", entries: [latest, other, sent, batch])
        XCTAssertEqual(InboxImagePosition.ordered(in: c), [
            .init(entryID: batch.id, index: 0), .init(entryID: batch.id, index: 2),
            .init(entryID: latest.id, index: 0)
        ])
    }

    @MainActor
    func testDraftBadgeTracksBothChannelsAndNeverClearsANewerEdit() async throws {
        let root = try folder()
        let file = root.appendingPathComponent("doc.txt")
        try Data([42]).write(to: file)
        let draft = InboxConversationDraft(root: root, account: "a", peer: "p")
        XCTAssertFalse(draft.indicator.present)
        draft.message = "one"
        XCTAssertTrue(draft.indicator.present)
        let old = draft.edit
        draft.message = "two"
        draft.committedText(edit: old)
        XCTAssertTrue(draft.indicator.present)
        draft.selection.add([file])
        draft.committedText(edit: draft.edit)
        XCTAssertTrue(draft.indicator.present)
        XCTAssertTrue(InboxDraftIndicator(root: root, account: "a", peer: "p").present)
        XCTAssertFalse(InboxDraftIndicator(root: root, account: "b", peer: "p").present)
        XCTAssertFalse(InboxDraftIndicator(root: root, account: "a", peer: "P").present)
        draft.committedFiles(revision: draft.selection.revision)
        XCTAssertFalse(draft.indicator.present)
        XCTAssertFalse(InboxDraftIndicator(root: root, account: "a", peer: "p").present)
    }

    func testSearchIncludesLinksAndFiltersFilesWithoutLoadingBodies() throws {
        let root = try folder()
        let entry = received(["Plan.PDF", "Photo.png", "A.mov"].map { root.appendingPathComponent($0) })
        let hits = InboxHistoryHit.matches(entry, term: "p", mode: .files, kind: .image) {
            XCTFail("opened a body for file search"); return nil
        }
        XCTAssertEqual(hits.map(\.snippet), ["Photo.png"])
        XCTAssertEqual(hits.first?.file, 1)
        XCTAssertTrue(InboxFileKind.document.matches("Plan.PDF"))
        XCTAssertTrue(InboxFileKind.media.matches("A.mov"))
        let message = InboxTimelineEntry.sent(jobID: "job", peerDeviceID: "p", peerNameSnapshot: "",
                                             kind: .message, at: Date(), byteCount: 30)
        XCTAssertTrue(InboxHistoryHit.matches(message, term: "", mode: .files, kind: .all) {
            XCTFail("read a message in files-only view"); return nil
        }.isEmpty)
        let text = String(repeating: "消息", count: 400) + " https://example.org/Hello"
        let result = InboxHistoryHit.matches(message, term: "hello", mode: .search, kind: .all) { text }
        XCTAssertTrue(result.first?.snippet.contains("Hello") == true)
        XCTAssertLessThan(try XCTUnwrap(result.first).snippet.count, 145)
    }

    func testMacPreviewCannotSubstituteAnotherRootOrFollowLinks() throws {
        let root = try folder()
        let second = try folder()
        let url = root.appendingPathComponent("file.pdf")
        try Data([1, 2, 3, 4, 5]).write(to: url)
        let scope = InboxFolderAccess(url: root, bookmarking: SystemInboxFolderBookmarking(), started: false)
        let entry = received([url])
        let file = try XCTUnwrap(InboxLocalFiles(entry, index: 0, access: scope))
        XCTAssertEqual(file.urls, [url.resolvingSymlinksInPath()])
        XCTAssertNil(InboxLocalFiles(entry, index: 1, access: scope))
        let outside = second.appendingPathComponent("file.pdf")
        try Data([9]).write(to: outside)
        XCTAssertNil(InboxLocalFiles(received([outside]), index: nil, access: scope))
        try FileManager.default.removeItem(at: url)
        XCTAssertNil(InboxLocalFiles(entry, index: 0, access: scope))
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: outside)
        XCTAssertNil(InboxLocalFiles(entry, index: 0, access: scope))
        XCTAssertNil(InboxLocalFiles(received([url, outside]), index: nil, access: scope))
    }

    func testReselectAndReviewCheckTheContentBeforeStaging() throws {
        let root = try folder()
        let item = root.appendingPathComponent("report.pdf")
        try Data([1]).write(to: item)
        let files = try expandSelection([item]).files
        let review = try XCTUnwrap(InboxSelectionSnapshot(files))
        let sent = InboxTimelineEntry.sent(jobID: "job", peerDeviceID: "peer", peerNameSnapshot: "Phone",
             kind: .files, at: Date(), byteCount: 1, files: [.init(name: "report.pdf", size: 1)])
        XCTAssertTrue(InboxSelectionSnapshot.matches(sent, files: files))
        XCTAssertFalse(InboxSelectionSnapshot.matches(sent, files: []))
        XCTAssertFalse(InboxSelectionSnapshot.matches(sent, files: [.init(url: item, relativePath: "other.pdf", byteCount: 1)]))
        XCTAssertTrue(review.stillMatches(files))
        try Data([2]).write(to: item, options: .atomic)
        XCTAssertFalse(review.stillMatches(files))
        try Data([2, 3]).write(to: item)
        XCTAssertNil(InboxSelectionSnapshot(files))
    }

    func testDateDividersAreStableAcrossHiddenHistoryAndMidnight() {
        let entries = [87000, 86500, 86300, 80000].map { n in
            InboxTimelineEntry.sent(jobID: String(n), peerDeviceID: "peer", peerNameSnapshot: "Phone",
                 kind: .message, at: Date(timeIntervalSince1970: TimeInterval(n)), byteCount: 3)
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        XCTAssertEqual(InboxTimelineList<EmptyView>.dayStarts(entries[...], in: entries, calendar: calendar),
                       ["s:86500", "s:80000"])
        XCTAssertEqual(InboxTimelineList<EmptyView>.dayStarts(entries[0...2], in: entries, calendar: calendar),
                       ["s:86500"])
    }
}
#endif
