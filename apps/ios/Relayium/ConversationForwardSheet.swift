import SwiftUI
import RelayiumAppKit

struct ConversationTransfer {
    enum Payload {
        case text(String)
        case attachments([SelectedFile], InboxComposerModel)
    }
    let entry: InboxTimelineEntry
    let destination: String
    let payload: Payload
}

struct ConversationForwardSheet: View {
    let entry: InboxTimelineEntry
    @ObservedObject var inbox: InboxController
    @ObservedObject var deliveries: InboxSendModel
    @ObservedObject var library: InboxLibrary
    let source: String?
    let send: (ConversationTransfer) -> Bool
    @StateObject private var originals = InboxComposerModel(enforcesReadyAccount: false)
    @State private var snapshot: InboxSelectionSnapshot?
    @State private var selected: InboxSendCandidate?
    @State private var choosing = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    private var options: [InboxSendCandidate] {
        deliveries.candidates.filter {
            $0.id != entry.peerDeviceID && $0.isSendable && (entry.kind == .files || $0.canReceiveText)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if entry.kind == .message {
                        Text(source ?? L10n.t(.inboxConversationMessageMissing)).lineLimit(6)
                    } else {
                        Text(InboxTimelinePresentation.fileNames(of: entry))
                        if entry.direction == .sent {
                            Button(L10n.t(.inboxLocateOriginal)) { choosing = true }
                            if !originals.files.isEmpty { PendingFileList(files: originals.files) }
                        }
                    }
                    if let error { InlineMessage(.warning, error) }
                }
                Section(L10n.t(.inboxChooseTarget)) {
                    if options.isEmpty { Text(L10n.t(.sendDeviceNoneHelp)) }
                    ForEach(options, id: \.id) { device in
                        Button { selected = device } label: {
                            HStack {
                                Text(InboxSendPresentation.name(of: device))
                                Spacer()
                                if selected == device {
                                    Image(systemName: "checkmark") // nonlocalized: SF Symbol name
                                }
                            }
                        }.accessibilityIdentifier("inbox-forward-target")
                    }
                }
                if let selected {
                    Button(L10n.t(.inboxSendTarget, [L10n.token(InboxSendPresentation.name(of: selected))])) {
                        submit(selected)
                    }
                    .disabled(!options.contains(selected) || deliveries.directory != .loaded ||
                              (entry.kind == .files && snapshot == nil))
                    .accessibilityIdentifier("inbox-forward-confirm")
                }
            }
            .navigationTitle(L10n.t(.inboxForward)).navigationBarTitleDisplayMode(.inline)
            .toolbar { Button(L10n.t(.commonCancel)) { dismiss() } }
            .onAppear {
                if entry.kind == .files, entry.direction == .received {
                    snapshot = received().flatMap(InboxSelectionSnapshot.init)
                    if snapshot == nil { error = L10n.t(.inboxUnavailableFile) }
                }
            }
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.item, .folder],
                          allowsMultipleSelection: true) { result in
                originals.chooseFiles(result)
                snapshot = nil
                guard InboxSelectionSnapshot.matches(entry, files: originals.files),
                      let value = InboxSelectionSnapshot(originals.files) else {
                    error = originals.selectionError ?? L10n.t(.inboxSourceMismatch)
                    return
                }
                error = nil
                snapshot = value
            }
        }
    }

    private func received() -> [SelectedFile]? {
        guard let root = inbox.folder.url,
              let live = inbox.receivedFileScope(peerDeviceID: entry.peerDeviceID, entryID: entry.id),
              live.accountID == library.account, live.entry.files == entry.files else { return nil }
        var result: [SelectedFile] = []
        for file in InboxReceivedFileAccess.files(of: live.entry, in: root) {
            guard let url = file.url, let relative = file.relativePath,
                  url.lastPathComponent == file.displayName,
                  url.path == root.resolvingSymlinksInPath().standardizedFileURL.appendingPathComponent(relative).path,
                  let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return nil }
            result.append(SelectedFile(url: url, relativePath: relative, byteCount: Int64(size)))
        }
        return result
    }

    private func submit(_ device: InboxSendCandidate) {
        guard library === deliveries.library, library.account == inbox.activeAccountID,
              deliveries.directory == .loaded, options.contains(device) else {
            error = L10n.t(.inboxPickAgain)
            return
        }
        let payload: ConversationTransfer.Payload
        if entry.kind == .message, let source {
            payload = .text(source)
        } else {
            let files = entry.direction == .received ? received() ?? [] : originals.files
            guard snapshot?.stillMatches(files) == true else {
                error = L10n.t(.inboxDraftFilesUnavailable)
                return
            }
            payload = .attachments(files, originals)
        }
        if send(ConversationTransfer(entry: entry, destination: device.id, payload: payload)) {
            dismiss()
        } else {
            error = deliveries.refusal.map { InboxSendPresentation.text(for: $0) } ?? L10n.t(.inboxPickAgain)
        }
    }
}

