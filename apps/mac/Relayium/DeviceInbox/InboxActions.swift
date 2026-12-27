import SwiftUI
import RelayiumAppKit
import QuickLook
import UniformTypeIdentifiers

/// Every route ends in the main window. Menus and drops can request a review,
/// but only the confirmation button in that window can start a transfer.
@MainActor
final class InboxActions: ObservableObject {
    struct Request: Identifiable {
        let id = UUID()
        let library: InboxLibrary
        let revision: Int
        let content: Content
        enum Content {
            case browse(InboxBrowseMode, String?)
            case storage
            case note(String, String)
            case batch([InboxTimelineEntry], InboxBatchSelection)
            case images(String, [InboxImagePosition], Int)
            case send(target: String?, files: [SelectedFile], source: InboxTimelineEntry?)
        }
    }

    @Published var panel: Request?
    @Published var previewURL: URL? { didSet { if previewURL == nil { previewFiles = nil } } }
    @Published var unavailable = false
    private var previewFiles: InboxLocalFiles?
    private var previewEntry: String?

    func present(_ content: Request.Content, using deliveries: InboxSendModel) {
        guard panel == nil, deliveries.library.account != nil else { return }
        panel = Request(library: deliveries.library, revision: deliveries.focusRevision, content: content)
    }

    func viewFile(_ entry: InboxTimelineEntry, index: Int, inbox: InboxController,
                  library: InboxLibrary, deliveries: InboxSendModel) {
        guard library === deliveries.library, library.account == inbox.activeAccountID,
              entry.files.indices.contains(index) else { return }
        guard InboxFileKind.image.matches(entry.files[index].displayName),
              let peer = inbox.conversations.first(where: { $0.id == entry.peerDeviceID }) else {
            preview(entry, index: index, inbox: inbox, account: library.account)
            return
        }
        let images = InboxImagePosition.ordered(in: peer)
        guard let start = images.firstIndex(of: .init(entryID: entry.id, index: index)) else {
            unavailable = true
            return
        }
        if let current = panel, case .browse = current.content,
           current.library === library, current.revision == deliveries.focusRevision {
            panel = Request(library: library, revision: current.revision, content: .images(peer.id, images, start))
        } else {
            present(.images(peer.id, images, start), using: deliveries)
        }
    }

    func preview(_ entry: InboxTimelineEntry, index: Int, inbox: InboxController, account: String?) {
        guard let file = inbox.localFiles(entry, index: index, account: account),
              let url = file.urls.first else { unavailable = true; return }
        previewEntry = entry.id
        previewFiles = file
        previewURL = url
    }

    func validatePreview(in inbox: InboxController) {
        if previewURL != nil, let previewEntry,
           !inbox.conversations.contains(where: { $0.entries.contains { $0.id == previewEntry } }) {
            previewURL = nil
        }
    }

    private struct Match {
        let peer: String
        let id: String
        let file: Int?
    }
    private var matches = [Match]()
    private weak var searchLibrary: InboxLibrary?
    private var cursor = 0

    func remember(_ hits: [InboxHistoryHit], selected: InboxHistoryHit, library: InboxLibrary) {
        searchLibrary = library
        matches = hits.map { Match(peer: $0.entry.peerDeviceID, id: $0.entry.id, file: $0.file) }
        cursor = hits.firstIndex { $0.id == selected.id } ?? 0
    }

    func next(_ delta: Int, inbox: InboxController, deliveries: InboxSendModel) {
        guard panel == nil, searchLibrary === deliveries.library,
              searchLibrary?.account == inbox.activeAccountID, !matches.isEmpty else { return }
        for _ in matches.indices {
            cursor = (cursor + delta + matches.count) % matches.count
            let match = matches[cursor]
            guard inbox.conversations.first(where: { $0.id == match.peer })?.entries
                .contains(where: { $0.id == match.id }) == true else { continue }
            deliveries.focusPeer(match.peer, entryID: match.id, fileIndex: match.file)
            return
        }
    }

