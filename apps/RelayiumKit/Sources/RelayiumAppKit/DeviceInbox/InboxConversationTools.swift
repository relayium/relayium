#if os(macOS) || os(iOS)
import Combine
import CryptoKit
import Foundation
import UniformTypeIdentifiers

/// Only opaque references are saved. Removing a local record removes its
/// content from every view, including favorites. No second copy of a message.
@MainActor
public final class InboxLibrary: ObservableObject {
    public let account: String?
    private let defaults: UserDefaults
    private let key: String
    @Published private var pins: Set<String>
    @Published private var stars: Set<String>
    @Published public private(set) var revision = 0
    @Published private var reminders: Set<String>

    public init(account: String?, defaults: UserDefaults = .standard) {
        self.account = account
        self.defaults = defaults
        let key = "InboxLibrary." + Self.digest(account ?? "")
        self.key = key
        pins = Set(defaults.stringArray(forKey: key + ".pins") ?? [])
        stars = Set(defaults.stringArray(forKey: key + ".stars") ?? [])
        reminders = Set(defaults.stringArray(forKey: key + ".reminders") ?? [])
    }

    private static func digest(_ id: String) -> String {
        Data(SHA256.hash(data: Data(id.utf8))).base64EncodedString()
    }

    public func pinned(_ peer: String) -> Bool { pins.contains(Self.digest(peer)) }
    public func favorite(_ entry: InboxTimelineEntry) -> Bool { stars.contains(Self.digest(entry.id)) }
    public func reminder(_ peer: String) -> Bool { reminders.contains(Self.digest(peer)) }

    public func togglePin(_ peer: String) {
        guard account != nil else { return }
        pins.formSymmetricDifference([Self.digest(peer)])
        defaults.set(Array(pins), forKey: key + ".pins")
    }

    public func toggleFavorite(_ entry: InboxTimelineEntry) {
        guard account != nil else { return }
        stars.formSymmetricDifference([Self.digest(entry.id)])
        revision &+= 1
        defaults.set(Array(stars), forKey: key + ".stars")
    }

    public func setFavorites(_ enabled: Bool, entries: [InboxTimelineEntry]) {
        guard account != nil, !entries.isEmpty else { return }
        let keys = Set(entries.map { Self.digest($0.id) })
        let next = enabled ? stars.union(keys) : stars.subtracting(keys)
        guard next != stars else { return }
        stars = next
        revision &+= 1
        defaults.set(Array(stars), forKey: key + ".stars")
    }

    public func remind(_ peer: String, _ enabled: Bool) {
        guard account != nil, reminder(peer) != enabled else { return }
        reminders.formSymmetricDifference([Self.digest(peer)])
        defaults.set(Array(reminders), forKey: key + ".reminders")
    }

    public func forget(_ ids: Set<String>) {
        let oldCount = stars.count
        guard oldCount > 0 else { return }
        stars.subtract(ids.map(Self.digest))
        revision &+= 1
        if stars.count != oldCount { defaults.set(Array(stars), forKey: key + ".stars") }
    }

    #if os(macOS)
    public func ordered(_ peers: [InboxConversationPeer]) -> [InboxConversationPeer] {
        guard !pins.isEmpty else { return peers }
        return peers.filter { pinned($0.id) } + peers.filter { !pinned($0.id) }
    }
    #endif
}

public enum InboxFileKind: CaseIterable, Sendable {
    case all, image, document, media, other

    public func matches(_ name: String) -> Bool {
        if self == .all { return true }
        guard let type = UTType(filenameExtension: (name as NSString).pathExtension) else {
            return self == .other
        }
        if type.conforms(to: .image) { return self == .image }
        if type.conforms(to: .audiovisualContent) { return self == .media }
        if type.conforms(to: .text) || type.conforms(to: .pdf) || type.conforms(to: .spreadsheet)
            || type.conforms(to: .presentation) || type.conforms(to: .compositeContent) {
            return self == .document
        }
        return self == .other
    }
}

public enum InboxBrowseMode: Sendable { case search, files, favorites }

public enum InboxHistoryOrder: CaseIterable, Sendable {
    case newest, oldest, name, size
}

public struct InboxHistoryHit: Identifiable, Sendable {
    public struct ID: Hashable, Sendable {
        let entry: String
        let file: Int?
    }
    public let entry: InboxTimelineEntry
    public let file: Int?
    public let snippet: String
    public internal(set) var fileSize: Int64?
    public var unavailable: Bool { file != nil && entry.direction == .received && fileSize == nil }
    public var id: ID { ID(entry: entry.id, file: file) }

