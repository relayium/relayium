#if os(macOS)
import Foundation

/// Only immutable identities observed at preview time can enter the deletion set.
public struct InboxHistorySelection: Equatable, Sendable {
    public enum Filter: Int, CaseIterable, Sendable { case all, messages, files }
    public let peer: String
    public let ids: Set<String>

    public init(_ conversation: InboxConversation, filter: Filter = .all,
                through day: Date? = nil, calendar: Calendar = .current, selected: Set<String>? = nil) {
        peer = conversation.id
        let end = day.map { calendar.dateInterval(of: .day, for: $0)?.end ?? $0 }
        ids = Set(conversation.entries.compactMap { entry in
            guard entry.peerDeviceID == conversation.id, entry.direction == .received || entry.isSavedOnTarget,
                  selected?.contains(entry.id) != false,
                  end.map({ entry.at < $0 }) != false,
                  filter == .all || (filter == .messages ? entry.kind == .message : entry.kind == .files)
            else { return nil }
            return entry.id
        })
    }

    public func remaining(in conversation: InboxConversation?) -> Set<String> {
        guard let conversation, conversation.id == peer else { return [] }
        return Self(conversation, selected: ids).ids
    }
}

@MainActor
public extension InboxController {
    /// Recheck live state before deletion. Never forget marks for rows the store retained.
    @discardableResult
    func removeLocalHistory(_ scope: InboxHistorySelection, library: InboxLibrary,
                            deliveries: InboxSendModel, revision: Int) -> Bool {
        guard let account = library.account, activeAccountID == account, library === deliveries.library,
              revision == deliveries.focusRevision else { return false }
        let conversation = conversations.first { $0.id == scope.peer }
        let safe = scope.remaining(in: conversation)
        guard !safe.isEmpty else { return false }
        deleteConversation(peerDeviceID: scope.peer, observedEntryIDs: safe)
        // A background refresh may not have reflected the durable tombstones yet.
        let removed = safe.intersection(deletedTimelineIDs)
        library.forget(removed)
        if conversation?.entryIDs.subtracting(removed).isEmpty == true { library.remind(scope.peer, false) }
        deliveries.refreshOutstanding()
        return finishedLocalDeletion(safe, observed: conversation)
    }
}
#endif