    private var finderTask: Task<Void, Never>?

    func reveal(_ conversation: InboxConversation, inbox: InboxController, account: String?) {
        guard let account, account == inbox.activeAccountID else { return }
        finderTask?.cancel()
        finderTask = Task { [weak self] in
            guard !Task.isCancelled, account == inbox.activeAccountID else { return }
            let shown = await inbox.reveal(conversation)
            if !Task.isCancelled, account == inbox.activeAccountID, !shown { self?.unavailable = true }
        }
    }

    func reset() {
        finderTask?.cancel()
        matches = []
        searchLibrary = nil
        finderTask = nil
        previewURL = nil
        panel = nil
        unavailable = false
    }
}

struct InboxPanelHost: ViewModifier {
    @EnvironmentObject private var actions: InboxActions
    @EnvironmentObject private var inbox: InboxController
    @EnvironmentObject private var deliveries: InboxSendModel

    func body(content: Content) -> some View {
        content
            .environmentObject(deliveries.library)
            .quickLookPreview($actions.previewURL)
            .onChange(of: inbox.conversations) { _ in actions.validatePreview(in: inbox) }
            .onChange(of: inbox.activeAccountID) { _ in actions.reset() }
            .onDisappear { actions.reset() }
            .alert(L10n.t(.inboxUnavailableFile), isPresented: $actions.unavailable) {
                Button(L10n.t(.commonDone)) {}
            }
            .sheet(item: $actions.panel) { request in
                Group {
                    if request.library === deliveries.library, request.library.account == inbox.activeAccountID,
                       request.revision == deliveries.focusRevision {
                        switch request.content {
                        case .storage: InboxStorageView()
                        case let .batch(entries, selection):
                            InboxBatchReview(request: request, entries: entries, selection: selection)
                        case let .note(peer, label):
                            DeviceNoteEditor(request: request, peer: peer, label: label)
                        case let .images(peer, images, start):
                            InboxImageBrowser(peer: peer, images: images, start: start)
                        case let .browse(mode, peer):
                            InboxBrowser(mode: mode, peerID: peer, library: request.library)
                        case let .send(target, files, source):
                            InboxReview(request: request, target: target, files: files, source: source)
                        }
                    } else {
                        Text(L10n.t(.inboxPickAgain)).padding()
                            .onAppear { actions.panel = nil }
                    }
                }
                .padding(20)
                .frame(width: 480)
            }
    }
}

struct InboxRowActions: View {
    let entry: InboxTimelineEntry
    let message: InboxMessage?
    @EnvironmentObject private var inbox: InboxController
    @EnvironmentObject private var library: InboxLibrary
    @EnvironmentObject private var deliveries: InboxSendModel
    @EnvironmentObject private var actions: InboxActions

    private var current: Bool {
        library === deliveries.library && library.account == inbox.activeAccountID &&
            deliveries.focusedPeerID == entry.peerDeviceID &&
            inbox.conversations.first { $0.id == entry.peerDeviceID }?.entries.contains { $0.id == entry.id } == true
    }

