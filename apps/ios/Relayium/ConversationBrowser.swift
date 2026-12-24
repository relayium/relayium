import SwiftUI
import RelayiumAppKit

/// Current-device search, its file collection and account-wide favorites share
/// one result list. Choosing a result opens the original, not a copied body.
struct ConversationBrowser: View {
    let mode: InboxBrowseMode
    let peerID: String?
    @ObservedObject var library: InboxLibrary
    @ObservedObject var inbox: InboxController
    @ObservedObject var deliveries: InboxSendModel
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var kind = InboxFileKind.all
    @State private var hits: [InboxHistoryHit] = []
    @State private var busy = false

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
        NavigationStack {
            List {
                if mode == .files {
                    Picker(L10n.t(.inboxFiles), selection: $kind) {
                        ForEach(InboxFileKind.allCases, id: \.self) { value in
                            Text(value.title).tag(value)
                        }
                    }
                }
                if busy { ProgressView() }
                if !busy && hits.isEmpty {
                    Text(query.isEmpty && mode == .search ? L10n.t(.inboxFindHint)
                        : L10n.t(mode == .favorites && query.isEmpty ? .inboxFavoritesEmpty : .inboxSearchEmpty))
                        .foregroundStyle(Palette.supportingLabel)
                }
                ForEach(hits) { hit in
                    Button {
                        guard library === deliveries.library, library.account == inbox.activeAccountID,
                              inbox.conversations.first(where: { $0.id == hit.entry.peerDeviceID })?
                                .entryIDs.contains(hit.entry.id) == true else { return }
                        dismiss()
                        deliveries.focusPeer(hit.entry.peerDeviceID, entryID: hit.entry.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            let device = inbox.conversations.first { $0.id == hit.entry.peerDeviceID }
                            Text(InboxTimelinePresentation.direction(of: hit.entry,
                                peerName: device.map { inbox.displayName(for: $0) } ?? ""))
                                .font(.caption).foregroundStyle(Palette.supportingLabel)
                            Label(hit.snippet, systemImage: hit.file == nil ? "text.bubble" : "doc") // nonlocalized: SF Symbol names
                                .lineLimit(3).truncationMode(.middle)
                            Text(InboxTimelinePresentation.at(hit.entry)).font(.caption2).foregroundStyle(Palette.supportingLabel)
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("inbox-browser-hit")
                    .swipeActions {
                        if mode == .favorites {
                            Button(L10n.t(.inboxUnstar)) {
                                if library === deliveries.library, library.favorite(hit.entry) {
                                    library.toggleFavorite(hit.entry)
                                }
                            }.tint(Palette.warningLabel)
                        }
                    }
                }
            }
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: L10n.t(mode == .files ? .inboxFindFiles : .inboxFindHint))
            .toolbar { Button(L10n.t(.commonDone)) { dismiss() }.accessibilityIdentifier("inbox-browser-close") }
            .task(id: key) { await lookup(key) }
        }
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
