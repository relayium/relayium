import SwiftUI
import RelayiumAppKit
import RelayiumKit

/// **This device as a destination: what the account's other devices have sent
/// here, and the way to send them something back.**
///
/// ## What is new, and what it replaced
///
/// iOS composed the SEND half of the Device Inbox and none of the receive half.
/// Delivering to one of the account's own devices was a segmented control inside
/// the Send tab — *As a link* / *To a device* — and there was no receiver at all:
/// no `InboxController`, no conversation, no timeline, and no way for another
/// device to reach this one. This destination is the other half, and the
/// segmented control is gone with it. The two kinds of send are different
/// products, and which one you get is now decided by **which destination you are
/// on**, exactly as it already is on macOS (`DeviceSendSection`'s own comment is
/// the argument).
///
/// ## Two consents, and only one of them is asked here
///
/// macOS asks for a folder and then, separately, for permission to write into it
/// unattended. There is no folder question on iOS: deliveries land in
/// `Documents/Received`, which is the app's own container and the same directory
/// a stored-link download writes into. The RECEIVING consent is unchanged and
/// still explicit, still account-scoped and still default-off — a fixed
/// destination removes the folder question, never the permission one.
///
/// ## Nothing here decides anything
///
/// Which entry to draw is `DeviceInboxEntry`'s; every status sentence is
/// `IOSInboxCopy`'s; the conversation rows are `InboxTimelinePresentation`'s; and
/// which device is open is `InboxSendModel.focusedPeerID`, which is also what
/// `isolateFromPreviousAccount` clears on an account switch — so this view's
/// navigation path empties itself when the account leaves rather than needing to
/// remember to. All of those are drivable by `swift test`; a `switch` in a view
/// is a `switch` no test can reach.
struct DeviceInboxView: View {
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var inbox: InboxController
    @ObservedObject var deliveries: InboxSendModel
    /// Selects the Account destination. A closure rather than a session read, so
    /// the shell above stays ignorant of the account.
    @ObservedObject var library: InboxLibrary
    @ObservedObject var shared: SendSelectionModel
    @Environment(\.horizontalSizeClass) private var width
    @State private var favorites = false
    @State private var showingInbox = false
    let onOpenAccount: () -> Void

    @EnvironmentObject private var session: AccountSession

    /// Whether the one consent control is open. The ONLY presentation state
    /// this destination owns, and it is a `Bool`.
    ///
    /// Closed by default and opened on appearance while the receiver's own
    /// answer is still `.off` — see `openSettingsIfUnconfigured()`. `.off` means
    /// this destination cannot do the thing it exists for, so the control that
    /// fixes that is what the screen opens on; any other answer means the
    /// question has been settled, and the files that arrived are what the screen
    /// opens on instead.
    ///
    /// **Seeded on appearance rather than derived every render**, and that is
    /// the whole reason it is a `@State` and not a computed property. A derived
    /// `inbox.policy == .off` would slam the section shut under the finger the
    /// instant somebody chose *Ask first* — at the exact moment they are most
    /// likely to be reading the explanation under it.
    ///
    /// Deliberately not persisted: this is a disclosure over a control, not a
    /// preference, and the answer it is about is already durable in the
    /// receiver.
    private var searchEntry: String? { deliveries.focusedEntryID }
    @State private var showsSettings = false

    var body: some View {
        Group {
            if width == .regular, case .surface = DeviceInboxEntry.entry(gate: gate, isSignedIn: inbox.isSignedIn) {
                HStack(spacing: 0) {
                    NavigationStack { devices }.frame(minWidth: 212, idealWidth: 275, maxWidth: 295)
                    Divider()
                    NavigationStack {
                        if let peer = deliveries.focusedPeerID {
                            conversation(peer)
                        } else {
                            Label(L10n.t(.inboxChooseTarget), systemImage: "bubble.left.and.bubble.right") // nonlocalized: SF Symbol name
                                .foregroundStyle(Palette.supportingLabel)
                        }
                    }
                }
                .accessibilityElement(children: .contain)
            } else {
                NavigationStack(path: conversationPath) {
                    devices.navigationDestination(for: String.self) { conversation($0) }
                }
            }
        }
        .sheet(isPresented: $favorites) {
            ConversationBrowser(mode: .favorites, peerID: nil, library: library,
                                inbox: inbox, deliveries: deliveries)
        }
        .onChange(of: inbox.activeAccountID) { _ in favorites = false }
        .onAppear { showingInbox = true; setInboxVisible(scenePhase == .active) }
        .onDisappear { showingInbox = false; setInboxVisible(false) }
        .onChange(of: scenePhase) { phase in
            if showingInbox { setInboxVisible(phase == .active) }
        }
        .task {
            refreshTargets()
            openSettingsIfUnconfigured()
        }
    }

