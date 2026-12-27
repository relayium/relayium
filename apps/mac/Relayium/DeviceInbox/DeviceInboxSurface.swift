import AppKit
import RelayiumAppKit
import RelayiumKit
import SwiftUI

/// Device Inbox shows receiving controls and device management in the
/// overview. Opening a device keeps the switcher beside that conversation.
/// Both use the same account gate and the sender's current focus.
///
/// ## Why the two consents are separate, on screen as well as in storage
///
/// Choosing a folder is an authorization the user gives this app. Turning
/// receiving on is a decision to let their other devices write into it without
/// them present. They are two different consents, so they are two different
/// controls, and choosing a folder leaves the policy exactly where it was. A
/// single "Receive files into…" control would silently make the first act imply
/// the second, which is the one thing PRD §8 says it must not do.
///
/// ## Why every state renders
///
/// `InboxRuntimeState` is a closed enum and this view switches over all of it
/// with no `default:`. The failure that matters is not an ugly screen — it is a
/// screen that says "Ready to receive" while the folder grant is revoked, which
/// tells the user their Mac will take a file it will in fact refuse. Each state
/// therefore renders its own sentence, and the ones that a person can act on
/// render the action beside it.
///
/// ## Accessibility identifiers live on leaves
///
/// Every identifier below is on a `Text`, a `Button` or a `Picker` option, never
/// on the `Section`, `HStack` or `VStack` containing them. SwiftUI propagates a
/// container's identifier downward, and this pane has already lost two controls
/// that way — the Reveal button inside a named result row, and all four answer
/// buttons inside a named Ask section. Both looked correct on screen.
struct DeviceInboxSurface: View {
    let onAccount: (AuthMode) -> Void

    @EnvironmentObject private var inbox: InboxController
    /// The SEND half of the same capability.
    ///
    /// This surface shipped with only the receive half, and the consequence was
    /// not cosmetic: the only thing in the product that could start a device
    /// delivery was the Web app and the iOS Send tab, so a Mac could receive
    /// from a browser and could not send to another Mac at all. It is rendered
    /// here rather than under Send a link because the two are different products
    /// — a link anybody holding it can open, versus files sealed to one device
    /// with no link at all — and on macOS that choice is made by which
    /// destination you are on. See `DeviceSendSection`.
    @EnvironmentObject private var deliveries: InboxSendModel
    @EnvironmentObject private var actions: InboxActions
    @EnvironmentObject private var loginItem: LoginItemPreference
    /// Read for exactly one thing: whether there is an account to sign in to, and
    /// what is standing in the way if there is not. The controller's own
    /// `isSignedIn` cannot answer that — it only knows whether it adopted one —
    /// so a signed-out pane built on it alone could say nothing more useful than
    /// "sign in", including to somebody whose address is merely unverified.
    @EnvironmentObject private var session: AccountSession
    /// Which row last had its Copy pressed, so that button can say "Copied".
    ///
    /// Keyed by the delivery's id rather than by its position, because the list
    /// is newest first and a message arriving while the pane is open would move
    /// the confirmation onto somebody else's row. It is never rendered — it is
    /// compared, and the row's visible text is the message and its time.
    @State private var copiedMessageID: String?

    @State private var pendingDeletion: HistoryDeletion?

    private struct HistoryDeletion {
        let account: String
        let revision: Int
        let peerID: String
        let name: String
        let observed: Set<String>
    }

    private var entry: DeviceInboxEntry {
        DeviceInboxEntry.entry(
            gate: AccountGate.from(session.state, bearer: session.bearerToken),
            isSignedIn: inbox.isSignedIn)
    }

