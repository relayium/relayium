import SwiftUI
import RelayiumAppKit

/// Current-device search, its file collection and account-wide favorites share
/// one result list. Choosing a result opens the original, not a copied body.
struct InboxBrowser: View {
    let mode: InboxBrowseMode
    let peerID: String?
    @ObservedObject var library: InboxLibrary
    @EnvironmentObject private var inbox: InboxController
    @EnvironmentObject private var deliveries: InboxSendModel
    @EnvironmentObject private var actions: InboxActions
    @State private var query = ""
    @State private var kind = InboxFileKind.all
    @State private var hits: [InboxHistoryHit] = []
    @State private var busy = false
    @FocusState private var focused: Bool
    @State private var revealFailed = false

    private var title: String {
        switch mode {
        case .search: return L10n.t(.inboxFind)
        case .files: return L10n.t(.inboxFiles)
        case .favorites: return L10n.t(.inboxFavorites)
        }
    }

    private struct Lookup: Equatable {
        let conversations: [InboxConversation]
        let query: String
        let kind: InboxFileKind
        let revision: Int
    }

    var body: some View {
        let conversations = inbox.conversations.filter { peerID == nil || $0.id == peerID }
        let key = Lookup(conversations: conversations, query: query, kind: kind, revision: library.revision)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title).font(.title3.weight(.semibold))
                Spacer()
                if busy { ProgressView(title).labelsHidden().controlSize(.small) }
                Button(L10n.t(.commonDone)) { actions.panel = nil }.keyboardShortcut(.cancelAction)
            }
            HStack {
                TextField(L10n.t(mode == .files ? .inboxFindFiles : .inboxFindHint), text: $query)
                    .textFieldStyle(.roundedBorder).focused($focused)
                    .accessibilityIdentifier("inbox-browser-search")
                if mode == .files {
                    Menu {
                        ForEach(InboxFileKind.allCases, id: \.self) { type in
                            Button {
                                kind = type
                            } label: {
                                Label(type.title, systemImage: kind == type ? "checkmark" : "doc")
                            }
                        }
                    } label: { Text(kind.title) }
                    .fixedSize()
                }
            }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if hits.isEmpty && !busy {
                        let prompt = query.isEmpty && mode == .search ? L10n.t(.inboxFindHint)
                            : L10n.t(mode == .favorites && query.isEmpty ? .inboxFavoritesEmpty : .inboxSearchEmpty)
                        Text(prompt).foregroundStyle(Palette.textSecondary).padding(.vertical, 12)
                    }
                    ForEach(hits) { hit in
                        result(hit)
                        Divider()
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 300)
            .id(query + kind.title)
        }
        .alert(L10n.t(.inboxUnavailableFile), isPresented: $revealFailed) {
            Button(L10n.t(.commonDone)) {}
        }
        .onAppear { focused = true }
        .task(id: key) { await lookup(key) }
    }

    private func result(_ hit: InboxHistoryHit) -> some View {
        HStack(spacing: 10) {
            Button {
                guard library === deliveries.library, library.account == inbox.activeAccountID,
                      inbox.conversations.first(where: { $0.id == hit.entry.peerDeviceID })?
                        .entries.contains(where: { $0.id == hit.entry.id }) == true else { return }
                actions.panel = nil
                deliveries.focusPeer(hit.entry.peerDeviceID, entryID: hit.entry.id, fileIndex: hit.file)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    let device = inbox.conversations.first { $0.id == hit.entry.peerDeviceID }
                    if let index = hit.file {
                        let name = hit.entry.direction == .received
                            ? hit.entry.files[index].displayName : hit.entry.sentFiles[index].name
                        Label(name, systemImage: InboxFileKind.image.matches(name) ? "photo" : "doc")
                            .font(.body.weight(.medium)).lineLimit(2).truncationMode(.middle)
                    }
                    HStack {
                        Text(InboxTimelinePresentation.direction(of: hit.entry,
                                 peerName: device.map { inbox.displayName(for: $0) } ?? ""))
                            .lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(InboxTimelinePresentation.at(hit.entry)).fixedSize()
                    }
                    .font(.caption).foregroundStyle(Palette.textSecondary)
                    if hit.file == nil {
                        Label(hit.snippet, systemImage: "text.bubble").lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L10n.t(.inboxOpenRecord))
            if let index = hit.file, hit.entry.direction == .received {
                InboxFileDrag(entry: hit.entry, index: index, unavailable: $revealFailed)
                    .environmentObject(library)
                    .frame(width: 20, height: 22)
                revealButton(hit.entry, index: index)
                    .labelStyle(.iconOnly).help(L10n.t(.inboxRevealFile))
                    .accessibilityIdentifier("inbox-browser-reveal")
                Button {
                    actions.panel = nil
                    actions.preview(hit.entry, index: index, inbox: inbox, account: library.account)
                } label: { Label(L10n.t(.inboxPreview), systemImage: "eye") }
                    .labelStyle(.iconOnly).help(L10n.t(.inboxPreview))
            }
            if mode == .favorites {
                Button { library.toggleFavorite(hit.entry) } label: {
                    Label(L10n.t(.inboxUnstar), systemImage: "star.fill")
                }.labelStyle(.iconOnly).help(L10n.t(.inboxUnstar))
            }
        }
        .contextMenu {
            if let index = hit.file, hit.entry.direction == .received {
                revealButton(hit.entry, index: index)
            }
        }
    }

    private func revealButton(_ entry: InboxTimelineEntry, index: Int) -> some View {
        Button {
            Task {
                guard library === deliveries.library,
                      let file = inbox.localFiles(entry, index: index, account: library.account),
                      await inbox.reveal(file) else { revealFailed = true; return }
            }
        } label: { Label(L10n.t(.inboxRevealFile), systemImage: "folder") }
    }

    @MainActor
    private func lookup(_ key: Lookup) async {
        hits = []
        busy = false
        let term = key.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty || mode != .search else { return }
        busy = true
        if !term.isEmpty {
            do { try await Task.sleep(nanoseconds: 180_000_000) } catch { return }
        }
        var list = key.conversations.flatMap(\.entries)
        if mode == .favorites {
            list = list.filter { library.favorite($0) }.sorted { $0.at > $1.at }
        }
        var pending: [InboxHistoryHit] = []
        for (index, entry) in list.enumerated() {
            if index.isMultiple(of: 24) {
                await Task.yield()
                guard !Task.isCancelled, library === deliveries.library,
                      library.account == inbox.activeAccountID else { return }
            }
            pending += InboxHistoryHit.matches(entry, term: term, mode: mode, kind: key.kind) {
                (entry.direction == .received ? inbox.message(for: entry) : inbox.sentMessage(for: entry))?.text
            }
            if pending.count >= 40 { hits += pending; pending.removeAll() }
        }
        guard !Task.isCancelled else { return }
        hits += pending
        busy = false
    }
}

private extension InboxFileKind {
    var title: String {
        switch self {
        case .all: return L10n.t(.inboxAllFiles)
        case .image: return L10n.t(.inboxImages)
        case .document: return L10n.t(.inboxDocuments)
        case .media: return L10n.t(.inboxMedia)
        case .other: return L10n.t(.inboxOther)
        }
    }
}