    private func conversation(_ peer: String) -> some View {
        DeviceConversationView(peerID: peer, searchEntry: searchEntry, inbox: inbox,
                               deliveries: deliveries, library: library, isVisible: showingInbox && scenePhase == .active && !favorites,
                               onOpenAccount: onOpenAccount)
            .id([inbox.activeAccountID ?? "", peer])
    }

    private var devices: some View {
        let entry = DeviceInboxEntry.entry(gate: gate, isSignedIn: inbox.isSignedIn)
        return ScrollViewReader { proxy in
            Group {
                if case .surface = entry {
                    List { content(for: entry) }
                        .listStyle(.insetGrouped)
                        .buttonStyle(.borderless)
                } else {
                    // Self-sizing account and help cards need to reflow at
                    // every text size. Only the conversation rows need a List.
                    DestinationPage { content(for: entry) }
                }
            }
            .navigationTitle(L10n.t(.inboxTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if case .surface = entry, library.account != nil, library.account == inbox.activeAccountID {
                    Button { favorites = true } label: {
                        Label(L10n.t(.inboxFavorites), systemImage: "star") // nonlocalized: SF Symbol name
                    }.accessibilityIdentifier("inbox-favorites")
                    Button {
                        withAnimation { proxy.scrollTo("receiving-settings", anchor: .top) }
                    } label: {
                        Label(L10n.t(.inboxPolicyHeading), systemImage: "gearshape") // nonlocalized: SF Symbol name
                    }.accessibilityIdentifier("inbox-receiving-settings")
                }
            }
        }
    }

    private func setInboxVisible(_ visible: Bool) {
        inbox.setInboxVisible(visible)
        deliveries.setInboxVisible(visible)
    }

    /// **The navigation path IS `InboxSendModel.focusedPeerID`.**
    ///
    /// One authority, not a `@State` mirror of one. That matters for a case a
    /// mirror gets wrong: `isolateFromPreviousAccount` drops the focus when the
    /// account changes, so an account switch while a conversation is open pops
    /// straight back to the list — rather than leaving the previous account's
    /// device page on screen with a composer aimed at it. `focusPeer` is also
    /// what `selectedCandidate` is derived from, so the page that opens and the
    /// device that may be sent to can never be two different answers.
    private var conversationPath: Binding<[String]> {
        Binding(get: { deliveries.focusedPeerID.map { [$0] } ?? [] },
                // `last`, so a system back gesture and a programmatic pop both
                // reduce to the same single write.
                set: { deliveries.focusPeer($0.last) })
    }

    /// Which of the three surfaces this destination is, decided once in
    /// `DeviceInboxEntry` and rendered here.
    ///
    /// The `switch` has no `default` and the entry type has no fall-through
    /// case: `statusOnly` exists precisely so that an account the receiver could
    /// not adopt renders the truthful status and the route to the account,
    /// rather than a policy control whose setter would return immediately.
    @ViewBuilder
    private func content(for entry: DeviceInboxEntry) -> some View {
        switch entry {
        case .surface:
            // Put pending questions and recovery first. Receiving settings stay available from the toolbar.
            askSection
            SharedDraftSection(inbox: inbox, deliveries: deliveries, shared: shared, send: sendDraft)
            statusSection
            conversationsSection
            DeviceDeliveryList(deliveries: deliveries, onOpenAccount: onOpenAccount)
            settingsSection.id("receiving-settings")
        case .statusOnly:
            statusSection
            openAccountCard(title: L10n.t(.inboxSignedOut),
                            message: L10n.t(.inboxIOSSignedOutBody))
        case .account(let gate):
            accountSection(gate)
        }
        IOSHelpCard(surface: .deviceInbox)
    }

    private var gate: AccountGate {
        AccountGate.from(session.state, bearer: session.bearerToken)
    }

    /// First-use setup, made findable without being made permanent.
    ///
    /// One direction only, and its exact scope: it never CLOSES the section, so
    /// choosing *Ask first* or *Automatic* leaves the explanation open under the
    /// finger, and a later visit to a configured inbox opens on what arrived.
    /// While the answer is still `.off` it does reopen on each appearance — a
    /// user who collapses an inbox that still cannot receive anything gets the
    /// remedy back next time they arrive, which is the behaviour wanted for the
    /// one state where the destination does not work at all.
    private func openSettingsIfUnconfigured() {
        if inbox.policy == .off { showsSettings = true }
    }

    // MARK: - status, and the one limitation that defines this platform

    private var statusSection: some View {
        // The status and manual check stay compact. Details live alongside the receiving policy.
        VStack(alignment: .leading, spacing: Metrics.tight) {
            HStack {
                Image(systemName: "tray.and.arrow.down").accessibilityHidden(true) // nonlocalized: SF Symbol name
                Text(IOSInboxCopy.status(for: inbox.state))
                    .accessibilityIdentifier("inbox-status")
            }
            .font(.subheadline.bold()).foregroundStyle(isReceiving ? Color.accentColor : Color.primary)
            if let recovery = IOSInboxCopy.recovery(for: inbox.state) {
                Button { perform(recovery) } label: {
                    Text(IOSInboxCopy.label(for: recovery)).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("inbox-recovery")
            }

            checkNow
            if !showsSettings {
                Text(L10n.t(.inboxIOSForegroundOnly)).font(.caption).foregroundStyle(Palette.supportingLabel)
                    .accessibilityIdentifier("inbox-foreground-only")
            }
            if inbox.conversationStoreIssue {
                InlineMessage(.warning, L10n.t(.inboxConversationStoreIssue))
            }
        }
    }

    /// **Check now: the running receiver asks central again, and says what it
    /// found.**
    ///
    /// The macOS control, with the same four rules, all of them the shared
    /// controller's rather than this view's:
    ///
    ///  * **It wakes the loop that is already running** — `inbox.checkNow()`,
    ///    never `inbox.retryNow()`. A restart cancels the generation, and with it
    ///    a delivery mid-download; a person asking whether anything else has
    ///    arrived must never interrupt the one that is arriving.
    ///  * **Offered only where it can do something**: `inbox.canCheckNow` is
    ///    every gate the loop itself applies — an account, the foreground, no
    ///    pause, a policy that is not Off, a folder — and
    ///    `InboxManualCheckPresentation.offersCheck` keeps it out of the states
    ///    that already carry their own recovery. Under Ask it checks and answers
    ///    nothing on the user's behalf: the held deliveries keep their own
    ///    Receive and Decline in `askSection`.
    ///  * **One pass per request.** Kept on screen, disabled and saying
    ///    Checking…, until the pass that answers it returns; the controller also
    ///    coalesces, so neither a double tap nor a tap during a delivery starts a
    ///    second pass.
    ///  * **The answer never claims an arrival.** "Nothing new", "Check
    ///    complete" or "didn't finish" — what arrived is the status line's, from
    ///    a durable receipt.
    ///
    /// No state of its own: the flag and the answer are `inbox.manualCheck`, so a
    /// sign-out or an account switch withdraws both with the generation.
    ///
    /// Secondary, not prominent: the hero's one prominent control is the
    /// recovery when there is one, and a healthy inbox checks on its own.
    @ViewBuilder
    private var checkNow: some View {
        if inbox.canCheckNow,
           inbox.manualCheck == .checking
            || InboxManualCheckPresentation.offersCheck(in: inbox.state) {
            Button { inbox.checkNow() } label: {
                Text(InboxManualCheckPresentation
                    .label(isChecking: inbox.manualCheck == .checking))
                    .frame(maxWidth: .infinity)
            }
            .borderedAction()
            .controlSize(.large)
            .disabled(inbox.manualCheck == .checking)
            .accessibilityIdentifier("inbox-check-now")
        }
        // The answer, beside the button that asked.
        if let answer = InboxManualCheckPresentation.feedback(for: inbox.manualCheck) {
            InlineMessage(inbox.manualCheck == .failed ? .warning : .info, answer)
                .accessibilityLabel(answer)
                .accessibilityIdentifier("inbox-check-result")
        }
    }

    /// Whether the radar is lit: the receiver is running and can take a
    /// delivery. Words carry the state first — the title is the status sentence
    /// — so this only decides the core's fill, never what anybody reads.
    private var isReceiving: Bool {
        switch inbox.state {
        case .ready, .asking, .working, .saved, .savedMessage:
            return true
        case .signedOut, .loading, .disabled, .folderMissing, .paused,
             .attention, .offline, .failed:
            return false
        }
    }

    // MARK: - the one consent

    /// Off, ask, or automatic — the user's own answer, stored per account and
    /// default-off.
    ///
    /// Off persists across launches. Leaving the app may still allow a
    /// current delivery to finish during a short system grant.
    ///
    /// ## Why the control is disclosed, and when it is not
    ///
    /// It is the whole first-use setup and then it is over. Somebody who has
    /// never used this destination has to find it, and somebody who answered it
    /// three weeks ago should not scroll past it to reach the file that just
    /// arrived. So the disclosure starts **open** in the one state where the
    /// answer is still owed — `policy == .off`, which is not a setting on a
    /// working feature but the feature being off, and the status card above says
    /// so in words with this as its remedy.
    ///
    /// **A refusal is rendered OUTSIDE the disclosure**, so no collapse can hide
    /// it: a warning only visible behind a chevron the user has closed is a
    /// warning that is not visible. Only the refusals THIS card's controls
    /// produced, though — a refused answer to a held delivery renders in
    /// `askSection`, beside the buttons it belongs to.
    private var settingsSection: some View {
        SectionCard(L10n.t(.inboxPolicyHeading)) {
            // A refusal of a CONFIGURATION change, beside the control that
            // produced it and never inside the collapsed part. The refused
            // answer to a held delivery is not one of these: it renders in
            // `askSection`, beside the buttons `respond` restored.
            if let error = inbox.settingsError, error.source == .configuration {
                InlineMessage(.warning, InboxSettingsErrorCopy.message(error))
                    .accessibilityIdentifier("inbox-settings-error")
            }

            DisclosureGroup(isExpanded: $showsSettings) {
                VStack(alignment: .leading, spacing: Metrics.inner) {
                    Picker(L10n.t(.inboxPolicyHeading),
                           selection: Binding(get: { inbox.policy },
                                              set: { inbox.setPolicy($0) })) {
                        ForEach(InboxAutoAccept.allCases, id: \.self) { policy in
                            Text(InboxPolicyPresentation.label(for: policy)).tag(policy)
                        }
                    }
                    .pickerStyle(.wheel)
                    .labelsHidden()
                    .accessibilityIdentifier("inbox-policy")

                    Text(L10n.t(.inboxIOSPolicyExplain))
                        .font(.footnote)
                        .foregroundStyle(Palette.supportingLabel)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(L10n.t(.inboxIOSExplain)).font(.footnote).foregroundStyle(Palette.supportingLabel)
                        .accessibilityIdentifier("inbox-policy-explanation")
                    PathRail(stops: PathRailPresentation.iosDeviceInbox())
                    TransferAlertSettings()

                    InlineMessage(.info, L10n.t(.inboxIOSForegroundOnly))
                        .accessibilityIdentifier("inbox-foreground-only")

                    // Where the bytes go, named as the Files-app route the user can
                    // actually walk — the same route a stored-link receive names, built
                    // from the same two constants.
                    Text(IOSInboxCopy.folderExplanation())
                        .font(.footnote)
                        .foregroundStyle(Palette.supportingLabel)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("inbox-folder")

                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, Metrics.hairline)
            } label: {
                // The label states the ANSWER, not just the name of the
                // question. A closed row saying only "Receiving" would hide the
                // one fact a person opens it to check, and the whole point of
                // closing it is that they no longer have to.
                //
                // **The identifier is on this leaf, not on the group.**
                // `DeviceInboxUITests.testEachReceivingPolicyChoiceIsSeparatelyIdentifiable`
                // is the record of what a container identifier does here: it
                // reaches into the controls underneath and `inbox-policy` stops
                // resolving to the picker. A label leaf cannot, and tapping it
                // still toggles the row it is the label of.
                Text(L10n.detail([L10n.t(.inboxPolicyHeading),
                                  InboxPolicyPresentation.label(for: inbox.policy)]))
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("inbox-settings-disclosure")
            }
            .tint(Palette.supportingLabel)
        }
    }

    // MARK: - deliveries central is holding for an answer

    /// Under `ask`, nothing is downloaded and nothing is written until the user
    /// says yes — so these rows carry no name, no preview and no sender: the
    /// manifest is not decrypted until a task is claimed, and claiming is what
    /// is being asked about.
    ///
    /// **And the refusal of an answer renders here, not with the settings.**
    /// `.askResponseFailed` is an `InboxSettingsError` by type only: it is
    /// produced by the Accept/Decline in this card, and `InboxController.respond`
    /// puts the question back so those very buttons are on screen again. Drawn
    /// with the configuration at the bottom of the destination it sat below
    /// every conversation, detached from the action that failed and from the
    /// retry. `InboxSettingsErrorSource` is the routing, so this card and
    /// `settingsSection` partition the cases and neither can show the other's.
    @ViewBuilder
    private var askSection: some View {
        if !inbox.asking.isEmpty || askFailure != nil {
            SectionCard(L10n.t(.inboxAskHeading)) {
                if let askFailure {
                    InlineMessage(.warning, InboxSettingsErrorCopy.message(askFailure))
                        .accessibilityIdentifier("inbox-ask-error")
                }
                if !inbox.asking.isEmpty {
                    Text(L10n.t(.inboxAskExplain))
                        .font(.footnote)
                        .foregroundStyle(Palette.supportingLabel)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(inbox.asking) { item in
                        askRow(item)
                    }
                }
            }
        }
    }

    /// The refused answer, when that is what the last refusal was. Pressing
    /// Accept or Decline again clears it — `respond` nils `settingsError`
    /// before it retries — so the recovery is the restored button itself.
    private var askFailure: InboxSettingsError? {
        guard let error = inbox.settingsError, error.source == .pendingAnswer else { return nil }
        return error
    }

    private func askRow(_ item: InboxAskItem) -> some View {
        VStack(alignment: .leading, spacing: Metrics.tight) {
            // The two facts an unclaimed task may reveal — how big the
            // ciphertext is and when it expires — so two waiting questions do
            // not render as identical rows.
            Text(L10n.detail([
                L10n.bytes(item.ciphertextBytes),
                L10n.t(.commonExpires, [
                    L10n.date(Date(timeIntervalSince1970: TimeInterval(item.expiresAt)),
                              dateStyle: .medium, timeStyle: .short),
                ]),
            ]))
            .font(.footnote)
            .foregroundStyle(Palette.supportingLabel)
            .fixedSize(horizontal: false, vertical: true)

            Button(L10n.t(.inboxAskAccept)) { inbox.respond(toAsk: item.id, accept: true) }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            Button(L10n.t(.inboxAskDecline), role: .destructive) {
                inbox.respond(toAsk: item.id, accept: false)
            }
            .borderedAction(.destructive)
            .controlSize(.large)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("inbox-ask.\(item.id)")
    }

    // MARK: - the devices, and what has passed between them

    /// **One list, and every row opens a page.**
    ///
    /// It is deliberately not two lists side by side. A device the account owns
    /// and a conversation with that device are the same thing at two ages, and
    /// splitting them would put the same MacBook in two places — once because it
    /// can receive, once because it has sent something — with different actions
    /// under each. So the rows are merged by device id: the conversation supplies
    /// the history, the directory supplies the ones that have none yet, and every
    /// row leads to the same page.
    ///
    /// Devices that cannot currently be sent to are kept rather than filtered
    /// out, for the reason the target list already keeps them: a device whose
    /// owner turned receiving off is the device the user is looking for, and
    /// dropping it turns a two-second fix into "Relayium cannot see my Mac".
    /// Whether the page it opens may SEND is `selectedCandidate`'s answer, taken
    /// there and not here.
    private var conversationsSection: some View {
        Section(L10n.t(.inboxConversationsHeading)) {
            // **Stacked, not side by side.** This paragraph is 160 characters in
            // English and 47 unspaced characters in Chinese; beside a control
            // with a zero-minimum spacer its first line ends flush against the
            // button, which rendered as "onto a Mac Refresh" on an iPhone. A
            // first-baseline alignment also parked a one-line control on a
            // four-line paragraph's FIRST line, so the action read as part of
            // the sentence rather than as the group's.
            VStack(alignment: .leading, spacing: Metrics.tight) {
                Text(L10n.t(.sendDeviceExplain))
                    .font(.footnote)
                    .foregroundStyle(Palette.supportingLabel)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("inbox-devices-explain")
                // The target is built INSIDE the label, so the button owns the
                // 44pt rectangle rather than having one framed around it: a
                // frame applied to the `Button` sizes the control, while the
                // shape a tap actually resolves against is the label's.
                Button(action: refreshTargets) {
                    Text(L10n.t(.commonRefresh))
                        .frame(minWidth: Metrics.hitTarget,
                               minHeight: Metrics.hitTarget,
                               alignment: .leading)
                        .contentShape(Rectangle())
                }
                .textAction()
                .disabled(deliveries.directory == .loading)
                .accessibilityIdentifier("inbox-devices-refresh")
            }

            // The directory's own state, when the list itself is not the answer.
            // `unavailable` is deliberately not an empty list: "you have no
            // other device" and "we could not ask" have different remedies.
            if let message = InboxSendPresentation.text(for: deliveries.directory) {
                switch deliveries.directory {
                case .loading:
                    ProgressView { Text(message) }
                default:
                    InlineMessage(.warning, message)
                }
            }

            if rows.isEmpty {
                // nonlocalized: SF Symbol name. The pair of devices that WOULD
                // exchange something — an iOS 14 symbol, safely below this
                // app's 16.0 floor.
                // Two parts, because the list is empty for two different reasons
                // at once and they have different remedies: nothing has arrived
                // (the message), and there may be no device on the account that
                // could send or receive yet (the detail, which names how to set
                // one up). One sentence would have answered only whichever the
                // reader was not asking about.
                EmptyStateView(symbol: "laptopcomputer.and.iphone",
                               message: L10n.t(.inboxIOSConversationsEmpty),
                               detail: L10n.t(.sendDeviceNoneHelp))
            }

            InboxHistorySearch(inbox: inbox) { peer, record in
                deliveries.focusPeer(peer, entryID: record)
            }.id(inbox.activeAccountID)
            ForEach(rows, id: \.peerID) { row in
                deviceRow(row)
                    .listRowBackground(deliveries.focusedPeerID == row.peerID
                        ? Color.accentColor.opacity(0.12) : Color(uiColor: .secondarySystemGroupedBackground))
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) { rowActions(row) }
                    .buttonStyle(.automatic)
                    .contextMenu { rowActions(row) }
            }
        }
    }

    /// One row: a device id, the name to draw it under, and the history it has.
    ///
    /// A local type rather than a tuple with four members, so the merge below
    /// reads as what it is and the row builder cannot take its fields in the
    /// wrong order.
    private struct DeviceRow {
        let peerID: String
        let name: String
        let conversation: InboxConversation?
        let candidate: InboxSendCandidate?
    }

    /// Conversations first, newest activity first, then the devices with no
    /// history yet.
    ///
    /// That order is the product: the list answers "what has arrived" before it
    /// answers "where could I send", and a device that just delivered something
    /// is the one the user is most likely to be looking for. `conversations` is
    /// already ordered by the store; the remainder keeps the directory's order,
    /// which is central's.
    private var rows: [DeviceRow] {
        var seen: Set<String> = []
        var merged: [DeviceRow] = []
        for conversation in inbox.conversations {
            seen.insert(conversation.peerDeviceID)
            merged.append(DeviceRow(
                peerID: conversation.peerDeviceID,
                name: InboxTimelinePresentation.conversationName(
                    conversation,
                    resolvedName: inbox.displayName(for: conversation),
                    isRemoved: inbox.isRemoved(conversation.peerDeviceID)),
                conversation: conversation,
                candidate: deliveries.candidates.first { $0.id == conversation.peerDeviceID }))
        }
        for candidate in deliveries.candidates where !seen.contains(candidate.id) {
            merged.append(DeviceRow(peerID: candidate.id,
                                    name: InboxSendPresentation.name(of: candidate),
                                    conversation: nil,
                                    candidate: candidate))
        }
        let pinned = Set(merged.map(\.peerID).filter { library.pinned($0) })
        return merged.filter { pinned.contains($0.peerID) } + merged.filter { !pinned.contains($0.peerID) }
    }

    @ViewBuilder
    private func rowActions(_ row: DeviceRow) -> some View {
        let pinned = library.pinned(row.peerID)
        let unread = (row.conversation?.unreadCount ?? 0) > 0 || library.reminder(row.peerID)
        Button {
            guard library === deliveries.library, library.account == inbox.activeAccountID else { return }
            library.togglePin(row.peerID)
        } label: {
            Label(L10n.t(pinned ? .inboxUnpin : .inboxPin), systemImage: pinned ? "pin.slash" : "pin") // nonlocalized: SF Symbol names
        }.tint(Palette.warningLabel).accessibilityIdentifier("inbox-pin")
        if let conversation = row.conversation {
            Button {
                guard library === deliveries.library, library.account == inbox.activeAccountID else { return }
                if unread { inbox.markConversationRead(row.peerID, observedEntryIDs: conversation.entryIDs) }
                library.remind(row.peerID, !unread)
            } label: {
                Label(L10n.t(unread ? .inboxRead : .inboxUnread),
                      systemImage: unread ? "envelope.open" : "envelope.badge") // nonlocalized: SF Symbol names
            }.tint(.blue).accessibilityIdentifier("inbox-toggle-unread")
        }
    }

    private func deviceRow(_ row: DeviceRow) -> some View {
        let unread = row.conversation?.unreadCount ?? 0
        return Button {
            deliveries.focusPeer(row.peerID)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: Metrics.inner) {
                VStack(alignment: .leading, spacing: Metrics.hairline) {
                    Text(row.name)
                        .font(.callout)
                        // Weight, not colour: an unread row has to read as one
                        // in monochrome and with colour filters on.
                        .fontWeight(unread > 0 ? .semibold : .regular)
                        .fixedSize(horizontal: false, vertical: true)
                    // What the row is about, and never both at once: a
                    // conversation says what is unread and when it last moved, a
                    // device with no history says whether it can be sent to.
                    if let conversation = row.conversation {
                        Text(InboxTimelinePresentation.conversationSummary(conversation))
                            .font(.footnote)
                            .foregroundStyle(Palette.supportingLabel)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if let candidate = row.candidate {
                        Text(InboxSendPresentation.detail(for: candidate))
                            .font(.footnote)
                            .foregroundStyle(Palette.supportingLabel)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if unread > 0 {
                        Text(L10n.t(.inboxConversationUnread, [L10n.number(unread)]))
                            .font(.footnote)
                            .foregroundStyle(Palette.supportingLabel)
                    }
                }
                Spacer(minLength: 0)
                if library.pinned(row.peerID) {
                    Image(systemName: "pin.fill").foregroundStyle(Palette.warningLabel) // nonlocalized: SF Symbol name
                }
                if unread > 0 || library.reminder(row.peerID) {
                    Circle().fill(Color.accentColor).frame(width: 9, height: 9)
                }
                Image(systemName: "chevron.forward") // nonlocalized: SF Symbol name
                    .font(.footnote)
                    // secondary-role: chevron — a disclosure indicator, not prose. Non-text.
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: Metrics.hitTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // One spoken row naming the device it opens, rather than five identical
        // "Open" buttons. The unread count is inside the combined children, so
        // VoiceOver reads it as part of the row it belongs to.
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L10n.t(.inboxIOSOpenConversation, [L10n.token(row.name)]))
        .accessibilityValue([
            unread > 0 ? L10n.t(.inboxConversationUnread, [L10n.number(unread)]) : nil,
            library.reminder(row.peerID) ? L10n.t(.inboxUnreadLine) : nil,
            library.pinned(row.peerID) ? L10n.t(.inboxUnpin) : nil
        ].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("inbox-conversation.\(row.peerID)")
    }

    // MARK: - no usable account

    /// Signed out, unverified, frozen or still restoring — each with the one
    /// action that resolves it, and none of them a second sign-in form.
    ///
    /// `.allowed` is unreachable: `DeviceInboxEntry.entry` maps it to
    /// `statusOnly`, precisely so a gate is never handed a state it has nothing
    /// to say about. It is listed rather than defaulted so that stays a compile
    /// error if the entry rule ever changes.
    @ViewBuilder
    private func accountSection(_ gate: AccountGate) -> some View {
        switch gate {
        case .allowed:
            // Rendered as the surface's own status instead of nothing at all:
            // an arm that drew empty would be a blank destination if the entry
            // rule above ever let one through.
            statusSection
        case .loading:
            // Not the sign-in gate. Restoring is a keychain read that usually
            // succeeds, and asking for a password during it is a lie the user
            // acts on — by typing credentials they did not need to.
            SectionCard { ProgressView { Text(L10n.t(.accountRestoring)) } }
        case .signInRequired:
            openAccountCard(title: L10n.t(.inboxSignedOut),
                            message: L10n.t(.inboxIOSSignedOutBody),
                            actionTitle: L10n.t(.gateSignIn))
        case .unavailable(let message):
            // A different fact from "you need an account": this user IS signed
            // in, and telling them to sign in would be a false sentence with a
            // useless remedy.
            openAccountCard(title: L10n.t(.contentAccountLoadFailed), message: message)
        case .verifyEmail(let email):
            // The address is the user's own: isolated, never translated.
            openAccountCard(title: L10n.t(.contentCheckEmailTitle),
                            message: L10n.t(.contentCheckEmailBody, [L10n.token(email)]))
        case .pendingDeletion(let purgeAfter, _):
            // To the Account destination, which owns reactivation — not to a
            // second copy of that button with its own busy state to keep in step.
            openAccountCard(title: L10n.t(.contentPendingDeletionTitle),
                            message: L10n.t(.contentPendingDeletionBody, [
                                L10n.date(Date(timeIntervalSince1970: TimeInterval(purgeAfter)),
                                          dateStyle: .medium, timeStyle: .none),
                            ]))
        }
    }

    /// The shared shape of every account refusal: what is true, and the one way
    /// out of it.
    ///
    /// In a card, and its heading is the card's — this is the whole destination
    /// for a signed-out user, and a bare heading with a paragraph on an
    /// otherwise empty page reads as something that failed to load.
    private func openAccountCard(title: String, message: String,
                                 actionTitle: String? = nil) -> some View {
        SectionCard(title) {
            Button(action: onOpenAccount) {
                Text(actionTitle ?? L10n.t(.gateOpenAccount)).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .accessibilityIdentifier("inbox-open-account")
            Text(message)
                .font(.callout)
                .foregroundStyle(Palette.supportingLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - actions

    /// The one place this destination reads the bearer, and it reads it at the
    /// moment of use.
    ///
    /// An empty or unusable credential is reported by the model as an
    /// unauthorized directory rather than as a network failure, and the sentence
    /// that produces names the account. Nothing here is held in `@State`.
    private func sendDraft(_ draft: SharedDraftSummary, account: String, recipient: InboxSendCandidate) -> String? {
        guard inbox.activeAccountID == account, let token = session.bearerToken, !token.isEmpty,
              case .allowed = AccountGate.from(session.state, bearer: token) else {
            onOpenAccount()
            return L10n.t(.errorCloudUnauthorized)
        }
        guard deliveries.directory == .loaded, recipient.isSendable, deliveries.candidates.contains(recipient) else {
            return L10n.t(.sendDeviceNoneHelp)
        }
        guard let files = shared.deviceFiles(for: draft, accountID: account) else {
            return L10n.t(.inboxUnavailableFile)
        }
        deliveries.send(files: files, sourceDraftId: draft.id, token: token, forwardingTo: recipient.id)
        return deliveries.refusal.map { InboxSendPresentation.text(for: $0) }
    }

    private func refreshTargets() {
        deliveries.refreshTargets(token: session.bearerToken ?? "")
    }

    /// What a recovery control does.
    ///
    /// `chooseFolder` is listed and does nothing, because it is unreachable:
    /// `IOSInboxCopy.recovery` maps it to `.retry` before this is ever called.
    /// It is listed rather than defaulted so a change there is a decision here
    /// rather than a button that silently stops working.
    private func perform(_ recovery: InboxRecovery) {
        switch recovery {
        case .retry:        inbox.retryNow()
        case .resume:       inbox.resume()
        case .answer:       break   // the questions are already on this screen
        case .chooseFolder: break   // unreachable — see IOSInboxCopy.recovery
        }
    }
}
