import SwiftUI
import RelayiumAppKit
import RelayiumKit

/// **One device's whole page: what it sent this device, what this device sent
/// it, the delivery in flight, and the composer for the next thing.**
///
/// It is the iOS counterpart of `DeviceConversationPage`, and the reasons it is
/// ONE page rather than two are that file's: a separate "send to this device"
/// screen and a separate history screen are two places for the question *which
/// device am I on* to be answered differently, and the second answer is the one
/// that sends something to the wrong machine.
///
/// ## What binds this page to exactly one device
///
/// `peerID`, which the list passes and which never changes while the page is up,
/// and `InboxSendModel.selectedCandidate`, which is the model's own answer to
/// which device may be SENT to. The composer renders only while those two agree
/// — `target` is nil the moment they do not — so the three ways a selection goes
/// stale (revoked, receiving switched off, removed from the account) each take
/// the composer away rather than leaving one pointed at a device that would
/// refuse it. A removed or legacy peer therefore reads perfectly and offers
/// nothing that cannot work.
///
/// The staged batch is aimed the same way: `InboxComposerModel.batch(for:)`
/// re-asks which device the files were chosen for at the moment Send is pressed,
/// so a page reused for another peer cannot seal them to it.
///
/// ## Deleting history is local, and says so
///
/// `deleteTimelineEntry` and `deleteConversation` write a tombstone and clear the
/// protected body and the staged copy behind it. Neither is a remote recall —
/// nothing is unsent, and a delivery in flight keeps running, keeps reporting and
/// keeps its staged bytes. `InboxTimelinePresentation.entryDeleteBody` says that
/// in the confirmation, and it says it differently when the row is a delivery
/// this session is still working.
struct DeviceConversationView: View {
    let peerID: String
    var searchEntry: String? = nil
    @ObservedObject var inbox: InboxController
    @ObservedObject var deliveries: InboxSendModel
    @ObservedObject var library: InboxLibrary
    let isVisible: Bool
    let onOpenAccount: () -> Void
    @Environment(\.horizontalSizeClass) private var width
    @State private var navigation = InboxTimelineNavigation()
    @State private var visibleIDs: Set<String> = []
    @State private var unreadLine: String?
    @State private var browser: InboxBrowseMode?
    @State private var forwarding: InboxTimelineEntry?
    @State private var pasteError = false
    @State private var pasting = false
    @State private var inspectingDelivery = false
    @State private var choosingRevision: Int?
    @State private var appeared = false
    @FocusState private var typing: Bool

    @EnvironmentObject private var session: AccountSession
    /// The staged batch and its security scope. App-scoped, not `@State`: a
    /// scope has to be released exactly once and an account leaving has to clear
    /// the batch with no page on screen. See `InboxComposerModel`.
    @EnvironmentObject private var composer: InboxComposerModel

