import RelayiumAppKit
import SwiftUI

/// The active conversation owns one drop target. Its header and both send
/// controls stay visible while only the history scrolls. The host keys this
/// page by account and peer so transient menus and confirmations never migrate.
struct DeviceConversationPage: View {
    let peerID: String
    let peerName: String
    private let focusRevision: Int
    let searchEntry: String?
    @ObservedObject var deliveries: InboxSendModel
    let onAccount: () -> Void
    let onBack: () -> Void
    @EnvironmentObject private var inbox: InboxController
    @EnvironmentObject private var session: AccountSession
    @ObservedObject private var composition: InboxConversationDraft
    @ObservedObject private var selection: SelectionStore
    @State private var resumeID: String?
    @State private var copiedEntryID: String?
    @State private var expandedEntries: Set<String> = []
    @State private var deletingEntry: InboxTimelineEntry?
    @State private var deletingConversation: Set<String>?
    @State private var isDropTargeted = false
    @State private var dropRefusal: String?
    @State private var stagedFor = StagedSelectionLifetime()
    @State private var departed = false

    init(peerID: String, peerName: String, searchEntry: String?,
         deliveries: InboxSendModel, onAccount: @escaping () -> Void, onBack: @escaping () -> Void) {
        self.peerID = peerID
        self.focusRevision = deliveries.focusRevision
        self.peerName = peerName
        self.searchEntry = searchEntry
        self.deliveries = deliveries
        self.onAccount = onAccount
        self.onBack = onBack
        let value = deliveries.composition(for: peerID)
        self.composition = value
        self.selection = value.selection
        _resumeID = State(initialValue: value.readingID)
    }

    private var draft: String { composition.message }
    private var isCurrent: Bool {
        !departed && deliveries.isCurrent(composition, for: peerID,
                                           account: inbox.activeAccountID, revision: focusRevision)
    }

    private var target: InboxSendCandidate? {
        guard isCurrent, let candidate = deliveries.selectedCandidate,
              candidate.id == peerID else { return nil }
        return candidate
    }

    private var conversation: InboxConversation? {
        inbox.conversations.first { $0.peerDeviceID == peerID }
    }

