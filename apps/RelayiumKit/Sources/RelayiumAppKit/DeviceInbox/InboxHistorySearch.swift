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
            var found: [Match] = []
            for peer in inbox.conversations {
                let device = inbox.displayName(for: peer)
                for entry in peer.entries {
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    let values: [String]
                    if entry.kind == .message {
                        let message = entry.direction == .sent ? inbox.sentMessage(for: entry) : inbox.message(for: entry)
                        values = [message?.text ?? ""]
                    } else {
                        values = entry.sentFiles.map(\.name) + entry.files.map(\.displayName)
                    }
                    let matched = values.first { $0.localizedCaseInsensitiveContains(term) }
                    guard matched != nil || device.localizedCaseInsensitiveContains(term) else { continue }
                    let value = matched ?? values.first ?? ""
                    let start = value.range(of: term, options: [.caseInsensitive])?.lowerBound ?? value.startIndex
                    found.append(Match(id: entry.id, peer: peer.peerDeviceID, device: device,
                                       summary: String(value[start...].prefix(120)), date: entry.at))
                }
            }
            guard !Task.isCancelled else { return }
            matches = found.sorted { $0.date > $1.date }
            complete = true
        }
    }
    private struct SearchKey: Equatable {
        let query: String
        let conversations: [InboxConversation]
        let account: String?
    }
}