    /// The text being written. `@State` deliberately, and it is the one thing on
    /// this page that is: it is the user's own draft for this sitting, it is
    /// never persisted, and it must not survive the page being left — a message
    /// half-written to one device reappearing on another's page is exactly the
    /// mis-aiming this file exists to prevent.
    @State private var draft = ""
    @State private var isChoosingFiles = false
    @State private var copiedEntryID: String?
    @State private var expandedEntries: Set<String> = []
    /// The one entry whose delete is waiting on a confirmation.
    ///
    /// Held as the ENTRY rather than a flag: the warning differs by row — a
    /// delivery still running gets a different sentence — and a dialog raised
    /// for the wrong one would be a destructive confirmation about something
    /// else.
    @State private var deletingEntry: InboxTimelineEntry?
    /// The ids that were on screen when Delete conversation was pressed.
    ///
    /// A SNAPSHOT, not a live read. A delivery committed between the button and
    /// the confirmation was never observed by the user, gets no tombstone, and
    /// stays as a new unread row rather than being erased by a decision taken
    /// before it existed.
    @State private var deletingConversation: Set<String>?
    /// A21: Open / Share / Save to Files for what this device RECEIVED here.
    ///
    /// Page-scoped and holding no file of its own: each action re-locates the
    /// files inside the receive folder the Device Inbox controller resolved,
    /// and re-checks the account and the row when that lookup lands — see
    /// `InboxReceivedFileAccessModel`. It never reads the bearer.
    @StateObject private var receivedFiles = InboxReceivedFileAccessModel()
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(spacing: 0) {
            if width == .regular {
                Text(peerName).font(.headline).lineLimit(1).padding(.vertical, 8)
                    .frame(maxWidth: .infinity).background(.bar)
                Divider()
            }
            headerSection
            activeSection
            timelineSection
            Divider()
            composeSection.padding(.horizontal, 12).padding(.vertical, 6)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .toolbar { conversationTools }
        .sheet(isPresented: Binding(get: { browser != nil }, set: { if !$0 { browser = nil } })) {
            if let browser {
                ConversationBrowser(mode: browser, peerID: browser == .favorites ? nil : peerID,
                                    library: library, inbox: inbox, deliveries: deliveries)
            }
        }
        .sheet(item: $forwarding) { entry in
            ConversationForwardSheet(entry: entry, inbox: inbox, deliveries: deliveries,
                                     library: library, source: messageBody(entry)?.text, send: forward)
        }
        .fileImporter(isPresented: $isChoosingFiles, allowedContentTypes: [.item, .folder],
                      allowsMultipleSelection: true) { result in
            guard current, choosingRevision == deliveries.focusRevision, composer.peerID == peerID else { return }
            composer.chooseFiles(result)
        }
        .task(id: deliveries.searchRevision) {
            if let searchEntry { expandedEntries.insert(searchEntry) }
        }
        .task(id: readWindow) { await recordExposure(readWindow) }
        .navigationTitle(width == .regular ? L10n.t(.inboxTitle) : peerName)
        .navigationBarTitleDisplayMode(.inline)
        // Aim the composer at THIS device, discarding anything staged for
        // another. Idempotent for the same peer, so a redraw keeps the batch.
        .onAppear {
            appeared = true
            composer.stage(for: peerID)
            unreadLine = firstUnread
        }
        .onDisappear { appeared = false }
        .onChange(of: firstUnread) { first in
            if unreadLine == nil || unreadLine.map({ conversation?.entryIDs.contains($0) != true }) == true {
                unreadLine = first
            }
        }
        // Read on arrival: the page can be opened from a conversation whose
        // device the directory has not been asked about yet, and the composer
        // renders from `selectedCandidate` rather than from the conversation.
        .task { deliveries.refreshTargets(token: session.bearerToken ?? "") }
        // A message whose staging failed after `sendText` accepted it comes back
        // to this field rather than vanishing — the field was cleared on
        // acceptance. Two triggers, the rule `NearbyLinkWorkspaceView` follows:
        // the hand-back itself, and the field becoming free again, because the
        // model refuses to overwrite text the user has started typing.
        .task(id: deliveries.returnedMessageToken) { restoreReturnedMessage() }
        .task(id: draftIsBlank) { if draftIsBlank { restoreReturnedMessage() } }
        // A21: what each received row can still hand over, re-checked when the
        // rows or the account change and whenever the app comes back — the
        // Files app may have deleted or moved something in between.
        .task(id: receivedRowsKey) { refreshReceivedFiles() }
        // A notification rather than the scene phase: the phase has ONE
        // app-scoped reader by rule (`IOSSurfaceGuardTests`), and this only
        // re-reads the disk — it drives no lifecycle.
        .onReceive(NotificationCenter.default.publisher(
            for: UIApplication.willEnterForegroundNotification)) { _ in
            refreshReceivedFiles()
        }
        // A presented Open / Share / Save to Files is withdrawn the moment its
        // account or its row stops being current.
        .onChange(of: inbox.activeAccountID) { account in
            expandedEntries.removeAll()
            receivedFiles.invalidate(scope: receivedScope, accountID: account)
        }
        .onChange(of: inbox.conversations) { _ in
            receivedFiles.invalidate(scope: receivedScope, accountID: inbox.activeAccountID)
        }
        .onChange(of: inbox.deletedTimelineIDs) { _ in
            receivedFiles.invalidate(scope: receivedScope, accountID: inbox.activeAccountID)
            if current { library.forget(inbox.deletedTimelineIDs) }
        }
    }

    // MARK: - received files (A21)

    /// The live answer to "is this row still this account's received files?",
    /// read from the controller at the moment it is asked.
    private var current: Bool {
        appeared && library === deliveries.library && library.account != nil &&
            library.account == inbox.activeAccountID && deliveries.focusedPeerID == peerID
    }

    private var firstUnread: String? { conversation?.entries.last(where: \.isUnread)?.id }

    private struct ReadWindow: Equatable {
        let ids: Set<String>
        let revision: Int
    }

    private var readWindow: ReadWindow {
        let reading = current && isVisible && browser == nil && forwarding == nil
            && !isChoosingFiles && deletingEntry == nil && deletingConversation == nil
            && receivedFiles.request == nil && !inspectingDelivery
        return ReadWindow(ids: reading ? visibleIDs : [], revision: deliveries.searchRevision)
    }

    @MainActor
    private func recordExposure(_ window: ReadWindow) async {
        guard !window.ids.isEmpty else { return }
        do { try await Task.sleep(nanoseconds: 350_000_000) } catch { return }
        guard !Task.isCancelled, readWindow == window else { return }
        inbox.markConversationRead(peerID, observedEntryIDs: window.ids)
        library.remind(peerID, false)
    }

