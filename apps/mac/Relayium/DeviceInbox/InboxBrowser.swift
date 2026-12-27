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
    @State private var order = InboxHistoryOrder.newest
    @State private var selectedPeer: String?
    @State private var filterDay = false
    @State private var day = Date()
    @State private var cursor: Int?
    @State private var refresh = 0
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
        let order: InboxHistoryOrder
        let day: Date?
        let refresh: Int
    }

    var body: some View {
        let conversations = inbox.conversations.filter { selectedPeer == nil || $0.id == selectedPeer }
        let key = Lookup(conversations: conversations, query: query, kind: kind, revision: library.revision,
                         order: order, day: filterDay ? day : nil, refresh: refresh)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title).font(.title3.weight(.semibold))
                Spacer()
                if busy { ProgressView(title).labelsHidden().controlSize(.small) }
                if !hits.isEmpty {
                    Text(cursor.map { L10n.number($0 + 1) + " / " + L10n.number(hits.count) }
                         ?? L10n.number(hits.count)).monospacedDigit().font(.caption)
                    Button { move(-1) } label: { Image(systemName: "chevron.up") }
                        .keyboardShortcut("g", modifiers: [.command, .shift]).help(L10n.t(.inboxPreviousHit))
                    Button { move(1) } label: { Image(systemName: "chevron.down") }
                        .keyboardShortcut("g", modifiers: .command).help(L10n.t(.inboxNextHit))
                }
                Button(L10n.t(.commonDone)) { actions.panel = nil }.keyboardShortcut(.cancelAction)
            }
            HStack {
                TextField(L10n.t(mode == .files ? .inboxFindFiles : .inboxFindHint), text: $query)
                    .textFieldStyle(.roundedBorder).focused($focused)
                    .onSubmit {
                        if let cursor, hits.indices.contains(cursor) { open(hits[cursor]) }
                        else if let first = hits.first { open(first) }
                    }
                    .accessibilityIdentifier("inbox-browser-search")
                Picker(L10n.t(.inboxSortFiles), selection: $order) {
                    Text(L10n.t(.inboxRecentFirst)).tag(InboxHistoryOrder.newest)
                    Text(L10n.t(.inboxOldestFirst)).tag(InboxHistoryOrder.oldest)
                    if mode == .files {
                        Text(L10n.t(.inboxByName)).tag(InboxHistoryOrder.name)
                        Text(L10n.t(.inboxBySize)).tag(InboxHistoryOrder.size)
                    }
                }.labelsHidden().frame(width: 126)
                Button { refresh &+= 1 } label: { Image(systemName: "arrow.clockwise") }
                    .help(L10n.t(.commonRefresh))
            }
            HStack {
                Picker(L10n.t(.inboxAllPeers), selection: $selectedPeer) {
                    Text(L10n.t(.inboxAllPeers)).tag(String?.none)
                    ForEach(inbox.conversations) { peer in
                        Text(deliveries.localName(peer.id, original: inbox.displayName(for: peer))).tag(Optional(peer.id))
                    }
                }.labelsHidden().frame(maxWidth: .infinity)
                Picker(L10n.t(.inboxFiles), selection: $kind) {
                    ForEach(InboxFileKind.allCases, id: \.self) { type in
                        Text(type.title).tag(type)
                    }
                }.labelsHidden().frame(width: 112)
                Toggle(L10n.t(.inboxDayFilter), isOn: $filterDay)
                    .toggleStyle(.button).fixedSize()
                if filterDay {
                    DatePicker(L10n.t(.inboxDayFilter), selection: $day, displayedComponents: .date)
                        .labelsHidden().datePickerStyle(.field).fixedSize()
                }
            }
            .controlSize(.small)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        if hits.isEmpty && !busy {
                            let prompt = query.isEmpty && mode == .search ? L10n.t(.inboxFindHint)
                                : L10n.t(mode == .favorites && query.isEmpty ? .inboxFavoritesEmpty : .inboxSearchEmpty)
                            Text(prompt).foregroundStyle(Palette.textSecondary).padding(.vertical, 12)
                        }
                        ForEach(hits) { hit in
                            result(hit)
                                .padding(3)
                                .background(currentID == hit.id ? Palette.actionSurface : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 6))
                                .id(hit.id)
                            Divider()
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 300)
                .id(query + kind.title + (selectedPeer ?? "") + String(describing: order) + String(describing: key.day))
                .onChange(of: currentID) { id in
                    if let id { proxy.scrollTo(id, anchor: .center) }
                }
            }
        }
        .alert(L10n.t(.inboxUnavailableFile), isPresented: $revealFailed) {
            Button(L10n.t(.commonDone)) {}
        }
        .onAppear { selectedPeer = peerID; focused = true }
        .task(id: key) { await lookup(key) }
    }

    private var currentID: InboxHistoryHit.ID? {
        guard let cursor, hits.indices.contains(cursor) else { return nil }
        return hits[cursor].id
    }

    private func move(_ step: Int) {
        guard !hits.isEmpty else { return }
        cursor = ((cursor ?? (step > 0 ? -1 : 0)) + step + hits.count) % hits.count
    }

    private func open(_ hit: InboxHistoryHit) {
        guard library === deliveries.library, library.account == inbox.activeAccountID,
              inbox.conversations.first(where: { $0.id == hit.entry.peerDeviceID })?
                .entries.contains(where: { $0.id == hit.entry.id }) == true else { return }
        actions.remember(hits, selected: hit, library: library)
        actions.panel = nil
        deliveries.focusPeer(hit.entry.peerDeviceID, entryID: hit.entry.id, fileIndex: hit.file)
    }

    private func result(_ hit: InboxHistoryHit) -> some View {
        HStack(spacing: 10) {
            Button {
                open(hit)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    let device = inbox.conversations.first { $0.id == hit.entry.peerDeviceID }
                    if let index = hit.file {
                        let name = hit.entry.direction == .received
                            ? hit.entry.files[index].displayName : hit.entry.sentFiles[index].name
                        Label {
                            Text(marked(name)).font(.body.weight(.medium)).lineLimit(2).truncationMode(.middle)
                        } icon: {
                            Image(systemName: InboxFileKind.image.matches(name) ? "photo" : "doc")
                        }
                        HStack {
                            let suffix = (name as NSString).pathExtension.uppercased()
                            Text(suffix.isEmpty ? L10n.t(.inboxFileType) : suffix).lineLimit(1)
                            if let size = hit.fileSize { Text(L10n.bytes(size)) }
                            if hit.unavailable {
                                Label(L10n.t(.inboxUnavailableBadge), systemImage: "exclamationmark.triangle")
                                    .foregroundStyle(Palette.textSecondary)
                            }
                        }.font(.caption).foregroundStyle(Palette.textSecondary)
                    }
                    HStack {
                        Text(InboxTimelinePresentation.direction(of: hit.entry,
                                 peerName: device.map { deliveries.localName($0.id, original: inbox.displayName(for: $0)) } ?? ""))
                            .lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(InboxTimelinePresentation.at(hit.entry)).fixedSize()
                    }
                    .font(.caption).foregroundStyle(Palette.textSecondary)
                    if hit.file == nil {
                        Text(marked(hit.snippet)).lineLimit(3)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L10n.t(.inboxOpenRecord))
            if let index = hit.file, hit.entry.direction == .received, !hit.unavailable {
                InboxFileDrag(entry: hit.entry, index: index, unavailable: $revealFailed)
                    .environmentObject(library)
                    .frame(width: 20, height: 22)
                revealButton(hit.entry, index: index)
                    .labelStyle(.iconOnly).help(L10n.t(.inboxRevealFile))
                    .accessibilityIdentifier("inbox-browser-reveal")
                Button {
                    if InboxFileKind.image.matches(hit.snippet) {
                        actions.viewFile(hit.entry, index: index, inbox: inbox, library: library, deliveries: deliveries)
                    } else {
                        actions.panel = nil
                        actions.preview(hit.entry, index: index, inbox: inbox, account: library.account)
                    }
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
            if let index = hit.file, hit.entry.direction == .received, !hit.unavailable {
                revealButton(hit.entry, index: index)
            }
        }
    }

    private func marked(_ text: String) -> AttributedString {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var value = AttributedString(text)
        guard !term.isEmpty, let match = text.localizedStandardRange(of: term),
              let range = Range(match, in: value) else { return value }
        value[range].backgroundColor = Palette.action.opacity(0.24)
        value[range].underlineStyle = .single
        return value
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
        cursor = nil
        hits = []
        busy = false
        let term = key.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty || mode != .search else { return }
        busy = true
        if !term.isEmpty {
            do { try await Task.sleep(nanoseconds: 180_000_000) } catch { return }
        }
        let rows = key.conversations.flatMap(\.entries)
        let list = mode == .favorites ? rows.filter { library.favorite($0) } : rows
        await inbox.searchHistory(list, term: term, mode: mode, kind: key.kind, account: library.account,
                                  order: key.order, day: key.day) { batch in
            guard library === deliveries.library, library.account == inbox.activeAccountID else { return }
            hits += batch
        }
        guard !Task.isCancelled else { return }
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

struct InboxStorageView: View {
    @EnvironmentObject private var deliveries: InboxSendModel
    @EnvironmentObject private var inbox: InboxController
    @EnvironmentObject private var actions: InboxActions
    @State private var managing: String?
    @State private var usage: [InboxController.DeviceStorage]?
    @State private var refresh = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L10n.t(.inboxStorageUsage)).font(.title3.bold())
                Spacer()
                Button(L10n.t(.commonRefresh)) { refresh &+= 1 }
                Button(L10n.t(.commonDone)) { actions.panel = nil }.keyboardShortcut(.cancelAction)
            }
            Text(L10n.t(.inboxStorageDetails)).font(.callout).foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            if let managing, let peer = inbox.conversations.first(where: { $0.id == managing }),
               let request = actions.panel {
                InboxRangeCleanup(peer: peer, request: request) {
                    self.managing = nil
                    refresh &+= 1
                }.id(managing)
            } else if let usage {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(usage) { row in
                            if let peer = inbox.conversations.first(where: { $0.id == row.id }) {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(deliveries.localName(peer.id, original: inbox.displayName(for: peer))).fontWeight(.medium).lineLimit(1)
                                        Spacer()
                                        Text(L10n.bytes(row.received + row.messages)).monospacedDigit()
                                        Button(L10n.t(.inboxCleanRange)) { managing = peer.id }
                                            .accessibilityIdentifier("inbox-clean-range." + peer.id)
                                    }
                                    if let first = peer.entries.last {
                                        Text(L10n.t(.inboxHistoryRange, [L10n.number(peer.entries.count),
                                            L10n.date(first.at, dateStyle: .medium, timeStyle: .none)]))
                                            .font(.caption).foregroundStyle(Palette.textSecondary)
                                    }
                                    Text(L10n.t(.inboxUsageDetail, [L10n.bytes(row.messages), L10n.bytes(row.received)]))
                                        .font(.caption).foregroundStyle(Palette.textSecondary)
                                    if row.unavailable > 0 {
                                        Text(L10n.t(.inboxUnavailableCount, [L10n.number(row.unavailable)]))
                                            .font(.caption)
                                    }
                                }
                            }
                        }
                    }
                }.frame(height: 242)
            } else {
                ProgressView(L10n.t(.inboxMeasuringStorage)).frame(maxWidth: .infinity).frame(height: 242)
            }
            Divider()
            Text(L10n.t(.inboxCacheUsage, [L10n.bytes(Int64(URLCache.shared.currentDiskUsage)),
                                           L10n.bytes(Int64(URLCache.shared.currentMemoryUsage))]))
                .font(.caption).foregroundStyle(Palette.textSecondary)
        }
        .task(id: refresh) {
            usage = nil
            let result = await inbox.storageUsage()
            if !Task.isCancelled { usage = result }
        }
    }
}