struct SharedDraftSection: View {
    @ObservedObject var inbox: InboxController
    @ObservedObject var deliveries: InboxSendModel
    @ObservedObject var shared: SendSelectionModel
    @State private var chosenDraft: SharedDraftSummary?

    var body: some View {
        let drafts = [shared.adoptedDraft].compactMap { $0 } + shared.sharedDrafts
        if !drafts.isEmpty, let account = inbox.activeAccountID {
            Section {
                ForEach(drafts) { draft in
                    VStack(alignment: .leading, spacing: Metrics.inner) {
                        PendingFileList(sessionFiles: draft.files)
                        Button(L10n.t(.inboxChooseTarget)) { chosenDraft = draft }
                            .disabled(shared.stagingDraftID != nil)
                            .accessibilityIdentifier("inbox-shared-draft")
                    }
                }
                if let refusal = deliveries.refusal {
                    InlineMessage(.warning, InboxSendPresentation.text(for: refusal))
                }
            }
            .id(account)
            .sheet(item: $chosenDraft) { draft in
                SharedDraftDeliverySheet(draft: draft, account: account, shared: shared,
                                         deliveries: deliveries, inbox: inbox)
            }
            .onChange(of: inbox.activeAccountID) { _ in chosenDraft = nil }
        }
    }
}

/// Confirmation is scoped to the account, draft and destination shown here.
/// Cancel and failed staging leave the shared originals available for retry.
private struct SharedDraftDeliverySheet: View {
    let draft: SharedDraftSummary
    let account: String
    @ObservedObject var shared: SendSelectionModel
    @ObservedObject var deliveries: InboxSendModel
    @ObservedObject var inbox: InboxController
    @EnvironmentObject private var session: AccountSession
    @Environment(\.dismiss) private var dismiss
    @State private var target: InboxSendCandidate?
    @State private var issue: String?

    private var options: [InboxSendCandidate] {
        deliveries.candidates
    }

    var body: some View {
        NavigationStack {
            Form {
                PendingFileList(sessionFiles: draft.files)
                Section(L10n.t(.inboxChooseTarget)) {
                    if options.isEmpty { Text(L10n.t(.sendDeviceNoneHelp)) }
                    ForEach(options, id: \.id) { device in
                        Button { target = device } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(InboxSendPresentation.name(of: device))
                                    Text(InboxSendPresentation.detail(for: device))
                                        .font(.footnote).foregroundStyle(Palette.supportingLabel)
                                }
                                Spacer()
                                if target == device {
                                    Image(systemName: "checkmark") // nonlocalized: SF Symbol name
                                }
                            }
                        }.disabled(!device.isSendable).accessibilityIdentifier("inbox-draft-recipient")
                    }
                }
                if let issue { InlineMessage(.warning, issue) }
                if let target {
                    Button(L10n.t(.inboxSendTarget, [L10n.token(InboxSendPresentation.name(of: target))])) {
                        confirm(target)
                    }
                    .disabled(!target.isSendable || !options.contains(target) || deliveries.directory != .loaded ||
                              shared.stagingDraftID != nil || inbox.activeAccountID != account)
                    .accessibilityIdentifier("inbox-draft-confirm")
                }
            }
            .navigationTitle(L10n.t(.tabDeviceInbox))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button(L10n.t(.commonCancel)) { dismiss() } }
            .onChange(of: inbox.activeAccountID) { if $0 != account { dismiss() } }
        }
    }

    private func confirm(_ recipient: InboxSendCandidate) {
        guard inbox.activeAccountID == account, let token = session.bearerToken, !token.isEmpty,
              deliveries.directory == .loaded, recipient.isSendable, options.contains(recipient),
              let files = shared.deviceFiles(for: draft, accountID: account) else {
            issue = L10n.t(.inboxUnavailableFile)
            return
        }
        deliveries.send(files: files, sourceDraftId: draft.id, token: token, forwardingTo: recipient.id)
        if let refusal = deliveries.refusal { issue = InboxSendPresentation.text(for: refusal) }
        else { dismiss() }
    }
}
