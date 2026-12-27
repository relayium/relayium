import SwiftUI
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
                if let note { Text(L10n.t(note)).font(.callout) }
                if task != nil {
                    HStack {
                        ProgressView()
                        Button(L10n.t(.collectCancel)) { task?.cancel() }
                    }
                }
                if let page {
                    ForEach(page.entries) { entry in
                        VStack(alignment: .leading) {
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
        .onDisappear { reset() }
    }

    private func reset() {
        generation += 1
        task?.cancel()
        task = nil
        review = nil
        page = nil
        note = nil
        code = ""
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
            try await Self.write(selected, client: client, parent: parent)
            if !Task.isCancelled { review = nil }
            do { try await client.markSaved(selected); return .collectSaved }
            catch { return .collectNotSynced }
        }
    }

    nonisolated private static func write(_ selected: CollectionClient.Review, client: CollectionClient,
                                          parent: URL) async throws {
        let files = selected.manifest.files.map { WritableFile(name: $0.name, size: $0.size) }
        let dir = try destinationDirectory(parent: parent, id: selected.entry.fileId)
        let writer = try openWriterInOwnedContainer(dir, files: files)
        do {
            try await client.download(selected) { try writer.write($0) }
            try Task.checkCancellation()
            _ = try writer.finish()
        } catch {
            writer.discard()
            throw error
        }
    }
}