private struct InboxRangeCleanup: View {
    let peer: InboxConversation
    let request: InboxActions.Request
    let close: () -> Void
    @EnvironmentObject private var deliveries: InboxSendModel
    @EnvironmentObject private var inbox: InboxController
    @State private var filter = InboxHistorySelection.Filter.all
    @State private var limited = false
    @State private var day = Date()
    @State private var measured: InboxHistorySelection?
    @State private var bytes: Int64 = 0
    @State private var confirmation: InboxHistorySelection?
    @State private var failed = false

    var body: some View {
        let scope = InboxHistorySelection(peer, filter: filter, through: limited ? day : nil)
        let name = deliveries.localName(peer.id, original: inbox.displayName(for: peer))
        VStack(alignment: .leading, spacing: 10) {
            Text(name).font(.headline).lineLimit(2).truncationMode(.middle)
            Picker(L10n.t(.inboxCleanScope), selection: $filter) {
                Text(L10n.t(.inboxCleanAll)).tag(InboxHistorySelection.Filter.all)
                Text(L10n.t(.inboxCleanMessages)).tag(InboxHistorySelection.Filter.messages)
                Text(L10n.t(.inboxCleanFiles)).tag(InboxHistorySelection.Filter.files)
            }
            HStack {
                Toggle(L10n.t(.inboxCleanThrough), isOn: $limited)
                DatePicker(L10n.t(.inboxCleanThrough), selection: $day, in: ...Date(),
                           displayedComponents: .date).labelsHidden().disabled(!limited)
            }
            Text(measured == scope
                ? L10n.t(.inboxCleanPreview, [L10n.number(scope.ids.count), L10n.bytes(bytes)])
                : L10n.t(.inboxMeasuringStorage)).fontWeight(.medium)
            Text(L10n.t(.inboxCleanExplain)).foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if failed { Text(L10n.t(.inboxCleanFailed)).foregroundStyle(.red) }
            HStack {
                Button(L10n.t(.commonCancel), action: close)
                Spacer()
                Button(L10n.t(.inboxCleanTitle), role: .destructive) { confirmation = scope }
                    .disabled(scope.ids.isEmpty || measured != scope)
                    .accessibilityIdentifier("inbox-clean-preview")
            }
        }
        .task(id: scope) {
            measured = nil
            let usage = await inbox.storageUsage(only: scope)
            guard !Task.isCancelled, let row = usage.first, row.id == scope.peer else { return }
            bytes = row.messages
            measured = scope
        }
        .confirmationDialog(InboxTimelinePresentation.conversationDeleteTitle(count: confirmation?.ids.count ?? 0),
                            isPresented: Binding(get: { confirmation != nil },
                                                 set: { if !$0 { confirmation = nil } }),
                            presenting: confirmation) { frozen in
            Button(L10n.t(.inboxDeleteConfirmAction), role: .destructive) {
                if inbox.removeLocalHistory(frozen, library: request.library, deliveries: deliveries,
                                            revision: request.revision) { close() }
                else { failed = true }
            }
            Button(L10n.t(.commonCancel), role: .cancel) {}
        } message: { _ in Text(name + "\n" + L10n.t(.inboxCleanExplain)) }
    }
}
