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
    let requestDeletion: (InboxConversation) -> Void
    let onAccount: () -> Void
    let onBack: () -> Void
    @EnvironmentObject private var inbox: InboxController
    @EnvironmentObject private var session: AccountSession
    @ObservedObject private var composition: InboxConversationDraft
    @ObservedObject private var selection: SelectionStore
    @State private var navigation = InboxTimelineNavigation()
    @EnvironmentObject private var library: InboxLibrary
    @EnvironmentObject private var actions: InboxActions
    @Environment(\.scenePhase) private var phase
    @State private var visibleIDs = Set<String>()
    @State private var unreadStart: String?
    @State private var showHelp = false
    @State private var showDate = false
    @State private var chosenDate = Date()
    @State private var resumeID: String?
    @State private var copiedEntryID: String?
    @State private var expandedEntries: Set<String> = []
    @State private var deletingEntry: InboxTimelineEntry?
    @StateObject private var batch = InboxBatchSelection()
    @State private var deleteSelection: InboxHistorySelection?
    @State private var batchFailure = false
    @State private var isDropTargeted = false
    @State private var dropRefusal: String?
    @State private var stagedFor = StagedSelectionLifetime()
    @State private var departed = false

    init(peerID: String, peerName: String, searchEntry: String?,
         deliveries: InboxSendModel, requestDeletion: @escaping (InboxConversation) -> Void,
         onAccount: @escaping () -> Void, onBack: @escaping () -> Void) {
        self.peerID = peerID
        self.focusRevision = deliveries.focusRevision
        self.peerName = peerName
        self.searchEntry = searchEntry
        self.deliveries = deliveries
        self.onAccount = onAccount
        self.onBack = onBack
        self.requestDeletion = requestDeletion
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
                .layoutPriority(1)
            Divider()
            if batch.active { batchActions }
            timelineSection
                .task(id: searchEntry) {
                    if let searchEntry { expandedEntries.insert(searchEntry) }
                }
            Divider()
            composeSection
                .padding(.horizontal, 14).padding(.vertical, 8)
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
        .onAppear {
            library.remind(peerID, false)
            unreadStart = conversation?.entries.last(where: \.isUnread)?.id
        }
        .onChange(of: conversation?.entries.first?.id) { _ in
            let entries = inbox.conversations.first { $0.id == peerID }?.entries
            if navigation.position == .latest, phase == .active {
                unreadStart = nil
            } else {
                unreadStart = entries?.last(where: \.isUnread)?.id
            }
        }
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

    @ViewBuilder private var batchActions: some View {
        if let conversation {
            let scope = InboxHistorySelection(conversation, selected: batch.ids)
            let rows = conversation.entries.reversed().filter { scope.ids.contains($0.id) }
            let starred = !rows.isEmpty && rows.allSatisfy { library.favorite($0) }
            HStack(spacing: 8) {
                Text(L10n.t(.inboxSelectedCount, [L10n.number(rows.count)])).monospacedDigit()
                    .help(L10n.t(.inboxSelectionOnlySaved))
                Spacer()
                Group {
                    Button(L10n.t(starred ? .inboxUnstar : .inboxStar)) {
                        guard isCurrent, library === deliveries.library else { return }
                        library.setFavorites(!starred, entries: rows)
                        batch.reset()
                    }
                    Button(L10n.t(.inboxForward)) {
                        if isCurrent { actions.present(.batch(rows, batch), using: deliveries) }
                    }
                    Button(L10n.t(.commonDelete), role: .destructive) { deleteSelection = scope }
                }.disabled(rows.isEmpty)
                Button(L10n.t(.commonCancel)) { batch.reset() }
            }
            .padding(8)
            .confirmationDialog(InboxTimelinePresentation.conversationDeleteTitle(count: deleteSelection?.ids.count ?? 0),
                isPresented: Binding(get: { deleteSelection != nil },
                                     set: { if !$0 { deleteSelection = nil } }), presenting: deleteSelection) { frozen in
                Button(L10n.t(.inboxDeleteConfirmAction), role: .destructive) {
                    guard isCurrent else { return }
                    if inbox.removeLocalHistory(frozen, library: library, deliveries: deliveries,
                                                revision: focusRevision) { batch.reset() }
                    else { batchFailure = true }
                }
                Button(L10n.t(.commonCancel), role: .cancel) {}
            } message: { _ in Text(L10n.t(.inboxCleanExplain)) }
            .alert(L10n.t(.inboxCleanFailed), isPresented: $batchFailure) { Button(L10n.t(.commonDone)) {} }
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
                if navigation.position != .latest, conversation?.entries.isEmpty == false {
                    let count = conversation?.unreadCount ?? 0
                    let label = navigation.position == .newActivity
                        ? L10n.t(.inboxTimelineNewer) + (count > 0 ? " (\(L10n.number(count)))" : "")
                        : L10n.t(.inboxTimelineLatest)
                    Button { navigation.jumpToLatest() } label: {
                        Label(label, systemImage: "arrow.down")
                    }
                    .buttonStyle(.referenceSecondary)
                    .fixedSize()
                    .accessibilityIdentifier("inbox-timeline-latest")
                }
                historyControls
                Button { onBack() } label: {
                    Label(L10n.t(.sendBackToDevices), systemImage: "square.grid.2x2")
                }
                .buttonStyle(.referenceSecondary)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("inbox-send-back")
            }
            InboxCheckControl(inbox: inbox, showsStatus: true)
            if let refusal = deliveries.refusal {
                InlineMessage(.failure, InboxSendPresentation.text(for: refusal))
                    .accessibilityIdentifier("inbox-send-refusal")
            }
            if inbox.conversationStoreIssue {
                InlineMessage(.failure, L10n.t(.inboxConversationStoreIssue))
                    .accessibilityIdentifier("inbox-conversation-store-issue")
            }
            if hasActivity {
                ViewThatFits(in: .vertical) {
                    transferDetails.fixedSize(horizontal: false, vertical: true)
                    ScrollView { transferDetails }
                }
                .frame(maxHeight: 96)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(Palette.cardBackground)
    }

    private var historyControls: some View {
        HStack(spacing: 6) {
            Button {
                actions.present(.browse(.search, peerID), using: deliveries)
            } label: { Label(L10n.t(.inboxFind), systemImage: "magnifyingglass") }
                .labelStyle(.iconOnly).help(L10n.t(.inboxFind))
                .keyboardShortcut("f", modifiers: .command)
                .accessibilityIdentifier("inbox-find")
            Button {
                actions.present(.browse(.files, peerID), using: deliveries)
            } label: { Label(L10n.t(.inboxFiles), systemImage: "doc.on.doc") }
                .labelStyle(.iconOnly).help(L10n.t(.inboxFiles))
                .accessibilityIdentifier("inbox-files")
            Menu {
                if conversation?.entries.isEmpty == false {
                    Button {
                        if isCurrent { batch.reset(enabled: !batch.active) }
                    } label: {
                        Label(L10n.t(batch.active ? .commonCancel : .inboxSelectItems), systemImage: "checklist")
                    }.accessibilityIdentifier("inbox-multiple")
                }
                if let conversation, conversation.hasReceivedFiles {
                    Button {
                        if isCurrent { actions.reveal(conversation, inbox: inbox, account: inbox.activeAccountID) }
                    } label: {
                        Label(L10n.t(.inboxRevealFolder), systemImage: "folder")
                    }
                    .accessibilityIdentifier("inbox-conversation-reveal")
                }
                if let first = conversation?.entries.last, let latest = conversation?.entries.first {
                    Text(L10n.t(.inboxHistoryRange, [L10n.number(conversation?.entries.count ?? 0),
                        L10n.date(first.at, dateStyle: .medium, timeStyle: .none)]))
                    Button(L10n.t(.inboxJumpDate)) {
                        chosenDate = latest.at
                        showDate = true
                    }
                    .accessibilityIdentifier("inbox-jump-date")
                    Button(L10n.t(.inboxFirstLocal)) {
                        if isCurrent { deliveries.focusPeer(peerID, entryID: first.id) }
                    }
                    .accessibilityIdentifier("inbox-first-local")
                }
                if let unread = conversation?.entries.last(where: \.isUnread) {
                    Button(L10n.t(.inboxFirstUnread)) {
                        if isCurrent { deliveries.focusPeer(peerID, entryID: unread.id) }
                    }
                }
                if target != nil {
                    Button(L10n.t(.inboxPaste)) {
                        if isCurrent, !editor.pasteAttachments(from: .general) {
                            dropRefusal = L10n.t(.inboxPasteFailed)
                        }
                    }
                }
                Button(L10n.t(.inboxNextHit)) { actions.next(1, inbox: inbox, deliveries: deliveries) }
                    .keyboardShortcut("g", modifiers: .command)
                Button(L10n.t(.inboxPreviousHit)) { actions.next(-1, inbox: inbox, deliveries: deliveries) }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                Button { actions.present(.storage, using: deliveries) } label: {
                    Label(L10n.t(.inboxStorageUsage), systemImage: "internaldrive")
                }
                Button { showHelp = true } label: {
                    Label(L10n.t(.helpHeading), systemImage: "questionmark.circle")
                }
                if let conversation, !conversation.entries.isEmpty {
                    Divider()
                    Button(L10n.t(.inboxConversationDelete), role: .destructive) {
                        if isCurrent { requestDeletion(conversation) }
                    }
                    .accessibilityIdentifier("inbox-conversation-delete")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help(L10n.t(.inboxTimelineHeading))
            .accessibilityLabel(L10n.t(.inboxTimelineHeading))
            .accessibilityIdentifier("inbox-timeline")
            .popover(isPresented: $showDate) {
                if let conversation, let earliest = conversation.entries.last, let newest = conversation.entries.first {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L10n.t(.inboxHistoryRange, [L10n.number(conversation.entries.count),
                            L10n.date(earliest.at, dateStyle: .medium, timeStyle: .none)])).font(.headline)
                        DatePicker(L10n.t(.inboxJumpDate), selection: $chosenDate, in: earliest.at...newest.at,
                                   displayedComponents: .date).datePickerStyle(.graphical).labelsHidden()
                        Text(L10n.t(.inboxJumpHint)).font(.caption).foregroundStyle(Palette.textSecondary)
                        Button(L10n.t(.inboxJumpDate)) {
                            showDate = false
                            if isCurrent, let entry = conversation.firstRecord(onOrAfter: chosenDate) {
                                deliveries.focusPeer(peerID, entryID: entry.id)
                            }
                        }.keyboardShortcut(.defaultAction)
                    }.padding()
                }
            }
            .popover(isPresented: $showHelp) {
                ScrollView { HelpCard(surface: .deviceInbox, initiallyExpanded: true).padding() }
                    .frame(width: 360, height: 360)
            }
        }
        .buttonStyle(.borderless)
    }

    private var hasActivity: Bool {
        inbox.receiveProgress?.sourceDeviceID == peerID
            || inbox.interruptedDownloads.contains { $0.sourceDeviceID == peerID }
            || InboxSendActions.current(in: deliveries.items, for: peerID) != nil
    }

    private var transferDetails: some View {
        VStack(alignment: .leading, spacing: Metrics.tight) {
            activeSection
            if let progress = inbox.receiveProgress, progress.sourceDeviceID == peerID {
                InboxReceiveProgressView(progress: progress, compact: true)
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
            let cancel = InboxSendActions.cancel(for: item)
            VStack(alignment: .leading, spacing: Metrics.tight) {
                HStack(spacing: Metrics.tight) {
                    VStack(alignment: .leading, spacing: Metrics.hairline) {
                        Text(L10n.t(.sendActiveHeading))
                            .font(.callout.weight(.semibold))
                            .accessibilityIdentifier("inbox-send-active")
                        Text(InboxSendPresentation.status(for: item.activity))
                            .font(.callout)
                            .foregroundStyle(Palette.text)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("inbox-delivery-status")
                    }
                    Spacer(minLength: 0)
                    // Keep Stop visible above the file list, even during a long transfer.
                    if let cancel {
                        DeliveryActionButton(action: cancel, item: item,
                                             deliveries: deliveries, isProminent: true,
                                             onAccount: onAccount)
                    }
                }
                if case let .uploading(sent, total) = item.activity {
                    ProgressView(value: Double(sent), total: Double(max(total, 1)))
                        .accessibilityLabel(L10n.t(.sendActiveHeading))
                        .accessibilityValue(
                            L10n.percent(done: sent, total: total) ?? L10n.t(.commonStarting))
                }
                // An action that did not do what it said. A cancel central
                // refused means the delivery is still live, and the one thing
                // this must not do is quietly stop describing it.
                if let error = deliveries.actionError, error.itemID == item.id {
                    InlineMessage(.failure, InboxSendPresentation.text(for: error))
                        .accessibilityIdentifier("inbox-delivery-error")
                }
                PendingFileList(sessionFiles: item.files)
                    .frame(maxHeight: item.fileCount == 1 ? 38 : 64)
                // Everything else this send may offer, at ordinary weight and
                // never a second copy of the cancel above.
                HStack {
                    ForEach(InboxSendActions.offered(for: item)
                        .filter { $0 != cancel }, id: \.self) { action in
                        DeliveryActionButton(action: action, item: item,
                                             deliveries: deliveries, onAccount: onAccount)
                    }
                }
                Text(L10n.t(.sendOutstandingExplain))
                    .font(.subheadline)
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .id(item.id)
        }
    }

    @ViewBuilder
    private var composeSection: some View {
        if let target {
            VStack(alignment: .leading, spacing: 5) {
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

    @ViewBuilder
    private var attachmentButtons: some View {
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

    private var filesSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { attachmentButtons }
                VStack(alignment: .leading, spacing: 4) { attachmentButtons }
            }
            .buttonStyle(ConversationPickerStyle())
            if selection.isEmpty {
                Text(L10n.t(.dropSendHint))
                    .font(.caption).foregroundStyle(Palette.textSecondary)
                    .lineLimit(2)
                    .accessibilityIdentifier("inbox-send-drop-hint")
            } else {
                PendingFileList(files: selection.files)
                    .frame(height: selection.fileCount == 1 ? 38 : 56)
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
                        .disabled(selection.files.isEmpty || composition.needsReselection)
                        .accessibilityIdentifier("inbox-send-start")
                }
            }
            if composition.needsReselection {
                InlineMessage(.warning, L10n.t(.inboxDraftFilesUnavailable))
                if !selection.isEmpty {
                    Button(L10n.t(.inboxKeepRemaining)) { composition.acceptRemainingFiles() }
                }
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

    private var editor: InboxPasteEditor {
        InboxPasteEditor(text: $composition.message, acceptsText: target?.canReceiveText == true,
                         attach: { urls, images in
            guard isCurrent, target != nil else { return }
            try composition.paste(files: urls, images: images)
            dropRefusal = nil
        }, refused: { dropRefusal = L10n.t(.inboxPasteFailed) })
    }

    private func messageSection(_ target: InboxSendCandidate) -> some View {
        let draftSize = InboxTextDraft(draft)
        let lines = draft.prefix(400).split(separator: "\n", omittingEmptySubsequences: false)
        let height = min(88, max(34, lines.reduce(0) { $0 + 18 * (1 + $1.count / 42) }))
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 10) {
                ZStack(alignment: .topLeading) {
                    editor
                        .frame(height: CGFloat(height)).padding(6)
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
                    .help(L10n.t(.sendMessageAction) + " (⌘↩)")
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
        let searchRevision: Int
    }

    private struct ReadWindow: Equatable {
        let ids: Set<String>
        let active: Bool
    }

    @State private var finishedHighlight: Int?

    private var timelineSection: some View {
        Group {
            if let conversation, !conversation.entries.isEmpty {
                InboxTimelineList(entries: conversation.entries, focusID: searchEntry ?? resumeID,
                                  navigation: $navigation,
                                  reading: { if isCurrent { composition.readingID = $0 } },
                                  visible: { if isCurrent && visibleIDs != $0 { visibleIDs = $0 } }) { entry, day in
                    VStack(spacing: 0) {
                        if day { TimelineSeparator(date: entry.at) }
                        if entry.id == unreadStart { TimelineSeparator(date: nil) }
                        HStack(spacing: 4) {
                            if batch.active {
                                Toggle(L10n.t(.inboxSelectItems), isOn: Binding(
                                    get: { batch.ids.contains(entry.id) },
                                    set: { if $0 { batch.ids.insert(entry.id) } else { batch.ids.remove(entry.id) } }))
                                    .labelsHidden().toggleStyle(.checkbox)
                                    .disabled(entry.direction == .sent && !entry.isSavedOnTarget)
                                    .accessibilityLabel(L10n.detail([L10n.t(.inboxSelectItems),
                                        L10n.date(entry.at, dateStyle: .short, timeStyle: .short)]))
                                    .accessibilityIdentifier("inbox-select." + entry.id)
                            }
                            TimelineRow(entry: entry, peerName: peerName, liveState: timelineState(entry),
                                    activity: deliveries.activity(for: entry),
                                    highlighted: entry.id == searchEntry && finishedHighlight != deliveries.searchRevision,
                                    matchedFile: entry.id == searchEntry ? deliveries.focusedFileIndex : nil,
                                    deliveries: deliveries, onAccount: onAccount,
                                    inbox: inbox, copiedEntryID: $copiedEntryID,
                                    expandedEntries: $expandedEntries, deletingEntry: $deletingEntry)
                                .equatable()
                                .disabled(batch.active)
                        }
                    }
                }
                .id(TimelineIdentity(account: inbox.activeAccountID, focus: searchEntry,
                                     searchRevision: deliveries.searchRevision))
                .task(id: searchEntry.flatMap { visibleIDs.contains($0) ? deliveries.searchRevision : nil }) {
                    // Count only time on screen. A repeated hit gets a fresh revision.
                    guard let searchEntry, visibleIDs.contains(searchEntry) else { return }
                    let revision = deliveries.searchRevision
                    do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
                    if isCurrent, revision == deliveries.searchRevision { finishedHighlight = revision }
                }
            } else {
                Text(L10n.t(.inboxTimelineEmpty))
                    .font(.callout)
                    .foregroundStyle(Palette.textSecondary)
                    .multilineTextAlignment(.center)
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("inbox-timeline-empty")
            }
        }
        .confirmationDialog(InboxTimelinePresentation.entryDeleteTitle(),
                            isPresented: Binding(get: { deletingEntry != nil },
                                                 set: { if !$0 { deletingEntry = nil } }),
                            presenting: deletingEntry) { entry in
            Button(L10n.t(.inboxDeleteConfirmAction), role: .destructive) {
                guard isCurrent else { return }
                inbox.deleteTimelineEntry(entry.id, peerDeviceID: peerID)
                if !(conversation?.entries.contains { $0.id == entry.id } ?? false) {
                    library.forget([entry.id])
                }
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
        .task(id: ReadWindow(ids: visibleIDs, active: phase == .active && actions.panel == nil &&
                             actions.previewURL == nil && deletingEntry == nil && !showHelp && !showDate)) {
            guard phase == .active, actions.panel == nil, actions.previewURL == nil,
                  deletingEntry == nil, !showHelp, !showDate, !visibleIDs.isEmpty,
                  conversation?.entries.contains(where: { $0.isUnread && visibleIDs.contains($0.id) }) == true else { return }
            let observed = visibleIDs
            do { try await Task.sleep(nanoseconds: 350_000_000) } catch { return }
            guard isCurrent, observed == visibleIDs, !Task.isCancelled else { return }
            inbox.markConversationRead(peerID, observedEntryIDs: observed)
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

private struct TimelineSeparator: View {
    let date: Date?
    private var title: String {
        guard let date else { return L10n.t(.inboxUnreadLine) }
        if Calendar.current.isDateInToday(date) { return L10n.t(.inboxToday) }
        if Calendar.current.isDateInYesterday(date) { return L10n.t(.inboxYesterday) }
        return L10n.date(date, dateStyle: .medium, timeStyle: .none)
    }
    var body: some View {
        HStack {
            Rectangle().frame(height: 1).opacity(0.2)
            Text(title).font(.caption.weight(.medium)).fixedSize()
            Rectangle().frame(height: 1).opacity(0.2)
        }
        .foregroundStyle(date == nil ? Palette.actionLabel : Palette.textSecondary)
        .padding(.horizontal, 18).padding(.vertical, 6)
    }
}

private struct TimelineRow: View, Equatable {
    let entry: InboxTimelineEntry
    let peerName: String
    let liveState: String?
    let activity: InboxSendActivity?
    @EnvironmentObject private var actions: InboxActions
    let highlighted: Bool
    let matchedFile: Int?
    @State private var showingBatch = false
    @EnvironmentObject private var library: InboxLibrary
    let deliveries: InboxSendModel
    let onAccount: () -> Void
    let inbox: InboxController
    @Binding var copiedEntryID: String?
    @Binding var expandedEntries: Set<String>
    @Binding var deletingEntry: InboxTimelineEntry?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.entry == rhs.entry && lhs.peerName == rhs.peerName
            && lhs.highlighted == rhs.highlighted && lhs.matchedFile == rhs.matchedFile
            && lhs.liveState == rhs.liveState && lhs.activity == rhs.activity && lhs.inbox === rhs.inbox
    }

    var body: some View {
        let message = entry.kind == .message ? messageBody(entry) : nil
        let sent = entry.direction == .sent
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: InboxTimelinePresentation.directionSymbol(of: entry))
                    .foregroundStyle(Palette.actionLabel)
                    .accessibilityHidden(true)
                Text(InboxTimelinePresentation.direction(of: entry, peerName: peerName))
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1).truncationMode(.middle)
                    .help(peerName)
                    .accessibilityIdentifier("inbox-entry-direction")
                Text(Calendar.current.isDateInToday(entry.at)
                    ? L10n.date(entry.at, dateStyle: .none, timeStyle: .short)
                    : InboxTimelinePresentation.at(entry))
                    .font(.subheadline)
                    .fixedSize()
                    .help(InboxTimelinePresentation.at(entry))
                if let message {
                    messageCopyButton(entry, message: message, identifier: "inbox-entry-copy-top")
                }
                if library.favorite(entry) {
                    Image(systemName: "star.fill").foregroundStyle(Palette.actionLabel)
                        .accessibilityLabel(L10n.t(.inboxSavedHere))
                }
                Menu {
                    InboxRowActions(entry: entry, message: message)
                    deleteButton(entry)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel(InboxTimelinePresentation.menuLabel(of: entry, peerName: peerName))
                .accessibilityIdentifier("inbox-entry-menu")
            }
            .foregroundStyle(Palette.textSecondary)
            entryBody(entry, message: message)
            if case let .uploading(sent, total) = activity, total > 0 {
                ProgressView(value: Double(max(0, min(sent, total))), total: Double(total))
                    .accessibilityLabel(L10n.t(.sendActiveHeading))
                    .accessibilityValue(L10n.percent(done: sent, total: total) ?? L10n.t(.commonStarting))
                    .accessibilityIdentifier("inbox-entry-progress")
            }
            if let state = liveState {
                HStack(spacing: 4) {
                    if let symbol = InboxTimelinePresentation.stateSymbol(of: entry) {
                        Image(systemName: symbol).accessibilityHidden(true)
                    }
                    if let job = entry.jobID, let item = deliveries.items.first(where: { $0.id == job }),
                       InboxSendActions.offered(for: item).contains(.retry) {
                        DeliveryActionButton(action: .retry, item: item, deliveries: deliveries, onAccount: onAccount)
                    }
                    Text(state)
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("inbox-entry-state")
                }
                .foregroundStyle(Palette.textSecondary)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(InboxTimelinePresentation.accessibilityLabel(
            of: entry, peerName: peerName, liveState: liveState))
        .padding(.vertical, Metrics.rowVertical)
        .padding(.horizontal, Metrics.rowHorizontal)
        .background(sent ? Palette.actionSurface : Palette.cardBackground,
                    in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            if highlighted {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Palette.action.opacity(0.12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.action, lineWidth: 2))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityAddTraits(highlighted ? .isSelected : [])
        .contextMenu {
            InboxRowActions(entry: entry, message: message)
            deleteButton(entry)
        }
        .frame(maxWidth: .infinity, alignment: sent ? .trailing : .leading)
        .padding(.leading, sent ? 44 : 14)
        .padding(.trailing, sent ? 14 : 44)
        .padding(.vertical, 5)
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
            Group {
                if let preview, !expanded {
                    Text(verbatim: preview)
                } else {
                    Text(InboxMessagePresentation.linkedText(message.text))
                }
            }
                .tint(Palette.actionLabel)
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
            HStack(alignment: .center, spacing: 6) {
                if entry.direction == .received {
                    InboxThumbnail(entry: entry, index: matchedFile ?? 0)
                } else {
                    Image(systemName: "doc.fill")
                        .foregroundStyle(Palette.actionLabel)
                        .accessibilityHidden(true)
                }
                attachmentNames
                if entry.direction == .received {
                    InboxFileDrag(entry: entry, index: nil, unavailable: $actions.unavailable)
                        .frame(width: 20, height: 22)
                }
                Text(L10n.bytes(entry.byteCount))
                    .font(.subheadline)
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize()
            }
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

    /// Keep the match visible in a tall batch. Every filename owns
    /// its own menu and index, independently of the batch controls.
    private var attachmentNames: some View {
        let names = entry.direction == .received ? entry.files.map(\.displayName) : entry.sentFiles.map(\.name)
        let pin = matchedFile.flatMap { names.indices.contains($0) ? $0 : nil }
        let shown = (pin.map { [$0] } ?? []) + names.indices.filter { $0 != pin }
        let expanded = showingBatch
        return VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(shown.prefix(expanded ? shown.count : 5)), id: \.self) { index in
                let marked = highlighted && index == pin
                Text(names[index])
                    .underline(marked)
                    .lineLimit(2).truncationMode(.middle)
                    .foregroundStyle(Palette.text)
                    .background(marked ? Palette.action.opacity(0.24) : Color.clear)
                    .help(names[index])
                    .contextMenu {
                        if entry.direction == .received {
                            Button(L10n.t(.inboxPreview)) {
                                actions.viewFile(entry, index: index, inbox: inbox, library: library, deliveries: deliveries)
                            }
                            Button(L10n.t(.inboxRevealFile)) {
                                guard library === deliveries.library,
                                      let file = inbox.localFiles(entry, index: index, account: library.account)
                                else { actions.unavailable = true; return }
                                Task { if !(await inbox.reveal(file)) { actions.unavailable = true } }
                            }
                        }
                        Button(L10n.t(.inboxCopyName)) { copyReceivedMessage(names[index]) }
                    }
            }
            if shown.count > 5 && !expanded {
                Button(L10n.t(.inboxShowAllFiles, [L10n.number(shown.count)])) {
                    showingBatch = true
                }.buttonStyle(.borderless)
            }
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
