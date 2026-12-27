#if os(macOS)
import Foundation
import CryptoKit
import Darwin

/// A local display preference. Never copied to a device registration or a delivery.
struct InboxDeviceNotes {
    private let directory: URL
    private var values: [String: String] = [:]
    private let file: URL
    private var readable = false

    private static func key(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    init(root: URL, account: String) {
        directory = root.appendingPathComponent("DeviceInboxNotes", isDirectory: true)
        file = directory.appendingPathComponent(Self.key(account) + ".json")
        guard !account.isEmpty else { return }
        var st = stat()
        if lstat(file.path, &st) != 0 {
            readable = errno == ENOENT
            return
        }
        guard (st.st_mode & S_IFMT) == S_IFREG, st.st_size <= 1_048_576,
              let data = try? Data(contentsOf: file),
              let saved = try? JSONDecoder().decode([String: String].self, from: data),
              saved.values.allSatisfy(Self.valid) else { return }
        values = saved
        readable = true
    }

    private static func valid(_ name: String) -> Bool {
        name.count <= 40 && name.utf8.count <= 256 &&
            !name.unicodeScalars.contains { $0.properties.isBidiControl ||
                CharacterSet.newlines.contains($0) || $0.value < 32 || $0.value == 127 }
    }

    func note(_ peer: String) -> String? { values[Self.key(peer)] }

    mutating func set(_ text: String, for peer: String) throws {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard readable, !peer.isEmpty, peer != InboxConversationStore.legacySenderID,
              Self.valid(value) else { throw CocoaError(.fileWriteInvalidFileName) }
        var next = values
        next[Self.key(peer)] = value.isEmpty ? nil : value
        guard next != values else { return }
        let data = try JSONEncoder().encode(next)
        guard data.count <= 1_048_576 else { throw CocoaError(.fileWriteOutOfSpace) }
        try InboxJournalStore.ensureDirectory(directory)
        try InboxJournalStore.writeSecretFile(at: file, data: data, in: directory)
        values = next
    }
}
#endif
