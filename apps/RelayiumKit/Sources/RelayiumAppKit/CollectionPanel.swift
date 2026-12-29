import SwiftUI
import CryptoKit
import QuickLook
import UserNotifications
import RelayiumKit
#if os(macOS)
import AppKit
#endif

@MainActor
public struct CollectionPanel: View {
    private let owner, bearer: String
    @State private var open = false
    @State private var code = ""
    @State private var page: CollectionPage?
    @State private var review: CollectionClient.Review?
    @State private var note: L10nKey?
    @State private var task: Task<Void, Never>?
    @State private var generation = 0
    @EnvironmentObject private var session: AccountSession
    @State private var trust = false
    @State private var remembered = false
    @State private var query = ""
    @State private var files: [URL] = []
    @State private var preview: URL?
    @State private var unsynced: [CollectionClient.SaveReceipt] = []

    private var store: KeychainStoredLinkKeyStore {
        KeychainStoredLinkKeyStore(service: AppEnvironment.keychainConfiguration.service,
                                   accountPrefix: "collection-sync-v1:")
    }

    private var storageID: String {
        SHA256.hash(data: Data((AppEnvironment.transferBaseURL.absoluteString + "/" + owner).utf8))
            .prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    public init(owner: String, bearer: String) {
        self.owner = owner
        self.bearer = bearer
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(L10n.t(open ? .collectDismiss : .collectNative)) {
                if open { reset() } else { open = true; load("") }
            }
            if open {
                Text(L10n.t(.collectHelp)).font(.footnote)
                SecureField(L10n.t(.collectSync), text: $code)
                    .textFieldStyle(.roundedBorder).disabled(task != nil)
                    .onChange(of: code) { _ in review = nil }
                Toggle(L10n.t(.collectWatch), isOn: Binding(
                    get: { session.collectionAlerts }, set: setAlerts))
                if session.collectionAlertsDenied { Text(L10n.t(.collectError)).font(.callout) }
                Toggle(L10n.t(.collectTrust), isOn: $trust).disabled(task != nil)
                if remembered {
                    Button(L10n.t(.collectForget)) {
                        run { _ in
                            try await store.remove(id: storageID)
                            code = ""
                            trust = false
                            remembered = false
                            return nil
                        }
                    }.disabled(task != nil)
                }
                ForEach(unsynced) { selected in
                    Button(L10n.t(.collectRetryMark) + " · " + selected.reference) {
                        run { client in
                            try await client.markSaved(selected)
                            unsynced.removeAll { $0.id == selected.id }
                            return .collectSaved
                        }
                    }.disabled(task != nil)
                }
                if !files.isEmpty {
                    #if os(macOS)
                    Button(L10n.t(.collectReveal)) { NSWorkspace.shared.activateFileViewerSelecting(files) }
                    #endif
                    ForEach(files, id: \.self) { url in
                        Button { preview = url } label: {
                            Label(url.lastPathComponent, systemImage: "eye")
                        }
                    }
                }
                if let note { Text(L10n.t(note)).font(.callout) }
                if task != nil {
                    HStack {
                        ProgressView()
                        Button(L10n.t(.collectCancel)) { task?.cancel() }
                    }
                }
                if let page {
                    TextField(L10n.t(.collectSearch), text: $query).textFieldStyle(.roundedBorder)
                    ForEach(page.entries.filter { entry in
                        query.isEmpty || entry.reference.localizedCaseInsensitiveContains(query) ||
                            page.links.contains { $0.id == entry.link && $0.title.localizedCaseInsensitiveContains(query) }
                    }) { entry in
                        VStack(alignment: .leading) {
                            if let link = page.links.first(where: { $0.id == entry.link }) {
                                Text(verbatim: link.title).font(.headline)
                            }
                            if ["saved", "done"].contains(entry.status) { Image(systemName: "checkmark.circle") }
                            Text(verbatim: entry.reference + " · " + String(entry.files) + " · " +
                                ByteCountFormatter.string(fromByteCount: Int64(entry.plain), countStyle: .file))
                            if let review, review.entry.id == entry.id {
                                ForEach(review.manifest.files.indices, id: \.self) { i in
                                    Text(verbatim: review.manifest.files[i].name).font(.caption)
                                }
                                Button(L10n.t(.collectSave)) { save(review) }.disabled(task != nil)
                            } else {
                                Button(L10n.t(.collectReview)) {
                                    run { client in
                                        let result = try await client.review(entry, page: page, code: code)
                                        for file in result.manifest.files {
                                            guard try safePathSegments(file.name).joined(separator: "/") == file.name
                                            else { throw CloudError.decoding }
                                        }
                                        try Task.checkCancellation()
                                        if trust {
                                            try await store.save(id: storageID, keyB64url: code)
                                            try Task.checkCancellation()
                                            remembered = true
                                        }
                                        review = result
                                        return nil
                                    }
                                }.disabled(task != nil || code.utf8.count != 43)
                            }
                        }
                    }
                    if !page.next.isEmpty {
                        Button(L10n.t(.collectNext)) { load(page.next) }.disabled(task != nil)
                    }
                }
                Button(L10n.t(.collectRefresh)) { load("") }.disabled(task != nil)
            }
        }
        .quickLookPreview($preview)
        .onChange(of: owner) { _ in reset(); unsynced.removeAll() }
        .onDisappear { if preview == nil { reset() } }
    }