    var body: some View {
        Group {
            switch entry {
            case .surface:
                if let peer = openPeer {
                    // A secondary click can target a different device without
                    // opening it, marking it read or disturbing the current draft.
                    let account = inbox.activeAccountID
                    let revision = deliveries.focusRevision
                    let requestDeletion: (InboxConversation) -> Void = { conversation in
                        guard let account, account == inbox.activeAccountID,
                              revision == deliveries.focusRevision else { return }
                        pendingDeletion = HistoryDeletion(
                            account: account, revision: revision, peerID: conversation.peerDeviceID,
                            name: conversationName(conversation), observed: conversation.entryIDs)
                    }
                    GeometryReader { bounds in
                        HStack(spacing: 0) {
                            ConversationSidebar(
                                peers: InboxConversationPeer.list(candidates: deliveries.candidates,
                                                                  history: inbox.conversations),
                                current: peer.id, historyName: conversationName, open: open,
                                requestDeletion: requestDeletion)
                                .frame(width: min(248, max(174, bounds.size.width * 0.26)))
                            Divider()
                            DeviceConversationPage(peerID: peer.id, peerName: peer.name,
                                                   searchEntry: deliveries.focusedEntryID,
                                                   deliveries: deliveries, requestDeletion: requestDeletion,
                                                   onAccount: { onAccount(.signIn) },
                                                   onBack: { closePeer() })
                                .id(peer.id)
                        }
                    }
                    .confirmationDialog(InboxTimelinePresentation.conversationDeleteTitle(
                        count: pendingDeletion?.observed.count ?? 0),
                        isPresented: Binding(get: { pendingDeletion != nil },
                                             set: { if !$0 { pendingDeletion = nil } }),
                        presenting: pendingDeletion) { request in
                        Button(L10n.t(.inboxDeleteConfirmAction), role: .destructive) {
                            guard request.account == inbox.activeAccountID,
                                  request.revision == deliveries.focusRevision else { return }
                            inbox.deleteConversation(peerDeviceID: request.peerID,
                                                     observedEntryIDs: request.observed)
                            let remaining = inbox.conversations.first { $0.id == request.peerID }?.entryIDs ?? []
                            deliveries.library.forget(request.observed.subtracting(remaining))
                            if remaining.isEmpty { deliveries.library.remind(request.peerID, false) }
                            deliveries.refreshOutstanding()
                            pendingDeletion = nil
                        }
                        .accessibilityIdentifier("inbox-conversation-delete-confirm")
                        Button(L10n.t(.commonCancel), role: .cancel) { pendingDeletion = nil }
                    } message: { request in
                        Text(InboxTimelinePresentation.conversationDeleteBody(peerName: request.name))
                    }
                } else {
                    overview {
                        askSection
                        statusSection(offersControls: true)
                        notificationSection
                        if inbox.folder.url == nil { folderSection }
                        Button {
                            actions.present(.browse(.favorites, nil), using: deliveries)
                        } label: {
                            Label(L10n.t(.inboxFavorites), systemImage: "star")
                        }
                        .buttonStyle(.referenceSecondary)
                        InboxHistorySearch(inbox: inbox) { peer, record in
                            deliveries.focusPeer(peer, entryID: record)
                        }.id(inbox.activeAccountID)
                        DeviceSendSection(deliveries: deliveries,
                                          conversations: inbox.conversations,
                                          conversationSummary: conversationSummary,
                                          onAccount: { onAccount(.signIn) })
                        conversationsSection
                        if inbox.folder.url != nil { folderSection }
                        policySection
                        residencySection
                    }
                }
            case .statusOnly:
                overview { statusSection(offersControls: false) }
            case let .account(gate):
                overview { accountSection(gate) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .modifier(InboxPanelHost())
        .task {
            inbox.refreshFolder()
            inbox.refreshNotificationPermission()
            loginItem.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(
            for: NSApplication.didBecomeActiveNotification)) { _ in
            inbox.refreshNotificationPermission()
        }
        // The open PAGE is not cleared here, and does not need to be:
        // `InboxSendModel.isolateFromPreviousAccount` drops the focus itself,
        // synchronously, on the same account event — which is the whole reason
        // this surface no longer keeps an answer of its own. What is left here
        // is this view's own scrap of presentation state, which belongs to
        // nothing else.
        .onChange(of: inbox.activeAccountID) { _ in
            copiedMessageID = nil
            pendingDeletion = nil
        }
        .onChange(of: deliveries.focusRevision) { _ in pendingDeletion = nil }
    }

    // MARK: - conversations

    private func overview<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.section) {
                content()
                HelpCard(surface: .deviceInbox)
            }
            .frame(maxWidth: Metrics.readingMeasure, alignment: .leading)
            .padding(.horizontal, Metrics.page)
            .padding(.top, Metrics.pageTop)
            .padding(.bottom, Metrics.pageBottom)
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private var conversationsSection: some View {
        let listedDeviceIDs = Set(deliveries.candidates.map(\.id))
        let historyOnly = inbox.conversations.filter { !listedDeviceIDs.contains($0.peerDeviceID) }
        if inbox.conversationStoreIssue || !historyOnly.isEmpty {
            SectionCard(title: L10n.t(.inboxConversationsHeading),
                        titleIdentifier: "inbox-conversations",
                        rows: true) {
                CardRows {
                    if inbox.conversationStoreIssue {
                        CardBlockRow {
                            InlineMessage(.failure, L10n.t(.inboxConversationStoreIssue))
                                .accessibilityIdentifier("inbox-conversation-store-issue")
                        }
                    }
                    CardRowList(historyOnly) { conversation in
                        conversationRow(conversation)
                    }
                }
            }
        }
    }

    private func conversationRow(_ conversation: InboxConversation) -> some View {
        HStack(alignment: .center, spacing: 11) {
            GlyphChip(symbol: "laptopcomputer.and.iphone")
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    if conversation.unreadCount > 0 {
                        // The unread count below says it in words; the dot is
                        // the second carrier, in the app's one live colour.
                        Circle().fill(Palette.action).frame(width: 7, height: 7)
                            .accessibilityHidden(true)
                    }
                    Text(conversationName(conversation))
                        .font(.body.weight(conversation.unreadCount > 0 ? .semibold : .medium))
                        .foregroundStyle(Palette.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(conversationSummary(conversation))
                    .font(.subheadline).foregroundStyle(Palette.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                if conversation.unreadCount > 0 {
                    Text(L10n.t(.inboxConversationUnread,
                                [L10n.number(conversation.unreadCount)]))
                        .font(.subheadline.weight(.medium)).foregroundStyle(Palette.actionLabel)
                }
            }
            Spacer(minLength: Metrics.tight)
            Button(L10n.t(.inboxOpenDeviceInbox)) {
                open(conversation.peerDeviceID)
            }
            // The platform's bordered button. On macOS 15 a press on this row's
            // reference-styled Open reached the scroll view's document view and
            // never the button, so the row's one navigation uses AppKit's own
            // control, which takes the press there.
            .buttonStyle(.bordered)
            .accessibilityLabel(L10n.detail([
                L10n.t(.inboxOpenDeviceInbox), conversationName(conversation)]))
            .accessibilityIdentifier("inbox-conversation-open")
        }
        .padding(.vertical, Metrics.rowVertical)
        .padding(.horizontal, Metrics.rowHorizontal)
        .frame(maxWidth: .infinity, minHeight: Metrics.rowMinHeight, alignment: .leading)
    }

    private func conversationName(_ conversation: InboxConversation) -> String {
        if conversation.peerDeviceID == InboxConversationStore.legacySenderID {
            return L10n.t(.inboxConversationLegacy)
        }
        let name = deliveries.localName(conversation.peerDeviceID, original: inbox.displayName(for: conversation))
        return inbox.isRemoved(conversation.peerDeviceID)
            ? L10n.detail([name, L10n.t(.inboxConversationRemoved)]) : name
    }

    /// The device whose page is up, with the name this list already resolved.
    ///
    /// Nil unless the peer still has SOMETHING true to render — a local history
    /// or a live device row. A peer with neither cannot fill a page: there is no
    /// timeline to read and no composer that could work, so the list is what is
    /// shown instead of a header over two empty sections.
    private var openPeer: (id: String, name: String)? {
        guard let id = deliveries.focusedPeerID else { return nil }
        if let conversation = inbox.conversations.first(where: { $0.peerDeviceID == id }) {
            return (id, conversationName(conversation))
        }
        if let candidate = deliveries.candidates.first(where: { $0.id == id }) {
            return (id, deliveries.recipientLabel(candidate))
        }
        return nil
    }

    /// Open one device's page.
    ///
    /// **One write, to the one place the answer lives.** This surface keeps no
    /// copy: `openPeer` above reads the model back on every render, so a peer
    /// that is already the focused one still renders its page — the previous
    /// version set a `@State` mirror from a change handler, and a mirror that
    /// had been rebuilt as `nil` never learned about a write that changed
    /// nothing. That is the whole of the defect where *Send content* stopped
    /// opening anything until the app was force-quit.
    ///
    /// It takes ANY peer, including one that cannot be sent to — a removed
    /// device, or the read-only bucket that predates authenticated attribution.
    /// The composer is not gated here and must not be: `selectedCandidate` is
    /// the model's own answer to whether this page may send, and it is nil for
    /// exactly those peers without anything being cleared.
    private func open(_ peerID: String) {
        deliveries.focusPeer(peerID)
    }

    /// Back to the list. There is one answer to clear.
    private func closePeer() {
        deliveries.focusPeer(nil)
        copiedMessageID = nil
    }

    private func conversationSummary(_ conversation: InboxConversation) -> String {
        var parts: [String] = []
        let unread = conversation.entries.filter { $0.isUnread }
        let unreadMessages = unread.filter { $0.kind == .message }.count
        let unreadFiles = unread.reduce(0) { $0 + $1.fileCount }
        if unreadMessages > 0 {
            parts.append(L10n.detail([
                L10n.number(unreadMessages), L10n.t(.inboxSavedMessage)]))
        }
        if unreadFiles > 0 {
            parts.append(L10n.plural(.inboxSavedFiles, unreadFiles))
        }
        parts.append(L10n.date(conversation.lastActivity, dateStyle: .medium,
                               timeStyle: .short))
        return L10n.detail(parts)
    }

    // MARK: - no usable account

    /// Signed out, unverified, frozen, or still restoring — and every one of them
    /// with something the user can press.
    ///
    /// `CapabilityGateView` is reused rather than reimplemented for the reason it
    /// exists: it answers all five reasons an account is unavailable with the one
    /// action that resolves each, and this pane previously answered all five with
    /// the same two sentences and no action at all. A user whose address is
    /// merely unverified was told to sign in, which they had already done.
    private func accountSection(_ gate: AccountGate) -> some View {
        // **Account, not Device Inbox.** The toolbar and the sidebar row both
        // already say Device Inbox, and this group is not the feature — it is
        // the one thing standing between the reader and it. Naming the
        // requirement is what the group's caption is for.
        //
        // The identifier is on the caption LEAF, never on the card. This branch
        // contains two buttons, and a container identifier renames every
        // control inside it — the propagation defect this pane has already lost
        // a control to twice.
        //
        // The footnote is what the feature actually does, said to somebody who
        // has not committed to it yet.
        SectionCard(title: L10n.t(.navAccount),
                    titleIdentifier: "inbox-signed-out",
                    footnote: L10n.t(.inboxExplain)) {
            // Signed out, this gate is the entire surface — the status, folder,
            // policy and results sections are not rendered at all — so Sign in
            // is the page's primary exit and is drawn as one.
            CapabilityGateView(gate: gate,
                               title: L10n.t(.inboxSignedOut),
                               body: L10n.t(.inboxSignedOutBody),
                               isWholeSurface: true,
                               onAccount: onAccount)
        }
    }

    // MARK: - status

    /// The status line, and — only where they can work — the controls beside it.
    ///
    /// `offersControls` is false in exactly one place, and it is not cosmetic.
    /// `retryNow`, `resume` and `pause` all return immediately when the controller
    /// holds no generation, so an account the receiver could not adopt would
    /// otherwise render Try again and Pause as buttons that do nothing when
    /// pressed. This app has already shipped one recovery button whose action was
    /// a `break`; the answer is not to render it.
    ///
    /// Drawn as the reference's status head — the radar, the state in words and
    /// what the feature does — because it is this destination's one summary.
    private func statusSection(offersControls: Bool) -> some View {
        VStack(alignment: .leading, spacing: Metrics.inner) {
            HStack(alignment: .center, spacing: Metrics.rowHorizontal) {
                BrandRadar(symbol: symbol, isActive: isLive)
                VStack(alignment: .leading, spacing: 2) {
                    // The status line is the one sentence the acceptance suite
                    // reads the live state from, so it carries the identifier.
                    Text(InboxStatusPresentation.text(for: inbox.state))
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(Palette.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("inbox-status")
                    Text(L10n.t(.inboxExplain))
                        .font(.callout)
                        .foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: Metrics.tight)
            }
            // **A route, not a progress bar, and it says so by claiming
            // nothing.** Every stop's `progress` is nil: the Device Inbox has no
            // per-delivery position to be part-way through, and the live state —
            // ready, working, paused, offline — is the badge directly above, in
            // words. What the rail adds is the shape of the path those words
            // describe, and it stops there.
            //
            // It used to hang the receive folder off its last stop, which put
            // "No folder chosen" — or the whole path — on screen twice, a short
            // scroll above the folder section that owns the fact and carries the
            // buttons that change it. One authoritative place per fact, and for
            // the folder that place is `folderSection`, not this.
            PathRail(stops: PathRailPresentation.deviceInbox())
            // `.answer` is deliberately absent: its controls are the Receive and
            // Decline buttons in the section below, and a button here would carry
            // the recovery's name while doing nothing when pressed.
            if offersControls,
               let recovery = InboxStatusPresentation.recovery(for: inbox.state),
               recovery != .answer {
                Button(InboxStatusPresentation.label(for: recovery)) { perform(recovery) }
                    .buttonStyle(.referencePrimary)
                    .accessibilityIdentifier("inbox-recovery")
            }
            // Every refused action except the notification one, which is
            // rendered beside the button that produced it further down: a
            // refusal three sections away from the control the user just
            // pressed reads as an unrelated fault. Stated as the error's own
            // `source` rather than as one hand-written exclusion, so a new case
            // has to declare where it belongs instead of silently landing here.
            // The status card is directly under `askSection`, which is why the
            // refused answer to a held delivery is at home in it on this
            // platform and needs its own card on the phone.
            if let error = inbox.settingsError, error.source != .notificationAccess {
                InlineMessage(.failure, InboxSettingsErrorCopy.message(error))
                    .accessibilityIdentifier("inbox-error")
            }
            if offersControls { InboxCheckControl(inbox: inbox) }
            if let progress = inbox.receiveProgress {
                InboxReceiveProgressView(progress: progress)
            }
            ForEach(inbox.interruptedDownloads, id: \.taskID) { item in
                if item.taskID != inbox.receiveProgress?.taskID {
                    Text(L10n.t(.inboxDownloadInterrupted, [item.fileNames.joined(separator: " · ")]))
                        .font(.callout)
                        .textSelection(.enabled)
                }
            }
            // Pause is offered only where it means something. A paused inbox
            // already renders Resume as its recovery action above, and pausing
            // an inbox that is Off or has no folder would be a control with no
            // effect on anything.
            if offersControls, canPause {
                Button(L10n.t(.inboxPause)) { inbox.pause() }
                    .buttonStyle(.referenceSecondary)
                    .accessibilityIdentifier("inbox-pause")
            }
            if !offersControls {
                // The one route that is genuinely open here. An account the
                // receiver refused is fixed on the Account destination — by
                // signing in again, or by leaving and returning — and saying so
                // beats a status sentence with nothing under it.
                Button(L10n.t(.gateOpenAccount)) { onAccount(.signIn) }
                    .buttonStyle(.referencePrimary)
                    .accessibilityIdentifier("inbox-open-account")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, Metrics.heroPadding)
        .padding(.bottom, 18)
        .padding(.horizontal, Metrics.heroPadding)
        .background(HeroSurface())
        // Named for what it answers — can this Mac take a delivery right now —
        // not for the feature, which the toolbar and sidebar already name.
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.t(.inboxStatusHeading))
    }

    /// Whether the radar is drawn live: the receiver is up and taking, or
    /// holding, deliveries. The words beside it carry the exact state.
    private var isLive: Bool {
        switch inbox.state {
        case .ready, .working, .asking, .saved, .savedMessage:
            return true
        case .signedOut, .loading, .disabled, .folderMissing, .paused,
             .attention, .offline, .failed:
            return false
        }
    }

    /// Pausing is meaningful exactly while the loop would otherwise be doing or
    /// waiting for work.
    private var canPause: Bool {
        switch inbox.state {
        case .ready, .working, .asking, .offline, .saved, .savedMessage, .loading:
            return true
        case .signedOut, .disabled, .folderMissing, .paused, .attention, .failed:
            return false
        }
    }

    /// The glyph in the status head's radar. The words beside it carry the
    /// state; the glyph — a warning triangle, a crossed octagon, no Wi-Fi — is
    /// the second carrier, so no state is told apart by colour alone.
    private var symbol: String {
        switch inbox.state {
        case .signedOut:      return "person.crop.circle.badge.questionmark"
        case .loading:        return "hourglass"
        case .disabled:       return "tray"
        case .folderMissing:  return "folder.badge.questionmark"
        case .ready:          return "tray.and.arrow.down"
        case .asking:         return "questionmark.circle"
        case .paused:         return "pause.circle"
        case .working:        return "arrow.down.circle"
        case .attention:      return "exclamationmark.triangle"
        case .offline:        return "wifi.slash"
        case .saved, .savedMessage: return "checkmark.circle"
        case .failed:         return "xmark.octagon"
        }
    }

    private func perform(_ recovery: InboxRecovery) {
        switch recovery {
        case .chooseFolder: chooseFolder()
        case .retry:        inbox.retryNow()
        case .resume:       inbox.resume()
        case .answer:       break   // never reached; see the guard on the caller
        }
    }

    // MARK: - banners

    /// Denied notification authorization, said truthfully.
    ///
    /// ## Why this is a section of its own and not a runtime state
    ///
    /// It renders beneath the status line rather than inside it because it is a
    /// different KIND of fact. `InboxRuntimeState` answers "can this Mac take a
    /// delivery"; the answer here is yes, unchanged — the folder still resolves,
    /// the policy still stands, the receiver still claims, decrypts and commits.
    /// What is off is the announcement. Folding this into `.attention` would put
    /// "needs attention" on the status line of an inbox that is working, which is
    /// the same untruth as `ready` over a revoked grant, aimed the other way.
    ///
    /// ## Why the second sentence is not optional
    ///
    /// The observed defect was silence: a denied Mac dropped the banner and said
    /// nothing anywhere. The obvious repair — a warning — creates the opposite
    /// failure, because a user reading "notifications are off" in the Device Inbox
    /// pane reasonably concludes the Device Inbox is not working and stops relying
    /// on it. So the explanation states that receiving and saving are unaffected,
    /// and it is asserted at runtime rather than left to whoever edits the copy.
    ///
    /// ## Why it only appears while signed in
    ///
    /// It is rendered from inside the `.surface` branch. Nothing can be delivered
    /// to a signed-out Mac, so there is no banner to miss and no reason to put a
    /// system-permission warning in front of someone who has not yet chosen to use
    /// the feature at all.
    @ViewBuilder
    private var notificationSection: some View {
        if let notice = InboxNotificationPermissionPresentation
            .notice(for: inbox.notificationPermission) {
            SectionCard(title: L10n.t(.inboxNotificationsHeading)) {
                InlineMessage(.warning, notice.title)
                    .accessibilityIdentifier("inbox-banners-blocked")
                caption(notice.explanation)
                // Not a `.link`: this is the recovery for a stated problem, and
                // it matches the recovery button the status head renders for
                // every other actionable state in this pane.
                Button(notice.actionLabel) { inbox.openNotificationSettings() }
                    .buttonStyle(.referenceSecondary)
                    .accessibilityIdentifier("inbox-open-notification-settings")
                // The button's own refusal, beside the button. Reached when the
                // platform will not open its settings at all, which is the one
                // way this recovery can fail — and failing silently here would
                // reproduce the defect this section was added to remove.
                if inbox.settingsError == .notificationSettingsUnavailable {
                    InlineMessage(.failure, InboxSettingsErrorCopy
                        .message(.notificationSettingsUnavailable))
                        .accessibilityIdentifier("inbox-notification-settings-error")
                }
            }
        }
    }

    // MARK: - the held questions

    @ViewBuilder
    private var askSection: some View {
        if !inbox.asking.isEmpty {
            SectionCard(title: L10n.t(.inboxAskHeading),
                        titleIdentifier: "inbox-ask",
                        footnote: L10n.t(.inboxAskExplain),
                        rows: true) {
                CardRows {
                    // One row per held delivery, each answered on its own. A single
                    // "Accept all" would answer for deliveries the user has not seen
                    // arrive, which is the same mistake as auto-accepting.
                    // Keyed by each held delivery's own id, so answering one cannot
                    // hand its row to the next.
                    CardRowList(inbox.asking) { item in
                        let index = inbox.asking.map(\.id).firstIndex(of: item.id) ?? 0
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                // The encrypted manifest is deliberately unavailable
                                // before acceptance. Number + ciphertext size still
                                // makes multiple pending choices visibly distinct.
                                Text(verbatim: "\(index + 1). \(L10n.plural(.inboxWaitingDeliveries, 1))")
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(Palette.text)
                                Text(askDetails(item))
                                    .font(.subheadline)
                                    .foregroundStyle(Palette.textTertiary)
                            }
                            Spacer(minLength: Metrics.tight)
                            Button(L10n.t(.inboxAskAccept)) {
                                inbox.respond(toAsk: item.id, accept: true)
                            }
                            .buttonStyle(.referencePrimary)
                            .accessibilityIdentifier("inbox-ask-accept-\(index)")
                            Button(L10n.t(.inboxAskDecline), role: .destructive) {
                                inbox.respond(toAsk: item.id, accept: false)
                            }
                            .buttonStyle(.referenceSecondary)
                            .accessibilityIdentifier("inbox-ask-decline-\(index)")
                        }
                        .padding(.vertical, Metrics.rowVertical)
                        .padding(.horizontal, Metrics.rowHorizontal)
                        .frame(maxWidth: .infinity, minHeight: Metrics.rowMinHeight, alignment: .leading)
                    }
                }
            }
        }
    }

    private func askDetails(_ item: InboxAskItem) -> String {
        var details = [L10n.bytes(item.ciphertextBytes)]
        if item.expiresAt > 0 {
            let date = L10n.date(Date(timeIntervalSince1970: TimeInterval(item.expiresAt)),
                                 dateStyle: .medium, timeStyle: .short)
            details.append(L10n.t(.commonExpires, [date]))
        }
        return L10n.detail(details)
    }

    // MARK: - the folder grant

    private var folderSection: some View {
        SectionCard(title: L10n.t(.inboxFolderHeading),
                    footnote: L10n.t(.inboxFolderExplain)) {
            HStack(spacing: 10) {
                GlyphChip(symbol: "folder")
                Text(InboxFolderPresentation.description(inbox.folder))
                    .font(.body)
                    .foregroundStyle(Palette.text)
                    .accessibilityIdentifier("inbox-folder")
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Metrics.tight)
                Button(L10n.t(inbox.folder.isChosen ? .inboxChangeFolder : .inboxChooseFolder)) {
                    chooseFolder()
                }
                .buttonStyle(.referenceSecondary)
                .accessibilityIdentifier("inbox-choose-folder")
            }
            if inbox.folder.isChosen {
                // Destructive, and it says so: removing the grant also switches
                // receiving off, because a stored "yes" with nowhere to write is
                // a decision waiting to be applied to whatever folder is chosen
                // next.
                Button(L10n.t(.inboxRemoveFolder), role: .destructive) { inbox.removeFolder() }
                    .buttonStyle(.referenceSecondary)
                    .accessibilityIdentifier("inbox-remove-folder")
            }
        }
    }

    /// The system folder picker.
    ///
    /// `canChooseFiles = false` because a grant on a file is not a place to
    /// receive into, and `canCreateDirectories` because "somewhere new, just for
    /// this" is the most common honest answer to where deliveries should land.
    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.message = L10n.t(.inboxPickerMessage)
        panel.prompt = L10n.t(.inboxPickerPrompt)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        inbox.chooseFolder(url)
    }