    @ToolbarContentBuilder
    private var conversationTools: some ToolbarContent {
        ToolbarItemGroup(placement: .navigationBarTrailing) {
            Button { typing = false; browser = .search } label: {
                Label(L10n.t(.inboxFind), systemImage: "magnifyingglass") // nonlocalized: SF Symbol name
            }.accessibilityIdentifier("inbox-find")
            Menu {
                Button { browser = .files } label: {
                    Label(L10n.t(.inboxFiles), systemImage: "folder") // nonlocalized: SF Symbol name
                }.accessibilityIdentifier("inbox-files")
                Button { browser = .favorites } label: {
                    Label(L10n.t(.inboxFavorites), systemImage: "star") // nonlocalized: SF Symbol name
                }.accessibilityIdentifier("inbox-stars")
                if let firstUnread {
                    Button(L10n.t(.inboxFirstUnread)) { deliveries.focusPeer(peerID, entryID: firstUnread) }
                        .accessibilityIdentifier("inbox-first-unread")
                }
                Button(L10n.t(.inboxTimelineLatest)) { navigation.jumpToLatest() }
                Button(L10n.t(library.pinned(peerID) ? .inboxUnpin : .inboxPin)) {
                    if current { library.togglePin(peerID) }
                }
                if let conversation, !conversation.entries.isEmpty {
                    Button(L10n.t(.inboxIOSConversationDelete), role: .destructive) {
                        deletingConversation = conversation.entryIDs
                    }.accessibilityIdentifier("inbox-conversation-delete")
                }
            } label: {
                Label(L10n.t(.inboxEntryMenu), systemImage: "ellipsis.circle") // nonlocalized: SF Symbol name
            }.accessibilityIdentifier("inbox-tools")
        }
    }

    private var receivedScope: @MainActor (String) -> InboxReceivedFileScope? {
        let inbox = self.inbox
        let peerID = self.peerID
        return { entryID in inbox.receivedFileScope(peerDeviceID: peerID, entryID: entryID) }
    }

    /// Which received rows are on this page, and for which account.
    private var receivedRowsKey: [String] {
        let rows = conversation?.entries
            .filter { visibleIDs.contains($0.id) && $0.direction == .received && $0.kind == .files }
            .map(\.id) ?? []
        return [inbox.activeAccountID ?? ""] + rows
    }

    private func refreshReceivedFiles() {
        receivedFiles.refresh(entryIDs: Array(receivedRowsKey.dropFirst()),
                              receiveFolder: inbox.folder.url, scope: receivedScope)
    }

    private func beginReceived(_ action: InboxReceivedFileAction, _ entry: InboxTimelineEntry) {
        receivedFiles.begin(action, entryID: entry.id, receiveFolder: inbox.folder.url,
                            scope: receivedScope)
    }

    /// The Files app route to the receive folder, spelled the one way every
    /// other iOS sentence spells it.
    private var receiveFolderRoute: String { IOSInboxCopy.receiveFolderRoute() }