    private func setAlerts(_ enabled: Bool) {
        guard enabled else { session.stopCollectionAlerts(); return }
        guard session.bearerToken == bearer else { return }
        let client = CollectionClient(origin: AppEnvironment.transferBaseURL, owner: owner, bearer: bearer)
        let center = UNUserNotificationCenter.current()
        session.startCollectionAlerts(owner: owner, version: page?.version, authorize: {
            (try? await center.requestAuthorization(options: [.alert])) == true
        }, poll: { try await client.arrivalVersion() }, notify: {
            let message = UNMutableNotificationContent()
            message.title = "Relayium"
            message.body = L10n.t(.collectNew)
            try? await center.add(UNNotificationRequest(identifier: "collection-arrival", content: message, trigger: nil))
        })
    }

    private func reset() {
        generation += 1
        task?.cancel()
        task = nil
        review = nil
        page = nil
        note = nil
        code = ""
        files = []
        preview = nil
        remembered = false
        trust = false
        query = ""
        open = false
    }

    private func run(_ action: @escaping @MainActor (CollectionClient) async throws -> L10nKey?) {
        guard task == nil else { return }
        let current = generation
        note = nil
        task = Task {
            let client = CollectionClient(origin: AppEnvironment.transferBaseURL, owner: owner, bearer: bearer)
            do {
                let message = try await action(client)
                if current == generation { note = message }
            } catch {
                if current == generation && !Task.isCancelled { note = .collectError }
            }
            if current == generation { task = nil }
        }
    }

    private func load(_ cursor: String) {
        review = nil
        run { client in
            let next = try await client.page(cursor: cursor)
            try Task.checkCancellation()
            if cursor.isEmpty, let saved = try? await store.key(for: storageID) {
                try Task.checkCancellation()
                if code.isEmpty { code = saved }
                remembered = true
            }
            page = next
            return nil
        }
    }

    private func save(_ selected: CollectionClient.Review) {
        #if os(macOS)
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.canCreateDirectories = true
        guard picker.runModal() == .OK, let parent = picker.url else { return }
        #else
        guard let parent = try? ReceiveDestination.directory() else { note = .collectError; return }
        #endif
        run { client in
            let written = try await Self.write(selected, client: client, parent: parent)
            try Task.checkCancellation()
            files = written
            if !Task.isCancelled { review = nil }
            let receipt = selected.receipt
            if !unsynced.contains(where: { $0.id == receipt.id }) { unsynced.append(receipt) }
            do {
                try await client.markSaved(receipt)
                try Task.checkCancellation()
                unsynced.removeAll { $0.id == receipt.id }
                return .collectSaved
            } catch { return .collectNotSynced }
        }
    }

    nonisolated private static func write(_ selected: CollectionClient.Review, client: CollectionClient,
                                          parent: URL) async throws -> [URL] {
        let files = selected.manifest.files.map { WritableFile(name: $0.name, size: $0.size) }
        guard InboxSpace.hasRoom(at: parent, for: Int64(selected.entry.plain), freeBytes: InboxSpace.freeBytes)
        else { throw DownloadDestinationError.systemError(ENOSPC) }
        let dir = try destinationDirectory(parent: parent, id: selected.entry.fileId)
        let writer = try openWriterInOwnedContainer(dir, files: files)
        do {
            try await client.download(selected) { try writer.write($0) }
            try Task.checkCancellation()
            return try writer.finish()
        } catch {
            writer.discard()
            throw error
        }
    }
}