    // MARK: - the policy

    private var policySection: some View {
        // The group's own marker is on its caption, matching the Ask group: a
        // caption `Text` is a leaf, so it names the group without reaching into
        // the controls inside it.
        SectionCard(title: L10n.t(.inboxPolicyHeading),
                    titleIdentifier: "inbox-policy",
                    footnote: L10n.t(.inboxPolicyExplain)) {
            // Bound through the controller rather than to stored state directly:
            // the setter REFUSES `ask` and `auto` without a folder, and a picker
            // bound to the raw value would show an answer the store never took.
            Picker(L10n.t(.inboxPolicyHeading), selection: Binding(
                get: { inbox.policy },
                set: { inbox.setPolicy($0) }
            )) {
                ForEach(InboxAutoAccept.allCases, id: \.self) { policy in
                    // On the LEAVES, the rule this file has now learned three
                    // ways. The result row and the Ask section learned it as
                    // propagation: an identifier on a container SwiftUI merges
                    // into one element renames the controls inside it. A `Picker`
                    // fails the opposite way and is worth naming separately,
                    // because the symptom looks like success. It builds a real
                    // AXRadioGroup with real children, and the identifier lands on
                    // the GROUP and stops there — measured on macOS 26.6,
                    // `inbox-policy` matched exactly one element while all three
                    // radio buttons carried an empty identifier.
                    //
                    // So the container read as correct in every check anyone
                    // wrote, and no choice inside it could be named at all: the
                    // only handle on one was its displayed English copy. The one
                    // assertion the suite could make was "the group exists",
                    // which is equally true of a picker nobody can operate.
                    //
                    // These three identifiers are what let a person or a tool say
                    // WHICH choice, and the distance between two of them is the
                    // distance between holding a delivery and writing it to disk
                    // unattended.
                    Text(InboxPolicyPresentation.label(for: policy))
                        .tag(policy)
                        .accessibilityIdentifier("inbox-policy-\(policy.rawValue)")
                }
            }
            // A radio group: one visible row per choice, which is what the
            // grouped list's inline style drew, and the platform's own control
            // for one answer out of three.
            .pickerStyle(.radioGroup)
            // The label is kept and hidden, not removed. The enclosing group's
            // caption says *Receiving* two lines above, so an inline picker
            // repeating its own title printed the same word twice with nothing
            // between them; a picker built with no label at all would read as
            // "radio group" and nothing else to VoiceOver, which is the opposite
            // mistake. `labelsHidden()` drops the glyphs and keeps the name.
            .labelsHidden()
        }
    }

