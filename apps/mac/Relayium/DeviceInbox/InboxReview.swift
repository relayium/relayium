import SwiftUI
import RelayiumAppKit

/// A separate confirmation never borrows, overwrites or sends the destination's
/// existing text or file draft. The regular sender owns all transfer checks.
struct InboxReview: View {
    let request: InboxActions.Request
    let files: [SelectedFile]
    let source: InboxTimelineEntry?
    @EnvironmentObject private var inbox: InboxController
    @EnvironmentObject private var session: AccountSession
    @EnvironmentObject private var deliveries: InboxSendModel
    @EnvironmentObject private var actions: InboxActions
    @StateObject private var picked = SelectionStore()
    @State private var target: String?
    @State private var text = ""
    @State private var failure: String?
    @State private var received: InboxLocalFiles?
    @State private var snapshot: InboxSelectionSnapshot?

    init(request: InboxActions.Request, target: String?, files: [SelectedFile], source: InboxTimelineEntry?) {
        self.request = request
        self.files = files
        self.source = source
        _target = State(initialValue: target)
    }

    private var choices: [InboxSendCandidate] {
        request.library.ordered(InboxConversationPeer.list(candidates: deliveries.candidates,
            history: inbox.conversations)).compactMap(\.candidate)
    }

    private var selected: InboxSendCandidate? {
        choices.first { $0.id == target && $0.isSendable }
    }

