import SwiftUI
import RelayiumAppKit

@MainActor
final class InboxBatchSelection: ObservableObject {
    @Published var active = false
    @Published var ids = Set<String>()

    func reset(enabled: Bool = false) {
        active = enabled
        ids.removeAll()
    }
}

@MainActor private struct ForwardSource {
    var text: String?
    var local: InboxLocalFiles?
    var picked: SelectionStore?
    var snapshot: InboxSelectionSnapshot?
    var files: [SelectedFile] { local?.files ?? picked?.files ?? [] }

    var ready: Bool {
        if let text { return InboxTextDraft(text).isSendable }
        return snapshot != nil && !files.isEmpty
    }
}

struct InboxBatchReview: View {
    let request: InboxActions.Request
    let entries: [InboxTimelineEntry]
    @ObservedObject var selection: InboxBatchSelection
    @EnvironmentObject private var actions: InboxActions
    @EnvironmentObject private var deliveries: InboxSendModel
    @EnvironmentObject private var inbox: InboxController
    @EnvironmentObject private var session: AccountSession
    @State private var sources: [String: ForwardSource] = [:]
    @State private var target: String?
    @State private var running = false
    @State private var submitted = 0
    @State private var stopAfterCurrent = false
    @State private var stopped: String?
    @State private var operation: Task<Void, Never>?

    private var choices: [InboxSendCandidate] {
        let needsText = entries.contains { $0.kind == .message }
        return deliveries.candidates.filter { $0.isSendable && (!needsText || $0.canReceiveText) }
    }

    private var current: Bool {
        actions.panel?.id == request.id && deliveries.library === request.library &&
            deliveries.focusRevision == request.revision && request.library.account == inbox.activeAccountID
    }