    // MARK: - what actually arrived

    /// **What arrived, named — and one way to go and look at it.**
    ///
    /// ## Why the rows changed
    ///
    /// Each row rendered a count: "1 file saved · 12 KB · 9 Aug 2026 at 14:05".
    /// Three deliveries therefore produced three rows a reader could not tell
    /// apart, and the only way to learn what any of them was was to leave the
    /// app. The reasoning behind the count was a real one — a file name is the
    /// user's own content — but it is the rule for a NOTIFICATION, which macOS
    /// draws on a locked screen unasked. This is a list somebody opened on their
    /// own Mac to find out what they received. `InboxReceiptPresentation` now
    /// names the files here and still names nothing in the banner.
    ///
    /// ## Why there is one Finder button and not one per row
    ///
    /// Every row also carried its own *Show in Finder*, so the section was a
    /// column of identical controls next to a column of identical text. They all
    /// open the same place — deliveries land in the one folder the user granted —
    /// so the action belongs to the section, and it is rendered in the header
    /// where a section-wide action is looked for. `InboxSurfaceGuardTests` counts
    /// it, because "one" is the requirement rather than "at least one".
    private var resultsSection: some View {
        SectionCard(title: L10n.t(.inboxResultsHeading)) {
            if inbox.results.isEmpty {
                Text(L10n.t(.inboxResultsEmpty))
                    .foregroundStyle(Palette.textSecondary)
                    .accessibilityIdentifier("inbox-results-empty")
            } else {
                ForEach(inbox.results) { receipt in
                    // A leaf, and the whole row. There is no control inside it
                    // any more, so there is nothing left for an identifier on a
                    // container to rename — the propagation defect this pane has
                    // lost two controls to is gone by construction here rather
                    // than avoided by arrangement.
                    Text(InboxReceiptPresentation.summary(receipt))
                        .foregroundStyle(Palette.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("inbox-result")
                }
            }
        } accessory: {
            // Rendered only where it can work. Without a folder grant there
            // is nowhere to open, and `revealReceiveFolder` correctly does
            // nothing — which is the button whose action is a `break` that
            // this app has already shipped once and does not render again.
            if inbox.folder.isChosen {
                Button(L10n.t(.inboxRevealFolder)) { inbox.revealReceiveFolder() }
                    .buttonStyle(.referenceSecondary)
                    .accessibilityLabel(
                        InboxReceiptPresentation.revealFolderLabel(inbox.folder))
                    .accessibilityIdentifier("inbox-reveal-folder")
            }
        }
    }

    // MARK: - what arrived that was not a file

    /// **Received messages, shown as messages — the surface `inbox.text.v1` is
    /// a claim about.**
    ///
    /// ## Why this section had to exist before the capability could be announced
    ///
    /// The token means "this receiver presents a text delivery AS text", and a
    /// sender reads it to decide whether offering a text send to this Mac would
    /// be honest. Until this section existed, everything below it was true — a
    /// message was decoded, committed whole to a protected per-account store and
    /// never written into the receive folder — and the user still had no way to
    /// read one. The status line said *Message received*; the Recently received
    /// row said *Message received*; the banner said *Message received*; and the
    /// message itself was on the disk with nothing to open it. That is the
    /// state the announcement was rejected for, and this is the repair.
    ///
    /// ## What a row shows, and what it deliberately does not
    ///
    /// The time it arrived, the message in full, and Copy. No sender, no length,
    /// no truncation and no preview — the body is `InboxMessage.text` rendered
    /// unchanged, because a person opening this pane is here to read it. That is
    /// the opposite rule from `InboxNotifier`, which macOS draws on a locked
    /// screen unasked and which is therefore not allowed to name anything; both
    /// rules hold at once because they describe different rooms.
    ///
    /// ## Why Copy, and why it is the exact bytes
    ///
    /// A message that arrives on a Mac is almost always on its way somewhere
    /// else — a terminal, a form, a door code typed into a keypad. Selection
    /// alone would leave a body of several thousand characters to be dragged
    /// through. `copyReceivedMessage` writes `message.text` and nothing else:
    /// not a summary, not a trimmed copy, not the row's rendering of it.
    ///
    /// ## Why it is rendered only when it has something to say
    ///
    /// Like `askSection` above, and unlike `resultsSection`, which has an empty
    /// state because a Mac that has received no files still wants to know where
    /// they would land. A Mac that has never been sent a message has nothing to
    /// explain, and an empty section here would advertise a feature to somebody
    /// who cannot act on it.
    @ViewBuilder
    private var messagesSection: some View {
        if !inbox.messages.isEmpty {
            SectionCard(title: InboxMessagePresentation.heading(),
                        titleIdentifier: "inbox-messages",
                        footnote: InboxMessagePresentation.explanation()) {
                // Newest first, from the store's own order — see
                // `InboxMessageStore.all()`, which breaks a same-second tie so
                // this list cannot reshuffle under the reader between two
                // redraws.
                ForEach(Array(InboxMessagePresentation.shown(inbox.messages).enumerated()),
                        id: \.element.id) { index, message in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(InboxMessagePresentation.receivedAt(message))
                                .font(.subheadline)
                                .foregroundStyle(Palette.textTertiary)
                                .accessibilityIdentifier("inbox-message-received-\(index)")
                            Spacer()
                            // On the LEAF, and named per row: this is the one
                            // section in the pane with a column of identical
                            // controls, which is the arrangement the propagation
                            // defect at the top of this file bites hardest.
                            Button(L10n.t(copiedMessageID == message.id
                                          ? .commonCopied : .commonCopy)) {
                                copyReceivedMessage(message.text)
                                copiedMessageID = message.id
                            }
                            .buttonStyle(.referenceSecondary)
                            .accessibilityLabel(InboxMessagePresentation.copyActionLabel(
                                copied: copiedMessageID == message.id))
                            .accessibilityIdentifier("inbox-message-copy-\(index)")
                        }
                        // The message, whole. `fixedSize` because a text row
                        // otherwise truncates it to one line, which would put
                        // this pane back where it started: a message on the disk
                        // the user cannot read.
                        Text(message.text)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("inbox-message-\(index)")
                    }
                }
                // Counted, never dropped. Nothing here deletes a message, so a
                // section that stopped at its bound in silence would be the one
                // thing that could make one look deleted.
                if let more = InboxMessagePresentation.more(inbox.messages) {
                    caption(more)
                        .accessibilityIdentifier("inbox-messages-more")
                }
            }
        }
    }

    // MARK: - residency

    /// The same complete residency control the settings pane offers, and the
    /// same component rather than a second rendering of it.
    ///
    /// This used to be a bare `Toggle` greyed out on one state with nothing
    /// beside it — the dead switch the settings pane had already learned to
    /// explain, kept alive by being written twice. Whatever `LoginItemSetting`
    /// shows for a state, both surfaces now show.
    private var residencySection: some View {
        SectionCard(title: L10n.t(.settingsStartupHeading)) {
            LoginItemSetting()
            // Said outright, because the checkbox invites exactly the wrong
            // inference: it decides whether Relayium is RUNNING after a login,
            // which is a different claim from whether the inbox is ready now.
            // The status line above is the one that answers that.
            caption(L10n.t(.inboxLoginNote))
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(Palette.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// One clipboard write, of exactly what was received.
///
/// A free function beside the view for the reason the transfer pane's is one: it
/// is two AppKit calls, and a shared helper in `RelayiumAppKit` would put
/// `NSPasteboard` in a module that renders nothing.
///
/// It takes the STRING and not the message, which is the same refusal the
/// notification-settings seam makes by taking nothing at all: there is no
/// parameter here through which a task id, a receipt or a path could reach the
/// pasteboard, and the one call site passes `message.text` and nothing else.
///
/// Internal rather than file-private because the conversation page copies a
/// received message too, and one clipboard helper is what keeps the two rows
/// from differing about what "copy" writes.
@MainActor
func copyReceivedMessage(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

/// Both the overview and a device conversation use the same receive loop and
/// feedback. Checking never cancels an in-flight download or claims in parallel.
struct InboxCheckControl: View {
    @ObservedObject var inbox: InboxController
    var showsStatus = false

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.tight) {
            HStack(spacing: Metrics.tight) {
                if showsStatus {
                    if case .ready = inbox.state {
                        Circle().fill(Palette.good).frame(width: 7, height: 7)
                            .accessibilityHidden(true)
                    }
                    Text(L10n.detail([L10n.t(.pathThisMac), InboxStatusPresentation.text(for: inbox.state)]))
                        .font(.callout)
                        .foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("inbox-detail-receive-status")
                    Spacer(minLength: 0)
                }
                if inbox.canCheckNow {
                    Button(InboxManualCheckPresentation.label(isChecking: inbox.manualCheck == .checking)) {
                        inbox.checkNow()
                    }
                    .buttonStyle(.referenceSecondary)
                    .fixedSize()
                    .disabled(inbox.manualCheck == .checking)
                    .accessibilityIdentifier("inbox-check-now")
                }
            }
            if let answer = InboxManualCheckPresentation.feedback(for: inbox.manualCheck) {
                InlineMessage(inbox.manualCheck == .failed ? .warning : .info, answer)
                    .accessibilityIdentifier("inbox-check-result")
            }
        }
    }
}

/// File identities stay on the private Inbox surface, never the menu-bar status
/// or logs. Even 100% downloaded remains Receiving/Verifying until commit.
struct InboxReceiveProgressView: View {
    let progress: InboxReceiveProgress
    var compact = false

    private var phaseLabel: L10nKey {
        switch progress.phase {
        case .receiving: return .inboxStatusWorking
        case .reconnecting: return .inboxReceiveReconnecting
        case .verifying: return .sendStateVerifying
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? Metrics.hairline : Metrics.tight) {
            // The conversation header already identifies the receiving Mac.
            if !compact || progress.phase != .receiving {
                Text(L10n.t(phaseLabel))
                    .font(.callout.weight(.semibold))
            }
            let names = Text(progress.fileNames.prefix(3).joined(separator: " · "))
                .font(.callout)
                .lineLimit(3)
                .textSelection(.enabled)
                .accessibilityIdentifier("inbox-receive-files")
            let bytes = Text(L10n.t(.inboxReceiveBytes, [
                L10n.bytes(progress.receivedBytes), L10n.bytes(progress.totalBytes)
            ]))
                .font(.subheadline)
                .accessibilityIdentifier("inbox-receive-bytes")
            if compact {
                HStack {
                    names
                    Spacer(minLength: 0)
                    bytes.fixedSize()
                }
            } else {
                names
            }
            ProgressView(value: Double(progress.receivedBytes),
                         total: Double(max(progress.totalBytes, 1)))
                .accessibilityLabel(L10n.t(.inboxStatusWorking))
            if !compact { bytes }
            if progress.phase == .receiving {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    if context.date.timeIntervalSince(progress.updatedAt) >= 10 {
                        Text(L10n.t(.inboxReceiveNoProgress, [L10n.number(Int(context.date.timeIntervalSince(progress.updatedAt)))]))
                            .font(.subheadline)
                            .foregroundStyle(Palette.textSecondary)
                            .accessibilityIdentifier("inbox-receive-waiting")
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("inbox-receive-progress")
    }
}

/// This list never holds a second selection or sends anything. Its selected
/// row always follows the same model as the active conversation.
private struct ConversationSidebar: View {
    let peers: [InboxConversationPeer]
    let current: String
    let historyName: (InboxConversation) -> String
    let open: (String) -> Void
    let requestDeletion: (InboxConversation) -> Void
    @EnvironmentObject private var inbox: InboxController
    @EnvironmentObject private var library: InboxLibrary
    @EnvironmentObject private var deliveries: InboxSendModel
    @EnvironmentObject private var actions: InboxActions
    @State private var query = ""
    @State private var dropFailure = false

    private func name(_ peer: InboxConversationPeer) -> String {
        if let conversation = peer.conversation { return historyName(conversation) }
        return peer.candidate.map { deliveries.recipientLabel($0) } ?? ""
    }

    var body: some View {
        let matches = library.ordered(peers).filter { $0.matches(query, name: name($0)) }
        let counts = Dictionary(grouping: peers) { name($0).lowercased() }.mapValues(\.count)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L10n.t(.sendMyDevicesHeading)).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { actions.present(.storage, using: deliveries) } label: {
                    Label(L10n.t(.inboxStorageUsage), systemImage: "internaldrive")
                }.buttonStyle(.borderless).labelStyle(.iconOnly).help(L10n.t(.inboxStorageUsage))
                Button {
                    actions.present(.browse(.favorites, nil), using: deliveries)
                } label: { Label(L10n.t(.inboxFavorites), systemImage: "star") }
                    .buttonStyle(.borderless).labelStyle(.iconOnly).help(L10n.t(.inboxFavorites))
                    .accessibilityIdentifier("inbox-favorites")
            }
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass").accessibilityHidden(true)
                TextField(L10n.t(.inboxFindDevice), text: $query)
                    .textFieldStyle(.plain)
                    .accessibilityIdentifier("inbox-peer-search")
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.t(.commonClear))
                }
            }
            .foregroundStyle(Palette.textSecondary)
            .padding(7)
            .background(Palette.field, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.hairline))
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 4) {
                        if matches.isEmpty {
                            Text(L10n.t(.inboxNoDeviceMatches)).foregroundStyle(Palette.textSecondary)
                                .padding(.top, 12)
                        }
                        ForEach(matches) { peer in
                            ConversationShortcut(peer: peer, name: name(peer), selected: peer.id == current,
                                                 duplicate: (counts[name(peer).lowercased()] ?? 0) > 1,
                                                 activity: peer.conversation?.entries.first.flatMap { deliveries.activity(for: $0) },
                                                 draft: deliveries.draftIndicator(for: peer.id)) {
                                query = ""
                                library.remind(peer.id, false)
                                if peer.id != current { open(peer.id) }
                            }
                            .modifier(InboxPeerDrop(peer: peer, failure: $dropFailure))
                            .contextMenu {
                                if peer.id != InboxConversationStore.legacySenderID {
                                    Button {
                                        if library === deliveries.library {
                                            actions.present(.note(peer.id, name(peer)), using: deliveries)
                                        }
                                    } label: {
                                        Label(L10n.t(.inboxDeviceNoteEdit), systemImage: "pencil")
                                    }
                                }
                                let pinned = library.pinned(peer.id)
                                Button {
                                    if library === deliveries.library { library.togglePin(peer.id) }
                                } label: {
                                    Label(L10n.t(pinned ? .inboxUnpin : .inboxPin),
                                          systemImage: pinned ? "pin.slash" : "pin")
                                }
                                if let conversation = peer.conversation, !conversation.entries.isEmpty {
                                    let unread = library.reminder(peer.id) || conversation.unreadCount > 0
                                    Button(L10n.t(unread ? .inboxRead : .inboxUnread)) {
                                        guard library === deliveries.library, library.account == inbox.activeAccountID else { return }
                                        library.remind(peer.id, !unread)
                                        if unread {
                                            inbox.markConversationRead(peer.id, observedEntryIDs: conversation.entryIDs)
                                        }
                                    }
                                    Button(L10n.t(.inboxFind)) {
                                        if library === deliveries.library {
                                            actions.present(.browse(.search, peer.id), using: deliveries)
                                        }
                                    }
                                    Button(L10n.t(.inboxFiles)) {
                                        if library === deliveries.library {
                                            actions.present(.browse(.files, peer.id), using: deliveries)
                                        }
                                    }
                                    if conversation.hasReceivedFiles {
                                        Button(L10n.t(.inboxRevealFolder)) { [account = inbox.activeAccountID] in
                                            guard let account, account == inbox.activeAccountID else { return }
                                            actions.reveal(conversation, inbox: inbox, account: account)
                                        }
                                        Divider()
                                    }
                                    Button(L10n.t(.inboxConversationDelete), role: .destructive) {
                                        requestDeletion(conversation)
                                    }
                                    .accessibilityIdentifier("inbox-peer-delete")
                                }
                            }
                            .id(peer.id)
                        }
                    }
                }
                .onAppear { proxy.scrollTo(current, anchor: .center) }
                .onChange(of: current) { id in proxy.scrollTo(id, anchor: .center) }
            }
        }
        .alert(L10n.t(.dropRefusedUnreadable), isPresented: $dropFailure) {
            Button(L10n.t(.commonDone)) {}
        }
        .padding(.horizontal, 10)
        .padding(.top, 14)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Palette.cardBackground)
    }
}