    var body: some View {
        VStack(spacing: 0) {
            headerSection
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: Metrics.inner) {
                        receiveSection
                            .background {
                                GeometryReader { geo in
                                    if geo.frame(in: .named("inbox-history")).minY >= 0 {
                                        Color.clear.preference(key: ReadingLine.self, value: "")
                                    }
                                }
                            }
                        activeSection
                        timelineSection
                        HelpCard(surface: .deviceInbox)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .coordinateSpace(name: "inbox-history")
                .onPreferenceChange(ReadingLine.self) { value in
                    if let value, isCurrent { composition.readingID = value.isEmpty ? nil : value }
                }
                .task(id: searchEntry) {
                    if let searchEntry { expandedEntries.insert(searchEntry) }
                    guard let id = searchEntry ?? resumeID else { return }
                    await Task.yield()
                    guard !Task.isCancelled, isCurrent else { return }
                    proxy.scrollTo(id, anchor: searchEntry == nil ? .top : .center)
                }
            }
            Divider()
            composeSection
                .padding(.horizontal, 14).padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.cardBackground)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .acceptsFileDrop(into: selection,
                         isBusy: { target == nil },
                         context: { FileDropContext(peerID) },
                         isTargeted: $isDropTargeted,
                         onRefusal: { dropRefusal = $0 })
        .overlay {
            if isDropTargeted && target != nil {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Palette.action.opacity(0.08))
                    .overlay(RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Palette.action, style: StrokeStyle(lineWidth: 2, dash: [7, 4])))
                    .padding(4).allowsHitTesting(false)
            }
        }
        .task {
            if deliveries.directory != .loaded && deliveries.directory != .loading {
                deliveries.refreshTargets(token: session.bearerToken ?? "")
            }
        }
        .onAppear { _ = stagedFor.serving(FileDropContext(peerID)); departed = false }
        .onDisappear {
            departed = true
            composition.flush()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            composition.flush()
        }
        .onChange(of: peerID) { device in
            guard stagedFor.serving(FileDropContext(device)) else { return }
            discardStagedDevice()
        }
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(peerName)
                        .font(.title3.weight(.semibold)).foregroundStyle(Palette.text)
                        .lineLimit(1).truncationMode(.middle).help(peerName)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("inbox-send-device-name")
                    if let target {
                        Text(InboxSendPresentation.detail(for: target))
                            .font(.caption).foregroundStyle(Palette.textSecondary)
                            .lineLimit(2)
                            .accessibilityIdentifier("inbox-send-device-detail")
                    }
                }
                Spacer(minLength: 0)
                Button { onBack() } label: {
                    Label(L10n.t(.sendBackToDevices), systemImage: "square.grid.2x2")
                }
                .buttonStyle(.referenceSecondary)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("inbox-send-back")
            }
            if let refusal = deliveries.refusal {
                InlineMessage(.failure, InboxSendPresentation.text(for: refusal))
                    .accessibilityIdentifier("inbox-send-refusal")
            }
            if inbox.conversationStoreIssue {
                InlineMessage(.failure, L10n.t(.inboxConversationStoreIssue))
                    .accessibilityIdentifier("inbox-conversation-store-issue")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Palette.cardBackground)
    }

    private var receiveSection: some View {
        VStack(alignment: .leading, spacing: Metrics.inner) {
            InboxCheckControl(inbox: inbox, showsStatus: true)
            if let progress = inbox.receiveProgress, progress.sourceDeviceID == peerID {
                InboxReceiveProgressView(progress: progress)
            }
            ForEach(inbox.interruptedDownloads, id: \.taskID) { item in
                if item.taskID != inbox.receiveProgress?.taskID && item.sourceDeviceID == peerID {
                    Text(L10n.t(.inboxDownloadInterrupted, [item.fileNames.joined(separator: " · ")]))
                        .font(.callout)
                        .textSelection(.enabled)
                }
            }
        }
    }

    private func timelineState(_ entry: InboxTimelineEntry) -> String? {
        if let activity = deliveries.activity(for: entry) {
            return InboxSendPresentation.status(for: activity)
        }
        return InboxTimelinePresentation.state(of: entry)
    }

    // MARK: - what is happening to this device right now

    /// The send aimed at THIS device, if there is one, and the control that
    /// stops it.
    ///
    /// Keyed on `peerID` rather than on the candidate, so a delivery to a device
    /// that has just stopped being sendable is still described and can still be
    /// stopped — losing the composer must not lose the running transfer with it.
    @ViewBuilder
    private var activeSection: some View {
        if let item = InboxSendActions.current(in: deliveries.items, for: peerID) {
            SectionCard(title: L10n.t(.sendActiveHeading),
                        titleIdentifier: "inbox-send-active",
                        footnote: L10n.t(.sendOutstandingExplain)) {
                if case let .uploading(sent, total) = item.activity {
                    ProgressView(value: Double(sent), total: Double(max(total, 1)))
                        .accessibilityLabel(L10n.t(.sendActiveHeading))
                        .accessibilityValue(
                            L10n.percent(done: sent, total: total) ?? L10n.t(.commonStarting))
                }
                Text(InboxSendPresentation.status(for: item.activity))
                    .font(.callout)
                    .foregroundStyle(Palette.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("inbox-delivery-status")
                PendingFileList(sessionFiles: item.files)
                // An action that did not do what it said. A cancel central
                // refused means the delivery is still live, and the one thing
                // this must not do is quietly stop describing it.
                if let error = deliveries.actionError, error.itemID == item.id {
                    InlineMessage(.failure, InboxSendPresentation.text(for: error))
                        .accessibilityIdentifier("inbox-delivery-error")
                }
                // **Prominent, and it is the one control on this page that is.**
                // A send that is preparing or uploading is the state a person
                // most urgently wants out of, and a Cancel drawn as one ordinary
                // button among four is a Cancel they hunt for while their files
                // are moving. Which action that IS — stop this device's attempt,
                // or ask central to drop the delivery — is
                // `InboxSendActions.cancel`, derived from what is actually
                // offered rather than decided again here.
                let cancel = InboxSendActions.cancel(for: item)
                if let cancel {
                    DeliveryActionButton(action: cancel, item: item,
                                         deliveries: deliveries, isProminent: true,
                                         onAccount: onAccount)
                }
                // Everything else this send may offer, at ordinary weight and
                // never a second copy of the cancel above.
                HStack {
                    ForEach(InboxSendActions.offered(for: item)
                        .filter { $0 != cancel }, id: \.self) { action in
                        DeliveryActionButton(action: action, item: item,
                                             deliveries: deliveries, onAccount: onAccount)
                    }
                }
            }
        }
    }


    @ViewBuilder
    private var composeSection: some View {
        if let target {
            VStack(alignment: .leading, spacing: 8) {
                filesSection
                Divider()
                messageSection(target)
                if composition.saveFailed {
                    InlineMessage(.warning, L10n.t(.inboxDraftSaveFailed))
                }
            }
        } else {
            SectionCard(title: L10n.t(.inboxComposeHeading),
                        titleIdentifier: "inbox-compose-group") {
                Text(L10n.t(.inboxComposeUnavailable))
                    .font(.callout).foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("inbox-compose-unavailable")
            }
        }
    }

    private var filesSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 10) {
                Button {
                    chooseFilesOrFolders(into: selection)
                } label: {
                    Label(L10n.t(.inboxPickFiles), systemImage: "doc.badge.plus")
                }
                .accessibilityIdentifier("inbox-send-choose-files")
                Button { chooseFolders(into: selection) } label: {
                    Label(L10n.t(.sendChooseFolders), systemImage: "folder.badge.plus")
                }
                .accessibilityIdentifier("inbox-send-choose-folder")
            }
            .buttonStyle(ConversationPickerStyle())
            if selection.isEmpty {
                Text(L10n.t(.dropSendHint))
                    .font(.caption).foregroundStyle(Palette.textTertiary)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("inbox-send-drop-hint")
            } else {
                PendingFileList(files: selection.files)
                    .frame(height: selection.fileCount == 1 ? 40 : 70)
            }
            if !selection.roots.isEmpty || composition.needsReselection {
                HStack(spacing: Metrics.tight) {
                    if let summary = selection.summary {
                        Text(summary).font(.caption).lineLimit(2).foregroundStyle(Palette.textSecondary)
                    }
                    Spacer(minLength: 0)
                    Button(L10n.t(.commonClear)) { selection.clear(); dropRefusal = nil }
                        .buttonStyle(.referenceSecondary)
                        .accessibilityIdentifier("inbox-send-clear")
                    Button(L10n.t(.inboxSendFilesNow)) { sendFiles() }
                        .buttonStyle(.referencePrimary)
                        .disabled(selection.files.isEmpty)
                        .accessibilityIdentifier("inbox-send-start")
                }
            }
            if composition.needsReselection {
                InlineMessage(.warning, L10n.t(.inboxDraftFilesUnavailable))
            }
            if let dropRefusal {
                InlineMessage(.failure, dropRefusal)
                    .accessibilityIdentifier("inbox-send-drop-error")
            }
            if let message = selection.error {
                InlineMessage(.failure, message)
                    .accessibilityIdentifier("inbox-send-selection-error")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(InboxSendPresentation.label(for: .files))
        .accessibilityIdentifier("inbox-send-files-group")
    }

    private func messageSection(_ target: InboxSendCandidate) -> some View {
        let draftSize = InboxTextDraft(draft)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 10) {
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $composition.message)
                        .font(.body).scrollContentBackground(.hidden)
                        .frame(height: 48).padding(6)
                        .disabled(!target.canReceiveText)
                        .accessibilityLabel(L10n.t(.sendMessageLabel))
                        .accessibilityIdentifier("inbox-send-composer")
                    if draft.isEmpty {
                        Text(L10n.t(.sendMessagePlaceholder))
                            .font(.body).foregroundStyle(.tertiary)
                            .padding(.leading, 6 + Metrics.textEditorInset).padding(.top, 6)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity)
                .background(Palette.field, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.hairline))
                Button(L10n.t(.sendMessageAction)) { sendMessage() }
                    .buttonStyle(.referencePrimary)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!draftSize.isSendable || !target.canReceiveText)
                    .accessibilityIdentifier("inbox-send-message")
            }
            if let refusal = InboxSendPresentation.textRefusal(for: target) {
                InlineMessage(.warning, refusal)
                    .accessibilityIdentifier("inbox-send-text-unsupported")
            } else if !draft.isEmpty {
                Text(InboxSendPresentation.size(of: draftSize))
                    .font(.caption).monospacedDigit()
                    .foregroundStyle(draftSize.isTooLong ? InlineMessage.Kind.failure.tint : Palette.textTertiary)
                    .accessibilityIdentifier("inbox-send-message-size")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(InboxSendPresentation.label(for: .message))
        .accessibilityIdentifier("inbox-send-message-group")
    }

    // MARK: - the history, both directions

    // A raw search ID on the container would also match scrollTo(entry.id)
    // and center the entire stack instead of the selected message.
    private struct TimelineIdentity: Hashable {
        let account: String?
        let focus: String?
    }

    /// One deterministic list, newest first, with direction written on every row.
    ///
    /// The order is the store's — an immutable local event time with the local id
    /// as tie-break — and this view does not re-sort it. That is what makes a
    /// status poll about an outgoing delivery unable to move a row somebody is
    /// reading.
    private var timelineSection: some View {
        SectionCard(title: L10n.t(.inboxTimelineHeading),
                    titleIdentifier: "inbox-timeline",
                    rows: true) {
            if let conversation, !conversation.entries.isEmpty {
                InboxTimelineList(entries: conversation.entries, focusID: searchEntry ?? resumeID) { entry in
                    VStack(spacing: 0) {
                        TimelineRow(entry: entry, peerName: peerName, liveState: timelineState(entry),
                                    inbox: inbox, copiedEntryID: $copiedEntryID,
                                    expandedEntries: $expandedEntries, deletingEntry: $deletingEntry)
                            .equatable()
                            .background {
                                GeometryReader { geo in
                                    let frame = geo.frame(in: .named("inbox-history"))
                                    if frame.minY <= 1 && frame.maxY > 1 {
                                        Color.clear.preference(key: ReadingLine.self, value: entry.id)
                                    }
                                }
                            }
                            .background(entry.id == searchEntry ? Color.accentColor.opacity(0.14) : Color.clear)
                    }
                }
                .id(TimelineIdentity(account: inbox.activeAccountID, focus: searchEntry))
            } else {
                CardBlockRow {
                    Text(L10n.t(.inboxTimelineEmpty))
                        .font(.callout)
                        .foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("inbox-timeline-empty")
                }
            }
        } accessory: {
            HStack(spacing: Metrics.tight) {
                if let conversation, conversation.hasReceivedFiles {
                    Button(L10n.t(.inboxRevealFolder)) { inbox.reveal(conversation) }
                        .buttonStyle(.referenceSecondary)
                        .accessibilityIdentifier("inbox-conversation-reveal")
                }
                if let conversation, !conversation.entries.isEmpty {
                    // Named for THIS MAC in the control itself, not only in the
                    // explanation behind it. The snapshot is taken here, at the
                    // moment the user asked — see `deletingConversation`.
                    Button(L10n.t(.inboxConversationDelete)) {
                        deletingConversation = conversation.entryIDs
                    }
                    .buttonStyle(.referenceSecondary)
                    .accessibilityIdentifier("inbox-conversation-delete")
                }
            }
        }
        .confirmationDialog(InboxTimelinePresentation.entryDeleteTitle(),
                            isPresented: Binding(get: { deletingEntry != nil },
                                                 set: { if !$0 { deletingEntry = nil } }),
                            presenting: deletingEntry) { entry in
            Button(L10n.t(.inboxDeleteConfirmAction), role: .destructive) {
                guard isCurrent else { return }
                inbox.deleteTimelineEntry(entry.id, peerDeviceID: peerID)
                // Re-publish the send model's cards against the new tombstone.
                // Its filter is not reactive to the controller, so without this
                // a deleted send's card would sit in the section above until the
                // next state change — and a stopped one has none coming. This
                // reads disk and touches no network: no cancel, no discard, no
                // staged byte, nothing central hears about.
                deliveries.refreshOutstanding()
                deletingEntry = nil
            }
            .accessibilityIdentifier("inbox-entry-delete-confirm")
            // **No second Stop button here, deliberately.** The control that
            // actually ends a transfer is `DeliveryActionButton`, which is the
            // only place in macOS that activates one — it decides which of the
            // two cancels applies, which needs a credential, and which has to
            // warn that the delivery may still arrive. A copy of it inside this
            // dialog would be that decision written twice, and the copy is the
            // one that would forget the warning. It is already on this page,
            // drawn as the prominent control of the section above, and the body
            // below points at it.
            Button(L10n.t(.commonCancel), role: .cancel) { deletingEntry = nil }
        } message: { entry in
            Text(InboxTimelinePresentation.entryDeleteBody(
                peerName: peerName, isRunning: runningItem(for: entry) != nil))
        }
        .confirmationDialog(InboxTimelinePresentation.conversationDeleteTitle(
                                count: deletingConversation?.count ?? 0),
                            isPresented: Binding(get: { deletingConversation != nil },
                                                 set: { if !$0 { deletingConversation = nil } }),
                            presenting: deletingConversation) { observed in
            Button(L10n.t(.inboxDeleteConfirmAction), role: .destructive) {
                // Exactly the ids that were on screen when the button was
                // pressed. A delivery committed since then was never observed,
                // gets no tombstone, and stays as a new unread row.
                guard isCurrent else { return }
                inbox.deleteConversation(peerDeviceID: peerID, observedEntryIDs: observed)
                deliveries.refreshOutstanding()
                deletingConversation = nil
            }
            .accessibilityIdentifier("inbox-conversation-delete-confirm")
            Button(L10n.t(.commonCancel), role: .cancel) { deletingConversation = nil }
        } message: { _ in
            Text(InboxTimelinePresentation.conversationDeleteBody(peerName: peerName))
        }
        .onAppear {
            if conversation?.entries.contains(where: \.isUnread) == true {
                inbox.markConversationRead(peerID)
            }
        }
    }

    /// The live delivery behind an outgoing row, if this session is running one.
    /// Used to tell the confirmation that deleting will not stop it, and to
    /// offer the control that would.
    private func runningItem(for entry: InboxTimelineEntry) -> InboxSendItem? {
        guard let jobID = entry.jobID else { return nil }
        return deliveries.items.first { $0.id == jobID }
    }

    // MARK: - actions

    /// The replacement device owns its own saved selection. Only transient
    /// drag feedback belongs to the view being reused.
    private func discardStagedDevice() {
        isDropTargeted = false
        dropRefusal = nil
    }

    /// The one place this page spends the bearer on a file send.
    private func sendFiles() {
        guard target != nil, let token = liveToken(), composition.validateFilesForSending() else { return }
        let revision = selection.revision
        deliveries.send(files: selection.files, sourceDraftId: nil, token: token) { [composition] in
            composition.committedFiles(revision: revision)
        }
    }

    private func sendMessage() {
        guard target?.canReceiveText == true, let token = liveToken() else { return }
        composition.flush()
        let edit = composition.edit
        deliveries.sendText(draft, token: token) { [composition] in
            composition.committedText(edit: edit)
        }
    }

    private func liveToken() -> String? {
        guard let token = session.bearerToken, !token.isEmpty,
              case .allowed = AccountGate.from(session.state, bearer: token) else {
            onAccount()
            return nil
        }
        return token
    }

}

