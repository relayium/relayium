#if os(macOS)
import Combine
import CryptoKit
import Foundation

/// Merge the directory with local history by stable device ID. A removed
/// device still owns its history. Only the send model can authorize delivery.
public struct InboxConversationPeer: Identifiable {
    public let id: String
    public let candidate: InboxSendCandidate?
    public let conversation: InboxConversation?

    public static func list(candidates: [InboxSendCandidate], history: [InboxConversation]) -> [Self] {
        let directory = Dictionary(candidates.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        var result = history.sorted { $0.lastActivity > $1.lastActivity }.compactMap { item -> Self? in
            guard seen.insert(item.id).inserted else { return nil }
            return Self(id: item.id, candidate: directory[item.id], conversation: item)
        }
        for device in candidates where seen.insert(device.id).inserted {
            result.append(Self(id: device.id, candidate: device, conversation: nil))
        }
        return result
    }

    public func matches(_ query: String, name: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return needle.isEmpty || name.localizedStandardContains(needle)
    }
}

/// Sidebar presence never resolves a bookmark or enumerates a folder. The
/// draft writer removes the record when both text and attachments are empty.
@MainActor
public final class InboxDraftIndicator: ObservableObject {
    @Published public fileprivate(set) var present: Bool

    init(root: URL, account: String, peer: String) {
        let record = InboxConversationDraft.recordURL(root: root, account: account, peer: peer)
        present = !account.isEmpty && FileManager.default.fileExists(atPath: record.path)
    }
}

/// Drafts are private to this Mac and separate from both upload jobs and
/// delivered messages. Restoring a selection never authorizes a send.
@MainActor
public final class InboxConversationDraft: ObservableObject {
    public let selection = SelectionStore()
    public let indicator: InboxDraftIndicator

