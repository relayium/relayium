import SwiftUI

/// Search only the current account's on-device history. Load protected bodies on demand.
public struct InboxHistorySearch: View {
    @ObservedObject var inbox: InboxController
    let open: (String, String) -> Void
    @State private var query = ""
    @State private var matches: [Match] = []
    private static let pageSize = 20
    @State private var visibleCount = Self.pageSize
    @State private var complete = false

    struct Match: Identifiable {
        let id: String
        let peer: String
        let device: String
        let summary: String
        let date: Date
    }

    public init(inbox: InboxController, open: @escaping (String, String) -> Void) {
        self.inbox = inbox
        self.open = open
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(L10n.t(.inboxSearchHistory), text: $query)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("inbox-history-search")
            if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if complete && matches.isEmpty { Text(L10n.t(.inboxSearchEmpty)).font(.caption) }
                ForEach(matches.prefix(visibleCount)) { hit in
                    Button { open(hit.peer, hit.id) } label: {
                        VStack(alignment: .leading) {
                            Text(hit.device).bold()
                            Text(hit.summary).lineLimit(2)
                            Text(hit.date.formatted()).font(.caption)
                        }
                    }
                    .accessibilityIdentifier("inbox-search-result." + hit.id)
                }
                if matches.count > visibleCount {
                    Button(L10n.t(.inboxSearchMore)) { visibleCount += Self.pageSize }
                }
            }
        }
        .onChange(of: query) { _ in visibleCount = Self.pageSize }
        .onChange(of: inbox.activeAccountID) { _ in visibleCount = Self.pageSize }
        .task(id: SearchKey(query: query, conversations: inbox.conversations, account: inbox.activeAccountID)) {
            matches = []
            complete = false
            let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty else { return }
            do { try await Task.sleep(nanoseconds: 180_000_000) } catch { return }
            let account = inbox.activeAccountID
            var names: [String: String] = [:]
            for peer in inbox.conversations { names[peer.peerDeviceID] = inbox.displayName(for: peer) }
            let labels = names
            await inbox.searchHistory(inbox.conversations.flatMap(\.entries), term: term,
                                      mode: .search, kind: .all, account: account, overviewNames: labels) { batch in
                guard !Task.isCancelled, account == inbox.activeAccountID else { return }
                matches.append(contentsOf: batch.map { hit in
                    let peer = hit.entry.peerDeviceID
                    return Match(id: hit.entry.id, peer: peer, device: labels[peer] ?? "",
                                 summary: String(hit.snippet.prefix(120)), date: hit.entry.at)
                })
            }
            guard !Task.isCancelled, account == inbox.activeAccountID else { return }
            complete = true
        }
    }
    private struct SearchKey: Equatable {
        let query: String
        let conversations: [InboxConversation]
        let account: String?
    }
}