private struct ReadingLine: PreferenceKey {
    static let defaultValue: String? = nil
    static func reduce(value: inout String?, nextValue: () -> String?) {
        if let next = nextValue() { value = next }
    }
}

private struct ConversationPickerStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(Palette.actionLabel)
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 46)
            .background(Palette.actionSurface, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Palette.action.opacity(0.22)))
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

private struct TimelineRow: View, Equatable {
    let entry: InboxTimelineEntry
    let peerName: String
    let liveState: String?
    let inbox: InboxController
    @Binding var copiedEntryID: String?
    @Binding var expandedEntries: Set<String>
    @Binding var deletingEntry: InboxTimelineEntry?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.entry == rhs.entry && lhs.peerName == rhs.peerName
            && lhs.liveState == rhs.liveState && lhs.inbox === rhs.inbox
    }

    var body: some View {
        let message = entry.kind == .message ? messageBody(entry) : nil
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                // **Direction as a sentence, with the symbol as decoration.**
                // Alignment and tint are how a chat app says this and neither
                // survives VoiceOver or a monochrome screen, so the words carry
                // it and the glyph is hidden.
                HStack(spacing: 4) {
                    Image(systemName: InboxTimelinePresentation.directionSymbol(of: entry))
                        .foregroundStyle(Palette.actionLabel)
                        .accessibilityHidden(true)
                    Text(InboxTimelinePresentation.direction(of: entry, peerName: peerName))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Palette.textSecondary)
                        .accessibilityIdentifier("inbox-entry-direction")
                }
                entryBody(entry, message: message)
                if let state = liveState {
                    HStack(spacing: 4) {
                        if let symbol = InboxTimelinePresentation.stateSymbol(of: entry) {
                            Image(systemName: symbol).accessibilityHidden(true)
                        }
                        Text(state)
                            .font(.subheadline)
                            .foregroundStyle(Palette.textSecondary)
                            .accessibilityIdentifier("inbox-entry-state")
                    }
                }
                Text(InboxTimelinePresentation.at(entry))
                    .font(.subheadline).foregroundStyle(Palette.textTertiary)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(InboxTimelinePresentation.accessibilityLabel(
                of: entry, peerName: peerName, liveState: liveState))
            Spacer()
            if let message {
                messageCopyButton(entry, message: message, identifier: "inbox-entry-copy-top")
            }
            // **A visible command, not only a context menu.** A right-click is
            // not discoverable and is not reachable from the keyboard; the
            // context menu below duplicates this one for the people who expect
            // it there.
            Menu {
                deleteButton(entry)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel(InboxTimelinePresentation.menuLabel(of: entry,
                                                                    peerName: peerName))
            .accessibilityIdentifier("inbox-entry-menu")
        }
        .padding(.vertical, Metrics.rowVertical)
        .padding(.horizontal, Metrics.rowHorizontal)
        .frame(maxWidth: .infinity, minHeight: Metrics.rowMinHeight, alignment: .leading)
        .background(entry.direction == .sent ? Palette.actionSurface : Palette.field,
                    in: RoundedRectangle(cornerRadius: 10))
        .padding(.leading, entry.direction == .sent ? 32 : 8)
        .padding(.trailing, entry.direction == .received ? 32 : 8)
        .padding(.vertical, 4)
        .contextMenu { deleteButton(entry) }
    }

    /// Never deletes on its own. It raises the confirmation, which is the one
    /// place any of this can actually happen.
    private func deleteButton(_ entry: InboxTimelineEntry) -> some View {
        Button(L10n.t(.inboxEntryDelete), role: .destructive) {
            deletingEntry = entry
        }
        .accessibilityIdentifier("inbox-entry-delete")
    }

    @ViewBuilder
    private func entryBody(_ entry: InboxTimelineEntry, message: InboxMessage?) -> some View {
        if let message {
            let preview = InboxMessagePresentation.collapsedPreview(message.text)
            let expanded = expandedEntries.contains(entry.id)
            if preview != nil && expanded {
                messageDisclosureButton(entry, expanded: true, placement: "top")
            }
            Text(expanded ? message.text : preview ?? message.text)
                .foregroundStyle(Palette.text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("inbox-entry-message-body")
            if preview != nil {
                HStack {
                    messageDisclosureButton(entry, expanded: expanded, placement: "bottom")
                    if expanded {
                        messageCopyButton(entry, message: message, identifier: "inbox-entry-copy")
                    }
                }
            }
        } else if entry.kind == .files {
            Text(InboxTimelinePresentation.fileNames(of: entry))
                .foregroundStyle(Palette.text)
                .textSelection(.enabled)
        } else if entry.direction == .sent {
            // A body this Mac no longer holds — the process died between the
            // durable plan and the body being written, and the staged copy went
            // with the plan. Said out loud rather than drawn as an empty row.
            InlineMessage(.warning, L10n.t(.inboxSentMessageMissing))
                .accessibilityIdentifier("inbox-sent-message-missing")
        } else {
            InlineMessage(.failure, L10n.t(.inboxConversationMessageMissing))
                .accessibilityIdentifier("inbox-conversation-message-missing")
        }
    }

    private func messageDisclosureButton(_ entry: InboxTimelineEntry, expanded: Bool,
                                         placement: String) -> some View {
        Button(L10n.t(expanded ? .inboxMessageCollapse : .inboxMessageExpand)) {
            if expanded {
                expandedEntries.remove(entry.id)
            } else {
                expandedEntries.insert(entry.id)
            }
        }
        .buttonStyle(.referenceSecondary)
        .accessibilityIdentifier("inbox-entry-text-disclosure-\(placement)")
    }

    private func messageCopyButton(_ entry: InboxTimelineEntry, message: InboxMessage,
                                   identifier: String) -> some View {
        Button(L10n.t(copiedEntryID == entry.id ? .commonCopied : .commonCopy)) {
            copyReceivedMessage(message.text)
            copiedEntryID = entry.id
        }
        .buttonStyle(.referenceSecondary)
        .accessibilityLabel(InboxMessagePresentation.copyActionLabel(
            copied: copiedEntryID == entry.id))
        .accessibilityIdentifier(identifier)
    }

    /// The protected body behind one row, read from the store its direction owns.
    /// The two namespaces are separate directories on purpose: task ids and job
    /// ids are minted by different systems and nothing makes them disjoint.
    private func messageBody(_ entry: InboxTimelineEntry) -> InboxMessage? {
        entry.direction == .received ? inbox.message(for: entry) : inbox.sentMessage(for: entry)
    }
}