    /// The three hand-offs, and the honest state when there is nothing to hand.
    ///
    /// A row whose files have all gone says so and offers nothing: a button that
    /// opens an empty preview is the "saved" claim outliving the file. A row
    /// with some gone says that, and the actions use the rest. A delivery that
    /// arrived inside a folder says what Share and Save to Files hand over.
    @ViewBuilder
    private func receivedFileActions(_ entry: InboxTimelineEntry) -> some View {
        let known = receivedFiles.files[entry.id]
        let available = known?.filter { $0.url != nil }.count
        if let known, available == 0 {
            let refused = known.contains { $0.availability == .refused }
            InlineMessage(.warning, refused
                          ? L10n.t(.inboxReceivedUnavailable, [receiveFolderRoute])
                          : L10n.t(.inboxReceivedAllMissing))
                .accessibilityIdentifier("inbox-received-missing")
        } else {
            if let known, let available, available < known.count {
                InlineMessage(.info, L10n.t(.inboxReceivedSomeMissing))
                    .accessibilityIdentifier("inbox-received-some-missing")
            }
            if known?.contains(where: { $0.relativePath?.contains("/") == true }) == true {
                Text(L10n.t(.inboxReceivedFolderNote, [receiveFolderRoute]))
                    .font(.footnote)
                    .foregroundStyle(Palette.supportingLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let image = known?.first(where: { $0.url != nil && InboxFileKind.image.matches($0.displayName) }),
               let url = image.url {
                Button { beginReceived(.open, entry) } label: {
                    ConversationThumbnail(url: url, name: image.displayName)
                }.accessibilityIdentifier("inbox-thumbnail")
            } else if known == nil, entry.files.contains(where: { InboxFileKind.image.matches($0.displayName) }) {
                // The first measurement must include the image, even before
                // the receive-folder check finishes on the background queue.
                ProgressView().frame(height: ConversationThumbnail.height)
            }
            receivedActionButtons(entry)
                // The iPad popover's anchor, and the presenter that withdraws a
                // sheet whose account or row has gone. Handed this row's request
                // only.
                .background(ReceivedFileSheetAnchor(
                    request: receivedFiles.request?.entryID == entry.id
                        ? receivedFiles.request : nil,
                    onFinish: { receivedFiles.finish($0) }))
            if receivedFiles.unavailableEntryID == entry.id {
                InlineMessage(.warning, L10n.t(.inboxReceivedUnavailable, [receiveFolderRoute]))
                    .accessibilityIdentifier("inbox-received-unavailable")
            }
        }
    }

    /// Side by side, and stacked once the reader's text size would break the
    /// words mid-label — the rule the pairing link's Copy/Share follows.
    @ViewBuilder
    private func receivedActionButtons(_ entry: InboxTimelineEntry) -> some View {
        let names = InboxTimelinePresentation.fileNames(of: entry)
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Metrics.tight))
            : AnyLayout(HStackLayout(spacing: Metrics.tight))
        layout {
            Group {
                Button { beginReceived(.open, entry) } label: {
                    Label(L10n.t(.inboxReceivedOpen), systemImage: "eye") // nonlocalized: SF Symbol name
                }
                .accessibilityLabel(L10n.t(.inboxReceivedOpenLabel, [L10n.token(names)]))
                .accessibilityIdentifier("inbox-received-open")
                Button { beginReceived(.share, entry) } label: {
                    Label(L10n.t(.inboxReceivedShare), systemImage: "square.and.arrow.up") // nonlocalized: SF Symbol name
                }
                .accessibilityLabel(L10n.t(.inboxReceivedShareLabel, [L10n.token(names)]))
                .accessibilityIdentifier("inbox-received-share")
                Button { beginReceived(.export, entry) } label: {
                    Label(L10n.t(.inboxReceivedSave), systemImage: "folder") // nonlocalized: SF Symbol name
                }
                .accessibilityLabel(L10n.t(.inboxReceivedSaveLabel, [L10n.token(names)]))
                .accessibilityIdentifier("inbox-received-save")
            }
            .borderedAction()
            .labelStyle(.iconOnly)
        }
    }