    var body: some View {
        if let message {
            Button {
                if current { copyReceivedMessage(message.text) }
            } label: { Label(L10n.t(.commonCopy), systemImage: "doc.on.doc") }
        }
        if entry.kind == .files, entry.direction == .received {
            if let index = entry.files.firstIndex(where: { InboxFileKind.image.matches($0.displayName) }) {
                Button {
                    if current {
                        actions.viewFile(entry, index: index, inbox: inbox, library: library, deliveries: deliveries)
                    }
                } label: { Label(L10n.t(.inboxImages), systemImage: "photo.on.rectangle") }
            }
            if entry.files.count == 1 {
                previewButton(index: 0, title: L10n.t(.inboxPreview))
            } else {
                Menu(L10n.t(.inboxPreview)) {
                    ForEach(entry.files.indices, id: \.self) { index in
                        previewButton(index: index, title: entry.files[index].displayName)
                    }
                }
            }
            Button {
                guard current else { return }
                guard let files = inbox.localFiles(entry, index: nil, account: library.account) else {
                    actions.unavailable = true
                    return
                }
                Task {
                    guard current else { return }
                    let shown = await inbox.reveal(files)
                    if current, !shown { actions.unavailable = true }
                }
            } label: { Label(L10n.t(.inboxRevealFile), systemImage: "folder") }
        }
        if message != nil || entry.kind == .files {
            Button {
                if current { actions.present(.send(target: nil, files: [], source: entry), using: deliveries) }
            } label: { Label(L10n.t(.inboxForward), systemImage: "arrowshape.turn.up.right") }
            if deliveries.selectedCandidate != nil {
                Button {
                    if current {
                        actions.present(.send(target: entry.peerDeviceID, files: [], source: entry), using: deliveries)
                    }
                } label: { Label(L10n.t(.inboxResend), systemImage: "arrow.clockwise") }
            }
        }
        let saved = library.favorite(entry)
        Button {
            if current { library.toggleFavorite(entry) }
        } label: {
            Label(L10n.t(saved ? .inboxUnstar : .inboxStar), systemImage: saved ? "star.slash" : "star")
        }
        Divider()
    }

    private func previewButton(index: Int, title: String) -> some View {
        Button {
            if current { actions.preview(entry, index: index, inbox: inbox, account: library.account) }
        } label: { Label(title, systemImage: "eye") }
    }
}

/// Downsample only images that can still be reached under the saved grant.
/// No thumbnails or copies of received documents are written to disk.
struct InboxThumbnail: View {
    let entry: InboxTimelineEntry
    let index: Int
    @EnvironmentObject private var inbox: InboxController
    @EnvironmentObject private var library: InboxLibrary
    @EnvironmentObject private var actions: InboxActions
    @EnvironmentObject private var deliveries: InboxSendModel
    @State private var image: CGImage?

    var body: some View {
        let isImage = entry.files.indices.contains(index) && InboxFileKind.image.matches(entry.files[index].displayName)
        // Keep the scroll anchor stable when an image finishes decoding.
        Button {
            actions.viewFile(entry, index: index, inbox: inbox, library: library, deliveries: deliveries)
        } label: {
            Group {
                if let image {
                    Image(decorative: image, scale: 2).resizable().scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                } else {
                    Image(systemName: "eye").foregroundStyle(Palette.actionLabel)
                }
            }
            .frame(width: isImage ? 96 : 24, height: isImage ? 72 : 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L10n.t(isImage ? .inboxImages : .inboxPreview))
        .accessibilityLabel(L10n.t(isImage ? .inboxImages : .inboxPreview))
        .task(id: index) {
            image = nil
            guard isImage,
                  let file = inbox.localFiles(entry, index: index, account: library.account) else { return }
            let thumbnail = await downsample(file, pixels: 320)
            if !Task.isCancelled, library.account == inbox.activeAccountID { image = thumbnail }
        }
    }
}

struct InboxPeerDrop: ViewModifier {
    let peer: InboxConversationPeer
    @Binding var failure: Bool
    @EnvironmentObject private var deliveries: InboxSendModel
    @EnvironmentObject private var actions: InboxActions
    @EnvironmentObject private var inbox: InboxController
    @State private var hovered = false
    @State private var present = false

