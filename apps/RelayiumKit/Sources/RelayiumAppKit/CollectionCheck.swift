import Foundation
import Darwin
import CryptoKit
import RelayiumKit

/// Explicit read-only comparison. Keep the per-file digests in memory only.
/// Never expose local bytes, derived hashes or the comparison result to the sender.
final class CollectionCheck {
    private let entries: [ResolvedEntry]
    private var index = 0
    private var offset = 0
    private var hash = SHA256()
    private var expected = [SHA256.Digest]()

    init(files: [WritableFile]) throws {
        try validateManifestFiles(files.map { ManifestFile(name: $0.name, size: $0.size) })
        entries = try resolveEntries(files)
        endFiles()
    }

    private func endFiles() {
        while index < entries.count && offset == entries[index].size {
            expected.append(hash.finalize())
            hash = SHA256()
            index += 1
            offset = 0
        }
    }

    func consume(_ bytes: [UInt8]) throws {
        var start = 0
        while start < bytes.count {
            guard index < entries.count else { throw DownloadDestinationError.exceedsManifest }
            let count = min(entries[index].size - offset, bytes.count - start)
            hash.update(data: bytes[start..<(start + count)])
            start += count
            offset += count
            endFiles()
        }
    }

    func matches(directory: URL) throws -> Bool {
        guard index == entries.count else { throw DownloadDestinationError.incomplete }
        let root = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard root >= 0 else { throw posixFailure() }
        defer { close(root) }
        for (entry, digest) in zip(entries, expected) {
            try Task.checkCancellation()
            guard try matches(entry, digest: digest, root: root) else { return false }
        }
        return true
    }

    private func matches(_ entry: ResolvedEntry, digest: SHA256.Digest, root: Int32) throws -> Bool {
        var parent = dupCloseOnExec(root)
        guard parent >= 0 else { throw posixFailure() }
        defer { close(parent) }
        for part in entry.directorySegments {
            guard let child = try openSubdirectory(parent: parent, name: part, create: false) else { return false }
            close(parent)
            parent = child.fd
        }
        guard let name = entry.segments.last else { return false }
        let fd = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return false }
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? input.close() }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1,
              st.st_size == entry.size else { return false }
        var local = SHA256()
        var remaining = entry.size
        while remaining > 0 {
            try Task.checkCancellation()
            guard let data = try input.read(upToCount: min(remaining, 256 << 10)), !data.isEmpty else { return false }
            local.update(data: data)
            remaining -= data.count
        }
        guard let final = statAt(parent: parent, name: name), st.st_ino == final.st_ino,
              st.st_dev == final.st_dev, final.st_size == st.st_size,
              final.st_mtimespec.tv_sec == st.st_mtimespec.tv_sec,
              final.st_mtimespec.tv_nsec == st.st_mtimespec.tv_nsec else { return false }
        return local.finalize() == digest
    }
}