    private var quick: Bool { files.isEmpty && source == nil }
    private var reselect: Bool { source?.kind == .files && source?.direction == .sent }
    private var batch: [SelectedFile] { received?.files ?? (files.isEmpty ? picked.files : files) }
    private var preparing: Bool { deliveries.items.contains { $0.activity == .preparing } }
    private var eligible: Bool {
        guard let selected, deliveries.directory == .loaded, failure == nil, picked.error == nil, !preparing else { return false }
        if !batch.isEmpty { return text.isEmpty && snapshot != nil }
        return selected.canReceiveText && InboxTextDraft(text).isSendable
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L10n.t(.inboxChooseTarget)).font(.title3.weight(.semibold))
                Spacer()
                Button(L10n.t(.commonRefresh)) { refresh() }.disabled(deliveries.directory == .loading)
            }
            if let status = InboxSendPresentation.text(for: deliveries.directory) {
                Text(status).foregroundStyle(Palette.textSecondary)
            } else if choices.isEmpty {
                Text(L10n.t(.inboxNoDeviceMatches))
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(choices) { candidate in
                            Button { target = candidate.id } label: {
                                HStack {
                                    Image(systemName: target == candidate.id ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(Palette.actionLabel)
                                    Text(InboxSendPresentation.name(of: candidate))
                                        .lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    Text(InboxSendPresentation.detail(for: candidate))
                                        .font(.caption).foregroundStyle(Palette.textSecondary)
                                }
                                .padding(8).contentShape(Rectangle())
                                .background(target == candidate.id ? Palette.actionSurface : Palette.cardBackground,
                                            in: RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                            .disabled(!candidate.isSendable || (!text.isEmpty && !candidate.canReceiveText))
                            .id(candidate.id)
                        }
                    }
                }
                .frame(height: min(144, CGFloat(choices.count) * 42))
                .onAppear { if let target { proxy.scrollTo(target, anchor: .center) } }
            }
            Divider()
            if quick && picked.isEmpty {
                TextField(L10n.t(.inboxQuickHint), text: $text, axis: .vertical)
                    .lineLimit(2...5).textFieldStyle(.roundedBorder)
                if !text.isEmpty, let selected, !selected.canReceiveText {
                    Text(InboxSendPresentation.text(for: InboxSendRefusal.textUnsupported)).foregroundStyle(Palette.textSecondary)
                }
            } else if source?.kind == .message {
                ScrollView { Text(text).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: 96)
            }
            if reselect {
                Text(L10n.t(.inboxUnsentFile)).font(.callout)
                if let source { Text(InboxTimelinePresentation.fileNames(of: source)).lineLimit(3) }
            } else if received != nil {
                Text(L10n.t(.inboxFileLocation)).font(.callout)
            }
            if !batch.isEmpty { PendingFileList(files: batch).frame(maxHeight: 112) }
            if quick || reselect {
                HStack {
                    Button(L10n.t(reselect ? .inboxLocateOriginal : .commonChooseFilesOrFolders)) {
                        if reselect { picked.clear() }
                        chooseFilesOrFolders(into: picked)
                    }
                    .disabled(!text.isEmpty)
                    if !picked.roots.isEmpty || picked.error != nil {
                        Button(L10n.t(.commonClear)) { picked.clear() }
                    }
                }
            }
            if let problem = failure ?? picked.error {
                InlineMessage(.failure, problem)
            } else if preparing {
                InlineMessage(.info, InboxSendPresentation.text(for: InboxSendRefusal.alreadySending))
            }
            HStack {
                Spacer()
                Button(L10n.t(.commonCancel)) { actions.panel = nil }.keyboardShortcut(.cancelAction)
                let caption = selected.map { L10n.t(.inboxSendTarget, [InboxSendPresentation.name(of: $0)]) }
                Button(caption ?? L10n.t(.commonSend)) { send() }
                    .buttonStyle(.referencePrimary).disabled(!eligible)
                    .accessibilityIdentifier("inbox-review-send")
            }
        }
        .onAppear {
            if let source {
                if source.kind == .message {
                    let body = source.direction == .received ? inbox.message(for: source) : inbox.sentMessage(for: source)
                    if let body { text = body.text } else { failure = L10n.t(.inboxPickAgain) }
                } else if source.direction == .received {
                    received = inbox.localFiles(source, index: nil, account: request.library.account)
                    if received == nil { failure = L10n.t(.inboxUnavailableFile) }
                }
            }
            if !batch.isEmpty { capture() }
            if deliveries.directory != .loading { refresh() }
        }
        .onChange(of: picked.revision) { _ in capture() }
    }

    private func capture() {
        failure = nil
        snapshot = nil
        guard !batch.isEmpty else { return }
        if reselect, let source, !InboxSelectionSnapshot.matches(source, files: batch) {
            failure = L10n.t(.inboxSourceMismatch)
            return
        }
        snapshot = InboxSelectionSnapshot(batch)
        if snapshot == nil { failure = L10n.t(.inboxPickAgain) }
    }

    private func refresh() {
        if let token = session.bearerToken { deliveries.refreshTargets(token: token) }
    }

    private func send() {
        guard eligible, let target = selected, actions.panel?.id == request.id,
              deliveries.library === request.library, deliveries.focusRevision == request.revision,
              inbox.activeAccountID == request.library.account, let token = session.bearerToken,
              case .allowed = AccountGate.from(session.state, bearer: token) else {
            failure = L10n.t(.inboxPickAgain)
            return
        }
        if let source {
            guard let live = inbox.conversations.first(where: { $0.id == source.peerDeviceID })?
                .entries.first(where: { $0.id == source.id }),
                  live.files == source.files, live.sentFiles == source.sentFiles else {
                failure = L10n.t(.inboxPickAgain)
                return
            }
            if received != nil, inbox.localFiles(live, index: nil, account: request.library.account)?.files != batch {
                failure = L10n.t(.inboxUnavailableFile)
                return
            }
        }
        guard batch.isEmpty || snapshot?.stillMatches(batch) == true else {
            failure = L10n.t(.inboxPickAgain)
            return
        }
        let outgoing = batch
        actions.panel = nil
        deliveries.selectTarget(target.id)
        guard deliveries.selectedTargetID == target.id else { return }
        if outgoing.isEmpty {
            deliveries.sendText(text, token: token)
        } else {
            deliveries.send(files: outgoing, sourceDraftId: nil, token: token) { [received] in
                withExtendedLifetime(received) {}
            }
        }
    }
}
