#if os(iOS) || (DEBUG && os(macOS))
import Foundation
import UniformTypeIdentifiers

/// The provider can remove its temporary URL as soon as the callback returns.
/// Copy every item inside that callback, discarding incomplete batches together.
public final class ConversationPaste {
    public let urls: [URL]
    private let directory: URL

    @MainActor
    public init(_ providers: [NSItemProvider]) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        do {
            var copies: [URL] = []
            for provider in providers {
                try Task.checkCancellation()
                let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
                // Prefer a provider-owned file to raw URL bytes. A copied text
                // fragment belongs in the message field, not a new attachment.
                guard let type = types.first(where: { $0.conforms(to: .image) }) ??
                        types.first(where: { $0.conforms(to: .data) && !$0.conforms(to: .url) &&
                            $0 != .data && (!$0.conforms(to: .text) || provider.suggestedName != nil) }) ??
                        types.first(where: { $0 == .fileURL }) ??
                        types.first(where: { $0 == .data && provider.suggestedName != nil }) else {
                    throw CocoaError(.fileReadUnsupportedScheme)
                }
                let suggested = provider.suggestedName
                let copy: URL = try await withCheckedThrowingContinuation { continuation in
                    if type == .fileURL {
                        provider.loadObject(ofClass: NSURL.self) { item, _ in
                            continuation.resume(with: Result {
                                guard let url = item as? URL,
                                      url.isFileURL, url.startAccessingSecurityScopedResource() else {
                                    throw CocoaError(.fileReadNoPermission)
                                }
                                defer { url.stopAccessingSecurityScopedResource() }
                                return try Self.copy(url, name: url.lastPathComponent, type: type, into: root)
                            })
                        }
                    } else {
                        provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                            continuation.resume(with: Result {
                                guard let url else { throw CocoaError(.fileReadUnknown) }
                                return try Self.copy(url, name: suggested, type: type, into: root)
                            })
                        }
                    }
                }
                copies.append(copy)
            }
            urls = copies
            directory = root
        } catch {
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }

    private static func copy(_ url: URL, name: String?, type: UTType, into root: URL) throws -> URL {
        let properties = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard url.isFileURL, properties.isRegularFile == true, properties.isSymbolicLink != true else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        var leaf = name ?? (type.conforms(to: .image) ? UUID().uuidString : url.lastPathComponent)
        guard !leaf.isEmpty, !leaf.hasPrefix("."), !leaf.contains("/"), !leaf.contains("\\"),
              !leaf.contains(":"), !leaf.contains("\0") else { throw CocoaError(.fileWriteInvalidFileName) }
        if (leaf as NSString).pathExtension.isEmpty, let ext = type.preferredFilenameExtension, type != .fileURL {
            leaf += "." + ext
        }
        let destination = root.appendingPathComponent(leaf)
        try FileManager.default.copyItem(at: url, to: destination)
        var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
        #if os(iOS)
        attributes[.protectionKey] = FileProtectionType.complete
        #endif
        try FileManager.default.setAttributes(attributes, ofItemAtPath: destination.path)
        return destination
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}
#endif