    func body(content: Content) -> some View {
        content
            .onAppear { present = true }
            .onDisappear { present = false }
            .overlay {
                if hovered, peer.candidate?.isSendable == true {
                    RoundedRectangle(cornerRadius: 9).stroke(Palette.actionLabel, lineWidth: 2)
                        .allowsHitTesting(false)
                        .help(L10n.t(.inboxDropTarget))
                }
            }
            .onDrop(of: [.fileURL], isTargeted: $hovered) { providers in
                let library = deliveries.library
                let revision = deliveries.focusRevision
                guard peer.candidate?.isSendable == true, library.account == inbox.activeAccountID else { return false }
                Task { @MainActor in
                    let items = await droppedItems(providers)
                    guard present, library === deliveries.library, library.account == inbox.activeAccountID,
                          revision == deliveries.focusRevision, actions.panel == nil,
                          deliveries.candidates.contains(where: { $0.id == peer.id && $0.isSendable }) else { return }
                    let context = FileDropContext(peer.id)
                    guard case let .accepted(urls) = admitFileDrop(items, isBusy: false, droppedInto: context,
                                                                    nowServing: context),
                          let selection = try? expandSelection(urls) else { failure = true; return }
                    actions.present(.send(target: peer.id, files: selection.files, source: nil), using: deliveries)
                }
                return true
            }
    }
}

private func downsample(_ file: InboxLocalFiles, pixels: Int) async -> CGImage? {
    await Task.detached(priority: .utility) { () -> CGImage? in
        guard let url = file.urls.first,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return withExtendedLifetime(file) {
            CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: pixels
            ] as CFDictionary)
        }
    }.value
}

private struct InboxImageBrowser: View {
    let peer: String
    let images: [InboxImagePosition]
    @State private var current: Int
    @EnvironmentObject private var inbox: InboxController
    @EnvironmentObject private var actions: InboxActions
    @EnvironmentObject private var deliveries: InboxSendModel
    @State private var image: CGImage?
    @State private var loading = true
    @State private var scale = 1.0
    @State private var turns = 0
    @State private var loaded: InboxImagePosition?
    @State private var original: InboxSelectionSnapshot?
    @State private var failure: String?
    @State private var exporting = false

    init(peer: String, images: [InboxImagePosition], start: Int) {
        self.peer = peer
        self.images = images
        _current = State(initialValue: start)
    }

    private var entry: InboxTimelineEntry? {
        let item = images[current]
        return inbox.conversations.first { $0.id == peer }?.entries.first {
            $0.id == item.entryID && $0.files.indices.contains(item.index)
        }
    }

