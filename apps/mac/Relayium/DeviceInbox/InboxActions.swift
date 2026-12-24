import SwiftUI
import RelayiumAppKit
import QuickLook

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

    func reset() {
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
                inbox.reveal(files)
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
    @EnvironmentObject private var inbox: InboxController
    @EnvironmentObject private var library: InboxLibrary
    @EnvironmentObject private var actions: InboxActions
    @State private var image: CGImage?

    var body: some View {
        let isImage = entry.files.first.map { InboxFileKind.image.matches($0.displayName) } ?? false
        // Keep the scroll anchor stable when an image finishes decoding.
        Button {
            actions.preview(entry, index: 0, inbox: inbox, account: library.account)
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
        .help(L10n.t(.inboxPreview))
        .accessibilityLabel(L10n.t(.inboxPreview))
        .task(id: entry.id) {
            image = nil
            guard isImage,
                  let file = inbox.localFiles(entry, index: 0, account: library.account) else { return }
            let thumbnail = await Task.detached(priority: .utility) { () -> CGImage? in
                guard let url = file.urls.first,
                      let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                return withExtendedLifetime(file) {
                    CGImageSourceCreateThumbnailAtIndex(source, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 320
                    ] as CFDictionary)
                }
            }.value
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
