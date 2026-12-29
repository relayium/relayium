import CryptoKit
import Darwin
import Foundation

/// Private, disposable ciphertext. Keep a tail for an authorized range request.
/// The decryptor always authenticates from sequence one, including cached data.
final class CollectionPrefix {
    private let url: URL
    private var file: FileHandle?
    private let limit: Int
    private(set) var length: Int

    init?(identity: [String], wire: Int, directory: URL? = nil) {
        guard wire > STORE_CHUNK_SIZE, wire <= 4 << 30,
              let root = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)
                .first?.appendingPathComponent("RelayiumCollection", isDirectory: true),
              let id = try? JSONEncoder().encode(identity) else { return nil }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            let info = try root.resourceValues(forKeys: [.isSymbolicLinkKey, .volumeAvailableCapacityKey])
            guard info.isSymbolicLink == false, let free = info.volumeAvailableCapacity else { return nil }
            for old in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])
                where old.pathExtension == "part" {
                if let date = try? old.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                   date.timeIntervalSinceNow < -86400 { _ = unlink(old.path) }
            }
            let tag = SHA256.hash(data: id).map { String(format: "%02x", $0) }.joined()
            url = root.appendingPathComponent(tag + ".part")
            let fd = Darwin.open(url.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { return nil }
            var st = stat()
            guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1,
                  st.st_uid == getuid(), flock(fd, LOCK_EX | LOCK_NB) == 0, st.st_size < wire,
                  free >= 2 * wire - Int(st.st_size) + (32 << 20) else { Darwin.close(fd); return nil }
            length = Int(st.st_size)
            limit = wire - 1
            file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        } catch { return nil }
    }

    func read() throws -> Data? {
        do { return try file?.read(upToCount: 256 << 10) }
        catch { discard(); throw error }
    }

    func append(_ bytes: Data) {
        guard let file, length < limit else { return }
        let n = min(bytes.count, limit - length)
        do {
            try file.write(contentsOf: bytes.prefix(n))
            length += n
        } catch { discard() }
    }

    func discard() {
        guard let file else { return }
        _ = unlink(url.path)
        try? file.close()
        self.file = nil
    }
}