    var body: some View {
        let item = images[current]
        let live = entry
        VStack(spacing: 12) {
            HStack {
                Text(live?.files[item.index].displayName ?? L10n.t(.inboxImages))
                    .lineLimit(1).truncationMode(.middle).font(.headline)
                Spacer()
                Button(L10n.t(.commonDone)) { actions.panel = nil }.keyboardShortcut(.cancelAction)
            }
            ZStack {
                if let image, live != nil, loaded == item {
                    GeometryReader { geo in
                        let swap = !turns.isMultiple(of: 2)
                        let w = CGFloat(swap ? image.height : image.width)
                        let h = CGFloat(swap ? image.width : image.height)
                        let fit = min(geo.size.width / w, geo.size.height / h) * scale
                        ScrollView([.horizontal, .vertical]) {
                            Image(decorative: image, scale: 1)
                                .resizable()
                                .frame(width: CGFloat(image.width) * fit, height: CGFloat(image.height) * fit)
                                .rotationEffect(.degrees(Double(turns) * 90))
                                .frame(width: max(geo.size.width, w * fit), height: max(geo.size.height, h * fit))
                        }.id(current)
                    }
                } else if loading {
                    ProgressView(L10n.t(.inboxLoadingImage))
                } else {
                    Text(L10n.t(.inboxUnavailableFile)).multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: .infinity).frame(height: 260)
            HStack(spacing: 12) {
                Button { scale = max(1, scale / 1.5) } label: {
                    Label(L10n.t(.inboxZoomOut), systemImage: "minus.magnifyingglass")
                }.disabled(scale <= 1).help(L10n.t(.inboxZoomOut))
                Text(L10n.number(Int((scale * 100).rounded())) + "%").monospacedDigit()
                Button { scale = min(6, scale * 1.5) } label: {
                    Label(L10n.t(.inboxZoomIn), systemImage: "plus.magnifyingglass")
                }.disabled(scale >= 6).help(L10n.t(.inboxZoomIn))
                Button { turns = (turns + 1) % 4 } label: {
                    Label(L10n.t(.inboxRotate), systemImage: "rotate.right")
                }.help(L10n.t(.inboxRotate))
                Spacer()
                Button { copyImage(item) } label: {
                    Label(L10n.t(.inboxOriginalCopy), systemImage: "doc.on.doc")
                }.help(L10n.t(.inboxOriginalCopy)).keyboardShortcut("c", modifiers: .command)
                Button { Task { await saveImage(item) } } label: {
                    Label(L10n.t(.inboxSaveOriginal), systemImage: "square.and.arrow.down")
                }.help(L10n.t(.inboxSaveOriginal)).keyboardShortcut("s", modifiers: .command)
            }
            .labelStyle(.iconOnly)
            .disabled(image == nil || loaded != item || exporting)
            if let failure { Text(failure).font(.caption) }
            HStack(spacing: 16) {
                Button { if current > 0 { current -= 1 } } label: {
                    Label(L10n.t(.inboxPreviousImage), systemImage: "chevron.left")
                }
                .keyboardShortcut(.leftArrow, modifiers: []).disabled(current == 0)
                Text(L10n.number(current + 1) + " / " + L10n.number(images.count)).monospacedDigit()
                Button { if current + 1 < images.count { current += 1 } } label: {
                    Label(L10n.t(.inboxNextImage), systemImage: "chevron.right")
                }
                .keyboardShortcut(.rightArrow, modifiers: []).disabled(current + 1 == images.count)
            }
            .labelStyle(.iconOnly)
        }
        .task(id: item) {
            failure = nil
            scale = 1
            turns = 0
            loaded = nil
            original = nil
            image = nil
            loading = true
            let account = deliveries.library.account
            guard let live, let file = inbox.localFiles(live, index: item.index, account: account),
                  let stamp = InboxSelectionSnapshot(file.files) else { loading = false; return }
            let decoded = await downsample(file, pixels: 2048)
            guard !Task.isCancelled, item == images[current] else { return }
            if let checked = inbox.localFiles(live, index: item.index, account: account),
               stamp.stillMatches(checked.files) {
                image = decoded
                loaded = item
                original = stamp
            }
            loading = false
        }
    }

    private func checkedFile(_ item: InboxImagePosition) -> InboxLocalFiles? {
        guard item == loaded, item == images[current], let entry,
              let file = inbox.localFiles(entry, index: item.index, account: deliveries.library.account),
              original?.stillMatches(file.files) == true else { return nil }
        return file
    }

    private func copyImage(_ item: InboxImagePosition) {
        guard let file = checkedFile(item), let url = file.urls.first,
              let fullImage = NSImage(contentsOf: url) else {
            failure = L10n.t(.inboxUnavailableFile)
            return
        }
        defer { withExtendedLifetime(file) {} }
        let board = NSPasteboard.general
        board.clearContents()
        failure = board.writeObjects([fullImage]) ? nil : L10n.t(.inboxUnavailableFile)
    }

    private func saveImage(_ item: InboxImagePosition) async {
        guard !exporting, let entry, let library = actions.panel?.library,
              library === deliveries.library, checkedFile(item) != nil else {
            failure = L10n.t(.inboxUnavailableFile)
            return
        }
        exporting = true
        defer { exporting = false }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = entry.files[item.index].displayName
        if let type = UTType(filenameExtension: (panel.nameFieldStringValue as NSString).pathExtension) {
            panel.allowedContentTypes = [type]
        }
        guard await panel.begin() == .OK, let destination = panel.url else { return }
        guard library === deliveries.library, actions.panel?.library === library,
              let file = checkedFile(item), let url = file.urls.first else {
            failure = L10n.t(.inboxUnavailableFile)
            return
        }
        defer { withExtendedLifetime(file) {} }
        // The original bytes are copied without applying display transforms.
        // copyItem refuses to replace an existing destination.
        let copied = await Task.detached(priority: .userInitiated) {
            do { try FileManager.default.copyItem(at: url, to: destination); return true }
            catch { return false }
        }.value
        if loaded == item { failure = copied ? nil : L10n.t(.inboxExportFailed) }
    }
}

/// The drag source advertises copy only, even for another folder on this
/// volume. Keep the security scope alive until Finder finishes the drag.
struct InboxFileDrag: NSViewRepresentable {
    let entry: InboxTimelineEntry
    let index: Int?
    @Binding var unavailable: Bool
    @EnvironmentObject private var inbox: InboxController
    @EnvironmentObject private var library: InboxLibrary
    @EnvironmentObject private var deliveries: InboxSendModel