    private var allReady: Bool {
        !entries.isEmpty && entries.allSatisfy { sources[$0.id]?.ready == true }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.t(.inboxForwardReview)).font(.title3.bold())
            if let first = entries.first,
               let peer = inbox.conversations.first(where: { $0.id == first.peerDeviceID }) {
                Text(L10n.t(.inboxForwardSource, [deliveries.localName(peer.id, original: inbox.displayName(for: peer))]))
                    .lineLimit(2).truncationMode(.middle)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(entries) { entry in
                        HStack {
                            if !selection.ids.contains(entry.id) {
                                Image(systemName: "checkmark").accessibilityHidden(true)
                            }
                            sourceView(entry)
                        }
                        Divider()
                    }
                }
            }.frame(maxHeight: 215)
            if choices.isEmpty {
                Text(L10n.t(.inboxNoDeviceMatches))
            } else {
                Picker(L10n.t(.inboxChooseTarget), selection: $target) {
                    Text(L10n.t(.inboxChooseTarget)).tag(String?.none)
                    ForEach(choices) { device in
                        Text(deliveries.recipientLabel(device)).tag(Optional(device.id))
                    }
                }.disabled(running || stopped != nil)
            }
            if let stopped { InlineMessage(.failure, stopped) }
            HStack {
                if running || stopped != nil {
                    Text(L10n.t(.inboxForwardProgress, [L10n.number(submitted), L10n.number(entries.count)]))
                }
                Spacer()
                if running {
                    Button(L10n.t(stopAfterCurrent ? .inboxStoppingAfterCurrent : .inboxStopAfterCurrent)) {
                        stopAfterCurrent = true
                    }
                    .keyboardShortcut(.cancelAction)
                    .disabled(stopAfterCurrent || submitted + 1 >= entries.count)
                } else {
                    Button(L10n.t(stopped == nil ? .commonCancel : .commonDone)) { actions.panel = nil }
                        .keyboardShortcut(.cancelAction)
                }
                if let device = choices.first(where: { $0.id == target }), stopped == nil {
                    Button(L10n.t(.inboxForwardStart, [deliveries.recipientLabel(device)])) {
                        guard current, !running, allReady else { return }
                        running = true
                        operation = Task { await submit(to: device.id) }
                    }
                    .buttonStyle(.referencePrimary)
                    .disabled(!allReady || running || deliveries.directory != .loaded)
                    .accessibilityIdentifier("inbox-batch-send")
                }
            }
        }
        .interactiveDismissDisabled(running)
        .onDisappear { operation?.cancel() }
        .onAppear {
            guard current else { return }
            for entry in entries where sources[entry.id] == nil {
                if entry.kind == .message {
                    sources[entry.id] = ForwardSource(text: message(entry))
                } else if entry.direction == .received {
                    let local = inbox.localFiles(entry, index: nil, account: request.library.account)
                    sources[entry.id] = ForwardSource(local: local, snapshot: InboxSelectionSnapshot(local?.files ?? []))
                }
            }
            if let token = session.bearerToken { deliveries.refreshTargets(token: token) }
        }
    }

    private func message(_ entry: InboxTimelineEntry) -> String? {
        entry.direction == .received ? inbox.message(for: entry)?.text : inbox.sentMessage(for: entry)?.text
    }

    @ViewBuilder private func sourceView(_ entry: InboxTimelineEntry) -> some View {
        let source = sources[entry.id]
        if entry.kind == .message {
            Text(source?.text ?? L10n.t(.inboxPickAgain)).lineLimit(3)
        } else {
            VStack(alignment: .leading) {
                Text(InboxTimelinePresentation.fileNames(of: entry)).lineLimit(3)
                if entry.direction == .sent {
                    Button(L10n.t(.inboxLocateOriginal)) {
                        let store = SelectionStore()
                        chooseFilesOrFolders(into: store)
                        let files = store.files
                        guard current, !files.isEmpty else { return }
                        let matches = InboxSelectionSnapshot.matches(entry, files: files)
                        sources[entry.id] = ForwardSource(picked: store,
                            snapshot: matches ? InboxSelectionSnapshot(files) : nil)
                    }.disabled(running || stopped != nil)
                    if let source {
                        if source.ready { PendingFileList(files: source.files).frame(maxHeight: 88) }
                        else { Text(L10n.t(.inboxSourceMismatch)).foregroundStyle(.red) }
                    }
                } else if source?.ready != true {
                    Text(L10n.t(.inboxUnavailableFile)).foregroundStyle(.red)
                }
            }
        }
    }

    /// Reopen each received file under its current folder authority. A plan that
    /// was persisted but not confirmed is recovered via its existing job only.
    @MainActor private func submit(to destination: String) async {
        defer { running = false; operation = nil }
        for entry in entries {
            guard !Task.isCancelled, current else { return }
            if stopAfterCurrent {
                stopped = L10n.t(.inboxForwardStopped)
                return
            }
            guard selection.ids.contains(entry.id), entry.peerDeviceID == entries.first?.peerDeviceID,
                  let live = inbox.conversations.first(where: { $0.id == entry.peerDeviceID })?
                    .entries.first(where: { $0.id == entry.id }),
                  live.kind == entry.kind, live.files == entry.files, live.sentFiles == entry.sentFiles,
                  let source = sources[entry.id], source.ready,
                  choices.contains(where: { $0.id == destination }), let token = session.bearerToken,
                  case .allowed = AccountGate.from(session.state, bearer: token) else {
                stopped = L10n.t(.inboxForwardStopped)
                return
            }
            let content: InboxSendModel.ForwardContent
            if let text = source.text, message(live) == text {
                content = .message(text)
            } else {
                guard source.snapshot?.stillMatches(source.files) == true,
                      entry.direction == .sent
                        ? InboxSelectionSnapshot.matches(live, files: source.files)
                        : inbox.localFiles(live, index: nil, account: request.library.account)?.files == source.files
                else { stopped = L10n.t(.inboxPickAgain); return }
                content = .files(source.files)
            }
            let result = await deliveries.forwardOne(content, to: destination, token: token, in: request.library)
            withExtendedLifetime(source) {}
            guard current else { return }
            if result != .refused { selection.ids.remove(entry.id) }
            guard result == .submitted else {
                stopped = L10n.t(result == .pending ? .inboxForwardPending : .inboxForwardStopped)
                return
            }
            submitted += 1
        }
        selection.reset()
        actions.panel = nil
    }
}