    private func updateIndicator() {
        let present = !retired && (!message.isEmpty || !selection.roots.isEmpty || needsReselection)
        if indicator.present != present { indicator.present = present }
    }
    public var readingID: String?
    @Published public var message = "" {
        didSet {
            guard !retired, !oldValue.utf8.elementsEqual(message.utf8) else { return }
            updateIndicator()
            edit += 1
            dirty = true
            pending?.cancel()
            pending = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: 220_000_000) } catch { return }
                self?.flush()
            }
        }
    }
    public private(set) var edit = 0
    @Published public private(set) var saveFailed = false
    @Published public private(set) var needsReselection = false

    private struct Source: Codable {
        let bookmark: Data
        let location: Data
    }
    private struct Snapshot: Codable {
        let account: String
        let peer: String
        var text: String
        var sources: [Source] = []
        var files: [Stamp] = []
    }
    private struct Stamp: Codable, Equatable {
        let relative: String
        let device: UInt64
        let inode: UInt64
        let size: Int64
        let modified: Date
    }
    private let directory: URL
    private let record: URL
    private var snapshot: Snapshot
    private var grants: [InboxFolderAccess] = []
    private var changes: AnyCancellable?
    private var pending: Task<Void, Never>?
    private var retired = false
    private var dirty = false
    private var fileSaveFailed = false
    private var unreadable = false

    private static func digest(_ text: String) -> Data { Data(SHA256.hash(data: Data(text.utf8))) }

    fileprivate static func recordURL(root: URL, account: String, peer: String) -> URL {
        // Case-sensitive IDs must stay distinct on case-insensitive volumes.
        let key = Self.digest(account + "\u{0}" + peer).map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent(key + ".json")
    }

    init(root: URL, account: String, peer: String, indicator: InboxDraftIndicator? = nil) {
        directory = root
        record = Self.recordURL(root: root, account: account, peer: peer)
        self.indicator = indicator ?? InboxDraftIndicator(root: root, account: account, peer: peer)
        snapshot = Snapshot(account: account, peer: peer, text: "")
        if !account.isEmpty && FileManager.default.fileExists(atPath: record.path) {
            do {
                try InboxJournalStore.ensureDirectory(directory)
                let meta = try FileManager.default.attributesOfItem(atPath: record.path)
                guard meta[.type] as? FileAttributeType == .typeRegular,
                      meta[.referenceCount] as? Int == 1 else { throw CocoaError(.fileReadCorruptFile) }
                let saved = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: record))
                guard saved.account == account, saved.peer == peer else { throw CocoaError(.fileReadCorruptFile) }
                snapshot = saved
                message = saved.text
                if !saved.sources.isEmpty {
                    restoreFiles()
                }
            } catch {
                unreadable = true
                saveFailed = true
            }
        }
        updateIndicator()
        changes = selection.$revision.dropFirst().sink { [weak self] _ in self?.filesChanged() }
    }

    private func stamps(_ files: [SelectedFile]? = nil) throws -> [Stamp] {
        try (files ?? selection.files).map { file in
            let attributes = try FileManager.default.attributesOfItem(atPath: file.url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let device = attributes[.systemNumber] as? NSNumber,
                  let inode = attributes[.systemFileNumber] as? NSNumber,
                  let size = attributes[.size] as? NSNumber,
                  let modified = attributes[.modificationDate] as? Date else {
                throw CocoaError(.fileReadUnknown)
            }
            return Stamp(relative: file.relativePath, device: device.uint64Value,
                         inode: inode.uint64Value, size: size.int64Value, modified: modified)
        }.sorted { $0.relative < $1.relative }
    }

    /// Keep each unchanged root independently. In particular a missing
    /// document must never make a still-valid pasted bitmap disposable.
    private func unchanged(_ roots: [URL]) -> [URL] {
        let expected = Dictionary(grouping: snapshot.files) { String($0.relative.prefix { $0 != "/" }) }
        return roots.filter { root in
            guard let prior = expected[root.lastPathComponent],
                  let expanded = try? expandSelection([root]) else { return false }
            return (try? stamps(expanded.files)) == prior
        }
    }

    private func restoreFiles() {
        let system = SystemInboxFolderBookmarking()
        let roots = snapshot.sources.compactMap { source -> URL? in
            var stale = false
            guard let root = try? URL(resolvingBookmarkData: source.bookmark,
                                      options: [.withSecurityScope, .withoutUI, .withoutMounting],
                                      relativeTo: nil, bookmarkDataIsStale: &stale),
                  !stale, root.isFileURL,
                  Self.digest(root.standardizedFileURL.path) == source.location else { return nil }
            grants.append(InboxFolderAccess(url: root, bookmarking: system, started: system.startAccess(to: root)))
            return root
        }
        let valid = unchanged(roots)
        selection.replace(with: valid)
        needsReselection = valid.count != snapshot.sources.count || selection.error != nil ||
            (try? stamps()) != snapshot.files
    }

    /// Pasted bitmaps are the only draft sources owned by the app.
    /// Use a separate directory for each account and recipient.
    private var pasteDirectory: URL { record.deletingPathExtension().appendingPathExtension("images") }

    public func paste(files: [URL] = [], images: [Data] = []) throws {
        guard !retired, !snapshot.account.isEmpty, !unreadable, !needsReselection,
              files.allSatisfy({ $0.isFileURL }), !files.isEmpty || !images.isEmpty else {
            throw CocoaError(.fileReadNoPermission)
        }
        var created: [URL] = []
        do {
            if !images.isEmpty {
                try InboxJournalStore.ensureDirectory(directory)
                try InboxJournalStore.ensureDirectory(pasteDirectory)
                for bytes in images {
                    guard !bytes.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
                    let name = "Screenshot-" + UUID().uuidString.prefix(8) + ".png"
                    let url = pasteDirectory.appendingPathComponent(String(name))
                    try InboxJournalStore.writeSecretFile(at: url, data: bytes, in: pasteDirectory)
                    created.append(url)
                }
            }
            // A broken item in a paste must not turn a valid draft into an error.
            _ = try expandSelection(selection.roots + files + created)
            selection.add(files + created)
        } catch {
            for url in created { _ = unlink(url.path) }
            throw error
        }
    }

    private func removeUnusedImages() {
        guard !saveFailed, !dirty, !unreadable, !needsReselection,
              let attributes = try? FileManager.default.attributesOfItem(atPath: pasteDirectory.path),
              attributes[.type] as? FileAttributeType == .typeDirectory,
              let items = try? FileManager.default.contentsOfDirectory(at: pasteDirectory,
                  includingPropertiesForKeys: nil) else { return }
        let retained = Set(selection.roots.map { $0.lastPathComponent })
        for url in items where url.lastPathComponent.hasPrefix("Screenshot-")
            && url.pathExtension == "png" && !retained.contains(url.lastPathComponent) {
            _ = unlink(url.path)
        }
    }

    private func filesChanged() {
        guard !retired else { return }
        needsReselection = false
        updateIndicator()
        fileSaveFailed = false
        if selection.roots.isEmpty { grants.removeAll() }
        snapshot.files = []
        do {
            snapshot.files = try stamps()
            snapshot.sources = try selection.roots.map { url in
                Source(bookmark: try url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                                       includingResourceValuesForKeys: nil, relativeTo: nil),
                       location: Self.digest(url.standardizedFileURL.path))
            }
        } catch {
            snapshot.sources = []
            fileSaveFailed = true
        }
        dirty = true
        flush()
    }

    public func flush() {
        pending?.cancel()
        pending = nil
        guard !retired, dirty, !unreadable, !snapshot.account.isEmpty else { return }
        snapshot.text = message
        do {
            try InboxJournalStore.ensureDirectory(directory)
            if message.isEmpty && snapshot.sources.isEmpty {
                if unlink(record.path) != 0 && errno != ENOENT { throw CocoaError(.fileWriteUnknown) }
                InboxJournalStore.fsyncDirectory(directory)
            } else {
                try InboxJournalStore.writeSecretFile(at: record, data: JSONEncoder().encode(snapshot), in: directory)
            }
            dirty = false
            saveFailed = fileSaveFailed
            removeUnusedImages()
        } catch { saveFailed = true }
    }

    /// Keep the previously enumerated batch. Never replace it with the
    /// current contents of a folder when the user presses Send.
    public func validateFilesForSending() -> Bool {
        guard !retired, !needsReselection, !selection.isEmpty, selection.error == nil else { return false }
        guard (try? stamps()) == snapshot.files else {
            selection.replace(with: unchanged(selection.roots))
            needsReselection = true
            updateIndicator()
            return false
        }
        return true
    }

    public func acceptRemainingFiles() {
        guard needsReselection, !selection.isEmpty, selection.error == nil,
              unchanged(selection.roots) == selection.roots else { return }
        filesChanged()
    }

    public func committedText(edit submitted: Int) {
        guard !retired, submitted == edit else { return }
        message = ""
        flush()
    }

    public func committedFiles(revision: Int) {
        guard !retired, revision == selection.revision else { return }
        selection.clear()
    }

    func retire() {
        flush()
        retired = true
        updateIndicator()
        changes = nil
        selection.clear()
        grants.removeAll()
        message = ""
        snapshot.text = ""
        snapshot.sources = []
        snapshot.files = []
        readingID = nil
    }
}
#endif