    /// Keep a short excerpt, never an extra history of message bodies.
    public static func matches(_ entry: InboxTimelineEntry, term: String, mode: InboxBrowseMode,
                               kind: InboxFileKind, message: () -> String?) -> [Self] {
        func excerpt(_ value: String) -> String? {
            let start: String.Index
            if term.isEmpty { start = value.startIndex }
            else if let hit = value.localizedStandardRange(of: term) {
                start = value.index(hit.lowerBound, offsetBy: -24, limitedBy: value.startIndex) ?? value.startIndex
            } else { return nil }
            return (start == value.startIndex ? "" : "…") + String(value[start...].prefix(140))
        }
        if entry.kind == .message {
            guard mode != .files, kind == .all, let text = message(), let snippet = excerpt(text) else { return [] }
            return [Self(entry: entry, file: nil, snippet: snippet)]
        }
        let names = entry.direction == .received ? entry.files.map(\.displayName) : entry.sentFiles.map(\.name)
        return names.enumerated().compactMap { offset, name in
            guard kind.matches(name), excerpt(name) != nil else { return nil }
            return Self(entry: entry, file: offset, snippet: name)
        }
    }
}

/// A gallery holds history positions, never resolved URLs or other peers' files.
public struct InboxImagePosition: Equatable {
    public let entryID: String
    public let index: Int

    public init(entryID: String, index: Int) {
        self.entryID = entryID
        self.index = index
    }

    public static func ordered(in conversation: InboxConversation) -> [Self] {
        var result: [Self] = []
        for entry in conversation.entries.reversed()
        where entry.peerDeviceID == conversation.id && entry.direction == .received && entry.kind == .files {
            for i in entry.files.indices where InboxFileKind.image.matches(entry.files[i].displayName) {
                result.append(Self(entryID: entry.id, index: i))
            }
        }
        return result
    }
}

/// Retain the security scope until Quick Look closes or staging completes.
/// A Mac folder change must not silently re-root a historical file elsewhere.
public struct InboxLocalFiles {
    private let access: InboxFolderAccess
    public let files: [SelectedFile]
    public var urls: [URL] { files.map(\.url) }

    init?(_ entry: InboxTimelineEntry, index: Int?, access: InboxFolderAccess) {
        guard entry.direction == .received, entry.kind == .files, !entry.files.isEmpty else { return nil }
        let indices = index.map { [$0] } ?? Array(entry.files.indices)
        var selected: [SelectedFile] = []
        for i in indices {
            guard entry.files.indices.contains(i) else { return nil }
            let reference = entry.files[i]
            let original = reference.url.standardizedFileURL
            let root = access.url.standardizedFileURL.path
            guard original.path.hasPrefix(root.hasSuffix("/") ? root : root + "/"),
                  case .available(let url) = InboxReceivedFileAccess.locate(reference, in: access.url),
                  let relative = InboxReceivedFileAccess.relativePath(ofRecorded: reference.urlPath, in: access.url),
                  url.path == access.url.resolvingSymlinksInPath().standardizedFileURL.appendingPathComponent(relative).path,
                  url.lastPathComponent == reference.displayName,
                  let attributes = try? FileManager.default.attributesOfItem(atPath: original.path),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  let size = attributes[.size] as? NSNumber else { return nil }
            selected.append(SelectedFile(url: url, relativePath: relative, byteCount: size.int64Value))
        }
        self.access = access
        files = selected
    }
}

/// A prepared share must still refer to the same ordinary files at confirmation.
public struct InboxSelectionSnapshot {
    private struct Stamp: Equatable {
        let file: SelectedFile
        let inode: UInt64
        let device: UInt64
        let modified: Date
        let size: Int64
    }
    private let stamps: [Stamp]

    public init?(_ files: [SelectedFile]) {
        guard !files.isEmpty else { return nil }
        var result: [Stamp] = []
        for file in files {
            guard file.url.isFileURL, let attrs = try? FileManager.default.attributesOfItem(atPath: file.url.path),
                  attrs[.type] as? FileAttributeType == .typeRegular,
                  let inode = attrs[.systemFileNumber] as? NSNumber, let device = attrs[.systemNumber] as? NSNumber,
                  let date = attrs[.modificationDate] as? Date, let size = attrs[.size] as? NSNumber,
                  file.byteCount == nil || file.byteCount == size.int64Value else { return nil }
            result.append(Stamp(file: file, inode: inode.uint64Value, device: device.uint64Value,
                                modified: date, size: size.int64Value))
        }
        stamps = result
    }

    public func stillMatches(_ files: [SelectedFile]) -> Bool {
        Self(files)?.stamps == stamps
    }

    public static func matches(_ source: InboxTimelineEntry, files: [SelectedFile]) -> Bool {
        guard source.direction == .sent, source.kind == .files, !files.isEmpty else { return false }
        let names = files.map { InboxTimelineEntry.FileNameSnapshot(name: $0.relativePath, size: $0.byteCount ?? -1) }
        return names.sorted { $0.name < $1.name } == source.sentFiles.sorted { $0.name < $1.name }
    }
}
#endif