    private var draftIsBlank: Bool {
        draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Put a returned message back, for THIS device only. The model answers nil
    /// for another device's words or a field that is not empty, and keeps them.
    private func restoreReturnedMessage() {
        if let text = deliveries.takeReturnedMessage(for: peerID, composerText: draft) {
            draft = text
        }
    }

    /// The device this page may send to, or nil.
    ///
    /// Both halves are required. `selectedCandidate` is the model's own
    /// sendability answer, re-derived on every read; the `peerID` comparison is
    /// what stops a focus change that has already landed from rendering a
    /// composer for the previous device during the frame before this page goes
    /// away.
    private var target: InboxSendCandidate? {
        guard let candidate = deliveries.selectedCandidate,
              candidate.id == peerID else { return nil }
        return candidate
    }

    private var conversation: InboxConversation? {
        inbox.conversations.first { $0.peerDeviceID == peerID }
    }

    /// What to call this device, resolved the same way the list resolved it.
    ///
    /// The conversation's name wins where there is one, because that is what the
    /// row the user tapped said; a device with no history falls back to the
    /// directory. A peer with neither is a page reached for an id nothing knows
    /// any more — it still renders, with the id's own conversation name rules
    /// applied to an empty name, rather than a blank title.
    private var peerName: String {
        if let conversation {
            return InboxTimelinePresentation.conversationName(
                conversation,
                resolvedName: inbox.displayName(for: conversation),
                isRemoved: inbox.isRemoved(peerID))
        }
        if let candidate = deliveries.candidates.first(where: { $0.id == peerID }) {
            return InboxSendPresentation.name(of: candidate)
        }
        return L10n.t(.inboxConversationRemoved)
    }

    // MARK: - header

    /// Keep failures visible while the timeline scrolls.
    private var headerSection: some View {
        VStack(spacing: 4) {
            if pasteError {
                Button { pasteError = false } label: {
                    InlineMessage(.warning, L10n.t(.inboxPasteFailed))
                }
            }
            if let refusal = deliveries.refusal {
                InlineMessage(.warning, InboxSendPresentation.text(for: refusal))
                    .accessibilityIdentifier("inbox-send-refusal")
            }
            if let error = composer.selectionError {
                InlineMessage(.warning, error)
                    .accessibilityIdentifier("inbox-compose-selection-error")
            }
            if inbox.conversationStoreIssue {
                InlineMessage(.warning, L10n.t(.inboxConversationStoreIssue))
            }
        }
    }

    // MARK: - the delivery in flight

    /// Keyed on `peerID` rather than on the candidate, so a delivery to a device
    /// that has just stopped being sendable is still described and can still be
    /// stopped. Losing the composer must not lose the running transfer with it.
    @ViewBuilder
    private var activeSection: some View {
        if let item = InboxSendActions.current(in: deliveries.items, for: peerID) {
            if !inspectingDelivery {
                if let error = deliveries.actionError, error.itemID == item.id {
                    InlineMessage(.warning, InboxSendPresentation.text(for: error))
                        .accessibilityIdentifier("inbox-delivery-error")
                }
                if InboxSendActions.offered(for: item).contains(.retry) || deliveries.actionError?.itemID == item.id {
                    DeliveryActions(item: item, deliveries: deliveries, onOpenAccount: onOpenAccount)
                }
            }
            DisclosureGroup(isExpanded: $inspectingDelivery) {
                ScrollView {
                    VStack(alignment: .leading) {
                        PendingFileList(sessionFiles: item.files)
                        // An action that did not do what it said. A cancel central
                        // refused means the delivery is still live, and the one thing
                        // this must not do is quietly stop describing it.
                        if let error = deliveries.actionError, error.itemID == item.id {
                            InlineMessage(.warning, InboxSendPresentation.text(for: error))
                                .accessibilityIdentifier("inbox-delivery-error")
                        }
                        Text(L10n.t(.sendOutstandingExplain))
                            .font(.footnote)
                            .foregroundStyle(Palette.supportingLabel)
                            .fixedSize(horizontal: false, vertical: true)
                        // Which actions exist, and which of them is the cancel, are
                        // `InboxSendActions`' answers — the same ones the delivery list
                        // renders. `DeliveryActions` is shared with it so a send has one
                        // set of controls wherever it is drawn.
                        DeliveryActions(item: item, deliveries: deliveries,
                                        onOpenAccount: onOpenAccount)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 150)
            } label: {
                if case let .uploading(sent, total) = item.activity {
                    ProgressView(value: Double(sent), total: Double(max(total, 1)))
                        .accessibilityLabel(L10n.t(.sendActiveHeading))
                        .accessibilityValue(
                            L10n.percent(done: sent, total: total) ?? L10n.t(.commonStarting))
                }
                // The sentence beside the bar, always — a bar that reaches the
                // end is the exact place a person concludes their file landed,
                // and what has actually happened is that ciphertext went up.
                Text(InboxSendPresentation.status(for: item.activity))
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("inbox-delivery-status")
            }.padding(.horizontal, 12).padding(.vertical, 4)
        }
    }

    // MARK: - composing

    /// Keep attachments separate from the text draft. File-only peers show the reason below the controls.
    @ViewBuilder
    private var composeSection: some View {
        if let target {
            VStack(alignment: .leading, spacing: 6) {
                if !composer.files.isEmpty {
                    HStack {
                        ScrollView {
                            PendingFileList(files: composer.files)
                        }.frame(maxHeight: 78)
                        Button(L10n.t(.commonClear)) { composer.clearFiles() }
                            .accessibilityIdentifier("inbox-clear-files")
                        Button(L10n.t(.commonSend), action: sendFiles)
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("inbox-send-files")
                    }
                }
                if target.canReceiveText {
                    messageControls(target)
                } else {
                    fileControls
                    if let refusal = InboxSendPresentation.textRefusal(for: target) {
                        Text(refusal).font(.footnote).foregroundStyle(Palette.supportingLabel)
                            .accessibilityIdentifier("inbox-message-refusal")
                    }
                }
            }
        } else {
            Text(L10n.t(.inboxComposeUnavailable)).font(.footnote)
                .foregroundStyle(Palette.supportingLabel).accessibilityIdentifier("inbox-compose-unavailable")
        }
    }

    private func messageControls(_ target: InboxSendCandidate) -> some View {
        let draftSize = InboxTextDraft(draft)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                if composer.files.isEmpty { fileControls }
                TextField(L10n.t(.sendMessagePlaceholder), text: $draft, axis: .vertical)
                    .textFieldStyle(.roundedBorder).lineLimit(1...4).focused($typing)
                    .accessibilityLabel(L10n.t(.sendMessageLabel))
                    .accessibilityIdentifier("inbox-message-field")
                Button(action: sendMessage) {
                    Label(L10n.t(.sendMessageAction), systemImage: "arrow.up.circle.fill") // nonlocalized: SF Symbol name
                        .font(.title).labelStyle(.iconOnly).frame(width: 44, height: 44)
                }
                .disabled(!draftSize.isSendable || draftIsBlank)
                .accessibilityIdentifier("inbox-send-message")
            }
            if !draftIsBlank {
                ViewThatFits(in: .horizontal) {
                    HStack { sizeAndLimit(draftSize) }
                    VStack(alignment: .leading) { sizeAndLimit(draftSize) }
                }.font(.caption).monospacedDigit()
            }
        }
    }