private struct ConversationShortcut: View {
    let peer: InboxConversationPeer
    let name: String
    let selected: Bool
    let duplicate: Bool
    let activity: InboxSendActivity?
    @ObservedObject var draft: InboxDraftIndicator
    let open: () -> Void
    @EnvironmentObject private var inbox: InboxController
    @EnvironmentObject private var library: InboxLibrary
    @State private var hovering = false
    @State private var preview = ""

    private var lastSeen: String? {
        guard let device = peer.candidate, device.lastHeartbeatAt > 0 else { return nil }
        let date = Date(timeIntervalSince1970: TimeInterval(device.lastHeartbeatAt))
        return L10n.t(.inboxDeviceSeen, [L10n.date(date,
            dateStyle: Calendar.current.isDateInToday(date) ? .none : .short, timeStyle: .short)])
    }

    private var symbol: String {
        switch peer.candidate?.kind {
        case "mac": return "laptopcomputer"
        case "cli": return "terminal"
        case "app": return "iphone"
        default: return "laptopcomputer.and.iphone"
        }
    }

    var body: some View {
        let entry = peer.conversation?.entries.first
        let unread = peer.conversation?.unreadCount ?? 0
        Button(action: open) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.title3.weight(.medium))
                    .foregroundStyle(selected ? Palette.actionLabel : Palette.textSecondary)
                    .frame(width: 30, height: 30)
                    .background(selected ? Palette.cardBackground : Palette.chip, in: Circle())
                    .overlay(alignment: .topTrailing) {
                        if library.pinned(peer.id) {
                            Image(systemName: "pin.fill").font(.caption2).foregroundStyle(Palette.actionLabel)
                        }
                    }
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        Text(name).font(.callout.weight(selected || unread > 0 ? .semibold : .medium))
                            .lineLimit(1).minimumScaleFactor(0.85).truncationMode(.middle)
                            .foregroundStyle(Palette.text)
                        Spacer(minLength: 0)
                        if duplicate {
                            Text(String(peer.id.suffix(6))).font(.caption.monospaced()).fixedSize()
                        }
                        if unread == 0 && library.reminder(peer.id) {
                            Circle().fill(Palette.actionLabel).frame(width: 8, height: 8)
                                .accessibilityLabel(L10n.t(.inboxUnread))
                        }
                        if unread > 0 {
                            Text(L10n.number(unread))
                                .font(.caption2.bold()).foregroundStyle(Color.white)
                                .padding(.horizontal, 5).frame(minHeight: 16)
                                .background(Palette.action, in: Capsule())
                                .accessibilityLabel(L10n.t(.inboxConversationUnread, [L10n.number(unread)]))
                        }
                    }
                    HStack(spacing: 4) {
                        if draft.present {
                            Text(L10n.t(.inboxDraftBadge))
                                .font(.caption.bold()).fixedSize().foregroundStyle(Palette.actionLabel)
                                .accessibilityIdentifier("inbox-draft-badge")
                        }
                        if entry != nil {
                            Text(preview).lineLimit(1).font(.caption).foregroundStyle(Palette.textSecondary)
                        } else if let device = peer.candidate {
                            Text(InboxSendPresentation.detail(for: device))
                                .font(.caption).foregroundStyle(Palette.textSecondary).lineLimit(2)
                        }
                    }
                    if entry == nil, let lastSeen {
                        Text(lastSeen)
                            .font(.caption2).foregroundStyle(Palette.textTertiary).lineLimit(1)
                    }
                    if let entry {
                        HStack(spacing: 4) {
                            Image(systemName: InboxTimelinePresentation.stateSymbol(of: entry) ?? "tray.and.arrow.down")
                            Text(activity.map { InboxSendPresentation.status(for: $0) } ?? InboxTimelinePresentation.state(of: entry) ?? L10n.t(.textReceived))
                                .lineLimit(1)
                            Text(L10n.date(entry.at, dateStyle: Calendar.current.isDateInToday(entry.at) ? .none : .short,
                                       timeStyle: .short)).fixedSize()
                        }.font(.caption2).foregroundStyle(Palette.textTertiary).lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
            .background(selected ? Palette.actionSurface : (hovering ? Palette.rowHover : Color.clear),
                        in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help([name, peer.candidate.map { InboxSendPresentation.detail(for: $0) }, lastSeen]
            .compactMap { $0 }.joined(separator: "\n"))
        .accessibilityHint(lastSeen ?? "")
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("inbox-switch.\(peer.id)")
        .task(id: entry?.id) {
            guard let entry else { preview = ""; return }
            if entry.kind == .files {
                preview = InboxTimelinePresentation.fileNames(of: entry)
            } else {
                let message = entry.direction == .received ? inbox.message(for: entry) : inbox.sentMessage(for: entry)
                preview = message.map { String($0.text.prefix(84)).replacingOccurrences(of: "\n", with: " ") }
                    ?? L10n.t(.sendMessageLabel)
            }
        }
    }
}