    func makeNSView(context: Context) -> Handle { Handle() }

    func updateNSView(_ view: Handle, context: Context) {
        view.toolTip = L10n.t(.inboxDragCopy)
        view.image = NSImage(systemSymbolName: "circle.grid.2x2.fill", accessibilityDescription: view.toolTip)
        view.resolve = { [library, inbox, deliveries] in
            guard library === deliveries.library,
                  let files = inbox.localFiles(entry, index: index, account: library.account) else {
                unavailable = true
                return nil
            }
            return files
        }
    }

    final class Handle: NSImageView, NSDraggingSource {
        var resolve: (() -> InboxLocalFiles?)?
        private var held: InboxLocalFiles?
        private var start: NSPoint?

        override func resetCursorRects() {
            super.resetCursorRects()
            addCursorRect(bounds, cursor: .openHand)
        }

        override func mouseDown(with event: NSEvent) { start = event.locationInWindow }
        override func mouseUp(with event: NSEvent) { start = nil }

        override func mouseDragged(with event: NSEvent) {
            let point = event.locationInWindow
            guard let start, hypot(point.x - start.x, point.y - start.y) >= 3 else { return }
            self.start = nil
            guard let files = resolve?(), let image else { return }
            held = files
            let items = files.urls.map { url in
                let item = NSDraggingItem(pasteboardWriter: url as NSURL)
                item.setDraggingFrame(bounds, contents: image)
                return item
            }
            beginDraggingSession(with: items, event: event, source: self)
        }

        func draggingSession(_ session: NSDraggingSession,
                             sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint,
                             operation: NSDragOperation) { held = nil }
    }
}

private struct DeviceNoteEditor: View {
    let request: InboxActions.Request
    let peer: String
    let label: String
    @EnvironmentObject private var actions: InboxActions
    @EnvironmentObject private var deliveries: InboxSendModel
    @EnvironmentObject private var inbox: InboxController
    @State private var value = ""
    @State private var failed = false
    @FocusState private var editing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.t(.inboxDeviceNote)).font(.title3.bold())
            Text(label).lineLimit(2).truncationMode(.middle)
            TextField(L10n.t(.inboxDeviceNoteLimit), text: $value)
                .focused($editing).accessibilityIdentifier("inbox-nickname")
            Text(L10n.t(.inboxDeviceNoteInfo)).foregroundStyle(Palette.textSecondary)
            if failed { Text(L10n.t(.inboxDeviceNoteFailed)).foregroundStyle(.red) }
            HStack {
                Button(L10n.t(.commonClear)) { value = "" }.disabled(value.isEmpty)
                Spacer()
                Button(L10n.t(.commonCancel)) { actions.panel = nil }.keyboardShortcut(.cancelAction)
                Button(L10n.t(.commonDone)) {
                    guard actions.panel?.id == request.id, inbox.activeAccountID == request.library.account,
                          deliveries.focusRevision == request.revision else { return }
                    do {
                        try deliveries.setNickname(value, for: peer, in: request.library)
                        actions.panel = nil
                    } catch { failed = true }
                }.keyboardShortcut(.defaultAction).disabled(value.count > 40)
            }
        }
        .onAppear { value = deliveries.nickname(peer); editing = true }
    }
}