    @ViewBuilder
    private func sizeAndLimit(_ draftSize: InboxTextDraft) -> some View {
        Text(InboxSendPresentation.size(of: draftSize))
            .accessibilityIdentifier("inbox-message-size")
        Text(InboxSendPresentation.limit(of: draftSize))
            .foregroundStyle(draftSize.isTooLong ? Palette.warningLabel : Palette.supportingLabel)
            .accessibilityIdentifier(draftSize.isTooLong ? "inbox-message-over-limit" : "inbox-message-remaining")
    }

    private var fileControls: some View {
        HStack(spacing: 0) {
            Button {
                choosingRevision = deliveries.focusRevision
                isChoosingFiles = true
            } label: {
                Label(L10n.t(.commonChooseFilesOrFolders), systemImage: "paperclip") // nonlocalized: SF Symbol name
                    .labelStyle(.iconOnly).frame(width: 44, height: 44)
            }.accessibilityIdentifier("inbox-choose-files")
            if pasting {
                ProgressView().frame(width: 44, height: 44)
            } else {
                PasteButton(supportedContentTypes: [.fileURL, .image, .data], payloadAction: paste)
                    .labelStyle(.iconOnly).accessibilityLabel(L10n.t(.inboxPaste))
                    .accessibilityIdentifier("inbox-paste")
            }
        }.disabled(pasting || !composer.files.isEmpty)
    }

    private func paste(_ providers: [NSItemProvider]) {
        guard current, !pasting, composer.files.isEmpty, !providers.isEmpty else { return }
        let revision = deliveries.focusRevision
        let selection = composer.selectionRevision
        pasting = true
        pasteError = false
        Task { @MainActor in
            defer { pasting = false }
            let batch = try? await ConversationPaste(providers)
            guard current, deliveries.focusRevision == revision, composer.peerID == peerID,
                  composer.selectionRevision == selection, target != nil else { return }
            guard let batch else { pasteError = true; return }
            composer.chooseFiles(.success(batch.urls), retaining: batch)
        }
    }

    private struct TimelineIdentity: Hashable {
        let revision: Int
        let entry: String?
    }

    private var timelineSection: some View {
        ZStack(alignment: .bottomTrailing) {
            if let conversation, !conversation.entries.isEmpty {
                InboxTimelineList(entries: conversation.entries, focusID: searchEntry,
                                  navigation: $navigation, visible: { ids in
                    if visibleIDs != ids { visibleIDs = ids }
                }) { entry, day in
                    VStack(spacing: 4) {
                        if day { ConversationDivider(date: entry.at) }
                        if unreadLine == entry.id { ConversationDivider(date: nil) }
                        entryRow(entry)
                    }.padding(.horizontal, 12).padding(.vertical, 5)
                }
                .id(TimelineIdentity(revision: deliveries.searchRevision, entry: searchEntry))
                .scrollDismissesKeyboard(.interactively)
                if navigation.position != .latest {
                    Button { navigation.jumpToLatest() } label: {
                        Label(L10n.t(navigation.position == .newActivity ? .inboxTimelineNewer : .inboxTimelineLatest),
                              systemImage: "arrow.down") // nonlocalized: SF Symbol name
                            .font(.footnote.bold()).padding(12).background(.regularMaterial, in: Capsule())
                    }.padding(8).accessibilityIdentifier("inbox-latest")
                }
            } else {
                Text(L10n.t(.inboxTimelineEmpty)).font(.callout).foregroundStyle(Palette.supportingLabel)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("inbox-timeline-empty")
            }
        }
        .accessibilityElement(children: .contain)
        .confirmationDialog(InboxTimelinePresentation.entryDeleteTitle(),
                            isPresented: Binding(get: { deletingEntry != nil },
                                                 set: { if !$0 { deletingEntry = nil } }),
                            presenting: deletingEntry) { entry in
            Button(L10n.t(.inboxDeleteConfirmAction), role: .destructive) {
                guard current, conversation?.entryIDs.contains(entry.id) == true else { return }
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
                guard current else { return }
                inbox.deleteConversation(peerDeviceID: peerID, observedEntryIDs: observed)
                deliveries.refreshOutstanding()
                deletingConversation = nil
            }
            .accessibilityIdentifier("inbox-conversation-delete-confirm")
            Button(L10n.t(.commonCancel), role: .cancel) { deletingConversation = nil }
        } message: { _ in
            Text(InboxTimelinePresentation.conversationDeleteBody(peerName: peerName))
        }
    }

