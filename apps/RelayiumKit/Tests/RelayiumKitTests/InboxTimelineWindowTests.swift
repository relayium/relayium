#if os(macOS)
import XCTest
@testable import RelayiumAppKit

final class InboxTimelineWindowTests: XCTestCase {
    private func entry(_ n: Int) -> InboxTimelineEntry {
        .received(taskID: String(n), peerDeviceID: "peer", peerNameSnapshot: "Peer",
                  kind: .message, at: Date(timeIntervalSince1970: Double(n)),
                  messageID: String(n), byteCount: 1)
    }

    func testAllPagesInOrderIncludingPartialLastPage() {
        for count in [0, 1, 29, 30, 31, 60, 61, 1_000, 10_000] {
            let entries = (0..<count).reversed().map(entry)
            var window = InboxTimelineWindow(entries)
            var loaded = 0
            var ids = [String]()
            repeat {
                let page = window.visible(in: entries)
                XCTAssertEqual(page.count, min(count, loaded + 30))
                ids.append(contentsOf: page.dropFirst(loaded).map(\.id))
                loaded = page.count
                guard let next = window.next(in: entries) else { break }
                XCTAssertGreaterThan(next.visible(in: entries).count, loaded)
                window = next
            } while loaded < count
            XCTAssertNil(window.next(in: entries))
            XCTAssertEqual(ids, entries.map(\.id))
        }
    }

    func testInsertionKeepsOldestLoadedRowAndUpdatesUseCurrentSnapshot() throws {
        var entries = (0..<100).reversed().map(entry)
        let first = InboxTimelineWindow(entries)
        let second = try XCTUnwrap(first.next(in: entries))
        entries.insert(contentsOf: (100..<140).reversed().map(entry), at: 0)
        entries[42].readAt = Date()
        XCTAssertEqual(first.visible(in: entries).last?.id, "r:70")
        XCTAssertEqual(second.visible(in: entries).count, 100)
        XCTAssertEqual(second.visible(in: entries).first?.id, "r:139")
        XCTAssertNotNil(second.visible(in: entries)[42].readAt)

        // Deleting the cursor itself must neither reset the list nor resurrect it.
        entries.remove(at: 99)
        XCTAssertEqual(second.visible(in: entries).last?.id, "r:41")
        let next = try XCTUnwrap(second.next(in: entries))
        XCTAssertEqual(next.visible(in: entries).last?.id, "r:10")
        XCTAssertEqual(next.visible(in: []).count, 0)
    }

    func testEqualDatesUseTheStoreTieBreakAndSearchCanReachOlderRows() {
        let entries = (0..<101).reversed().map { n in
            InboxTimelineEntry.sent(jobID: String(100 + n), peerDeviceID: "peer",
                                    peerNameSnapshot: "Peer", kind: .message,
                                    at: Date(timeIntervalSince1970: 1), byteCount: 1)
        }
        XCTAssertEqual(InboxTimelineWindow(entries).visible(in: entries).last?.id, "s:171")
        let focused = InboxTimelineWindow(entries, focusID: "s:124")
        XCTAssertEqual(focused.visible(in: entries).count, 25)
        XCTAssertEqual(focused.visible(in: entries).first?.id, "s:124")
        XCTAssertNil(focused.next(in: entries))
        let missing = InboxTimelineWindow(entries, focusID: "s:gone")
        XCTAssertEqual(missing.visible(in: entries).count, 30)
    }

    func testDeepHitIsFirstAndRemainsReachableAfterPrependAndDeletion() throws {
        var entries = (0..<10_000).reversed().map(entry)
        for index in [0, 29, 30, 5000, 9989, 9990, 9991, 9999] {
            let window = InboxTimelineWindow(entries, focusID: entries[index].id)
            let page = window.visible(in: entries)
            XCTAssertEqual(page.startIndex, index)
            XCTAssertEqual(page.count, min(30, entries.count - index))
            XCTAssertEqual(window.newer(in: entries).visible(in: entries).startIndex, max(0, index - 30))
        }
        let deep = InboxTimelineWindow(entries, focusID: "r:10")
        entries.insert(entry(10_000), at: 0)
        entries.removeAll { $0.id == "r:11" }
        XCTAssertEqual(deep.visible(in: entries).first?.id, "r:10")
        XCTAssertNil(deep.next(in: entries))
        entries.removeLast(11)
        XCTAssertEqual(deep.visible(in: entries).count, 30)
        XCTAssertEqual(deep.visible(in: entries).last?.id, "r:12")
    }

    func testSearchCanPageInBothDirectionsWithoutSkippingRows() throws {
        let entries = (0..<103).reversed().map(entry)
        var window = InboxTimelineWindow(entries, focusID: "r:45")
        window = try XCTUnwrap(window.next(in: entries))
        XCTAssertNil(window.next(in: entries))
        for _ in 0..<2 { window = window.newer(in: entries) }
        XCTAssertEqual(Array(window.visible(in: entries)), entries)
    }
}
#endif