    /// Group accessible actions with the direction, content and local time.
    private func entryRow(_ entry: InboxTimelineEntry) -> some View {
        VStack(alignment: .leading, spacing: Metrics.hairline) {
            // VoiceOver announces direction even when the symbol and tint are hidden.
            HStack(spacing: Metrics.hairline) {
                Image(systemName: InboxTimelinePresentation.directionSymbol(of: entry))
                    .accessibilityHidden(true)
                Text(L10n.date(entry.at, dateStyle: .none, timeStyle: .short))
                    .font(.caption).monospacedDigit().foregroundStyle(Palette.supportingLabel)
                    .accessibilityLabel(InboxTimelinePresentation.direction(of: entry, peerName: peerName))
                    .accessibilityIdentifier("inbox-entry-direction")
                Spacer()
                if entry.kind == .message, let message = messageBody(entry) {
                    messageCopyButton(entry, message: message, identifier: "inbox-entry-copy")
                }
                if library.favorite(entry) {
                    Image(systemName: "star.fill").foregroundStyle(Palette.warningLabel) // nonlocalized: SF Symbol name
                }
                Menu {
                    entryActions(entry)
                } label: {
                    Image(systemName: "ellipsis").frame(width: 44, height: 44) // nonlocalized: SF Symbol name
                }.accessibilityLabel(InboxTimelinePresentation.menuLabel(of: entry, peerName: peerName))
                    .accessibilityIdentifier("inbox-entry-actions")
            }
            entryBody(entry)
            let activity = deliveries.activity(for: entry)
            if case let .uploading(sent, total) = activity, total > 0 {
                ProgressView(value: Double(max(0, min(sent, total))), total: Double(total))
                    .accessibilityLabel(L10n.t(.sendActiveHeading))
                    .accessibilityValue(L10n.percent(done: sent, total: total) ?? L10n.t(.commonStarting))
                    .accessibilityIdentifier("inbox-entry-progress")
            }
            if let state = activity.map({ InboxSendPresentation.status(for: $0) }) ?? InboxTimelinePresentation.state(of: entry) {
                HStack(spacing: Metrics.hairline) {
                    if let symbol = InboxTimelinePresentation.stateSymbol(of: entry) {
                        Image(systemName: symbol).accessibilityHidden(true)
                    }
                    Text(state)
                        .font(.caption)
                        .foregroundStyle(Palette.supportingLabel)
                        .accessibilityIdentifier("inbox-entry-state")
                }
            }
            // A visible control, not a swipe: a swipe action is undiscoverable
            // and unreachable to somebody navigating with VoiceOver. It never
            // deletes on its own — it raises the confirmation, which is the one
            // place any of this happens.
        }
        .padding(.horizontal, 12).padding(.bottom, 10)
        .frame(maxWidth: 490, alignment: .leading)
        .background(entry.direction == .sent ? Color.accentColor.opacity(0.12) :
                        Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(entry.id == searchEntry ? Color.accentColor : .clear))
        .contextMenu { entryActions(entry) }
        .padding(entry.direction == .sent ? .leading : .trailing, typeSize.isAccessibilitySize ? 0 : 28)
        .frame(maxWidth: .infinity, alignment: entry.direction == .sent ? .trailing : .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(InboxTimelinePresentation.accessibilityLabel(
            of: entry, peerName: peerName))
        .accessibilityIdentifier("inbox-entry.\(entry.id)")
    }

    @ViewBuilder
    private func entryActions(_ entry: InboxTimelineEntry) -> some View {
        if entry.kind == .message, let message = messageBody(entry) {
            messageCopyButton(entry, message: message, identifier: "inbox-entry-copy-top")
        }
        if entry.kind == .files && entry.direction == .received {
            Button(L10n.t(.inboxPreview)) { beginReceived(.open, entry) }
            Button(L10n.t(.inboxReceivedShare)) { beginReceived(.share, entry) }
            Button(L10n.t(.inboxReceivedSave)) { beginReceived(.export, entry) }
        }
        Button(L10n.t(library.favorite(entry) ? .inboxUnstar : .inboxStar)) {
            guard current, conversation?.entryIDs.contains(entry.id) == true else { return }
            library.toggleFavorite(entry)
        }.accessibilityIdentifier("inbox-entry-star")
        if entry.kind == .files || messageBody(entry) != nil {
            Button(L10n.t(.inboxForward)) { forwarding = entry }
                .accessibilityIdentifier("inbox-entry-forward")
        }
        Button(L10n.t(.inboxIOSEntryDelete), role: .destructive) {
            deletingEntry = entry
        }.accessibilityIdentifier("inbox-entry-delete")
    }

    @ViewBuilder
    private func entryBody(_ entry: InboxTimelineEntry) -> some View {
        if entry.kind == .message, let message = messageBody(entry) {
            let preview = InboxMessagePresentation.collapsedPreview(message.text)
            let expanded = expandedEntries.contains(entry.id)
            if preview != nil && expanded {
                messageDisclosureButton(entry, expanded: true, placement: "top")
            }
            Text(expanded ? message.text : preview ?? message.text)
                .font(.callout)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("inbox-entry-message-body")
            HStack {
                if preview != nil {
                    messageDisclosureButton(entry, expanded: expanded, placement: "bottom")
                }
                if preview != nil && expanded {
                    messageCopyButton(entry, message: message, identifier: "inbox-entry-copy-bottom")
                }
            }
        } else if entry.kind == .files {
            Text(InboxTimelinePresentation.fileNames(of: entry))
                .font(.callout)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            // Only what this device RECEIVED: an outgoing row carries no path,
            // and the sender's own copy is not this page's to hand out.
            if entry.direction == .received {
                receivedFileActions(entry)
            }
        } else if entry.direction == .sent {
            // A body this device no longer holds — the process died between the
            // durable plan and the body being written, and the staged copy went
            // with the plan. Said out loud rather than drawn as an empty row.
            InlineMessage(.warning, L10n.t(.inboxSentMessageMissing))
                .accessibilityIdentifier("inbox-sent-message-missing")
        } else {
            InlineMessage(.warning, L10n.t(.inboxConversationMessageMissing))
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
        .borderedAction()
        .accessibilityIdentifier("inbox-entry-text-disclosure-\(placement)")
    }

    private func messageCopyButton(_ entry: InboxTimelineEntry, message: InboxMessage,
                                   identifier: String) -> some View {
        Button {
            guard current, messageBody(entry)?.text == message.text else { return }
            UIPasteboard.general.string = message.text
            copiedEntryID = entry.id
        } label: {
            Label(L10n.t(copiedEntryID == entry.id ? .commonCopied : .commonCopy),
                  systemImage: copiedEntryID == entry.id ? "checkmark" : "doc.on.doc") // nonlocalized: SF Symbol names
                .labelStyle(.iconOnly).frame(width: 40, height: 40)
        }
        .accessibilityLabel(InboxMessagePresentation.copyActionLabel(
            copied: copiedEntryID == entry.id))
        .accessibilityIdentifier(identifier)
    }

    /// The protected body behind one row, read from the store its direction
    /// owns. The two namespaces are separate directories on purpose: task ids
    /// and job ids are minted by different systems and nothing makes them
    /// disjoint.
    private func messageBody(_ entry: InboxTimelineEntry) -> InboxMessage? {
        entry.direction == .received ? inbox.message(for: entry) : inbox.sentMessage(for: entry)
    }

    /// The live delivery behind an outgoing row, if this session is running one.
    /// Used to tell the confirmation that deleting will not stop it.
    private func runningItem(for entry: InboxTimelineEntry) -> InboxSendItem? {
        guard let jobID = entry.jobID else { return nil }
        return deliveries.items.first { $0.id == jobID }
    }

    // MARK: - actions

    /// The one place this page reads the bearer, and it reads it at the moment
    /// of use — so a sign-out landing between a button being enabled and that
    /// button being tapped produces an honest route to the account rather than a
    /// request with an empty credential.
    private func liveToken() -> String? {
        guard let token = session.bearerToken, !token.isEmpty,
              case .allowed = AccountGate.from(session.state, bearer: token) else {
            return nil
        }
        return token
    }

    private func sendMessage() {
        guard let token = liveToken() else { return onOpenAccount() }
        guard current, target?.canReceiveText == true else { return }
        deliveries.sendText(draft, token: token)
        // Cleared only if the model accepted it. A refusal keeps what the user
        // wrote, beside the sentence explaining why it did not go.
        if deliveries.refusal == nil { draft = "" }
    }

    private func sendFiles() {
        // Re-asked at the moment of use, so a page reused for another device
        // cannot seal this batch to it.
        guard let files = composer.batch(for: peerID) else { return }
        guard let token = liveToken() else { return onOpenAccount() }
        // `sourceDraftId: nil`, and it is a refusal rather than an omission: a
        // draft id is the authority to RETIRE a shared draft — to delete another
        // app's only copy of what it handed Relayium — and a batch chosen here
        // came from this app's own picker, so no send from this page can have
        // come from one.
        guard current, target != nil else { return }
        let revision = composer.selectionRevision
        deliveries.send(files: files, sourceDraftId: nil, token: token) { [source = composer.sourceLifetime] in
            withExtendedLifetime(source) {
                if composer.selectionRevision == revision { composer.clearFiles() }
            }
        }
    }

    private func forward(_ transfer: ConversationTransfer) -> Bool {
        guard current, let token = liveToken(), transfer.entry == forwarding,
              conversation?.entries.contains(transfer.entry) == true,
              let candidate = deliveries.candidates.first(where: { $0.id == transfer.destination && $0.isSendable }),
              candidate.id != peerID else { return false }
        switch transfer.payload {
        case .text(let body):
            guard candidate.canReceiveText, messageBody(transfer.entry)?.text == body else { return false }
            deliveries.sendText(body, token: token, forwardingTo: candidate.id, onStaged: {})
        case .attachments(let files, let holder):
            deliveries.send(files: files, sourceDraftId: nil, token: token, forwardingTo: candidate.id) {
                withExtendedLifetime(holder) {}
            }
        }
        return deliveries.refusal == nil
    }
}
