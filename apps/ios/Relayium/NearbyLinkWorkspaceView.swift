import SwiftUI
import UniformTypeIdentifiers
import RelayiumAppKit
import RelayiumKit

/// **The Nearby tab once it holds a real `link/1`**: one connection, verified
/// once, carrying a conversation and as many file or folder batches as the user
/// wants — in either direction, at the same time.
///
/// ## What it replaces on this platform
///
/// iOS Nearby shipped with the legacy wire's shape: pick Files or Text, stage a
/// batch, connect, and get a session that can do exactly the one thing you chose
/// before you had a peer. For a peer that announced exact `link/1` none of that
/// is true any more, so none of it is on screen: no lane, no picker, no mode,
/// and no reason to disconnect between two sends.
///
/// ## Why it is written rather than ported
///
/// macOS has `TransferLinkPane` and this view is deliberately not a copy of it.
/// That pane answers macOS's questions — a `TextEditor` bounded to fit a 560pt
/// window, ⌘Return to send while Return inserts a newline, two `NSOpenPanel`
/// verbs because a panel has to be told whether it is opening files or folders,
/// `.bordered` buttons side by side in an `HStack`. Every one of those is the
/// wrong answer here:
///
///  - **One file verb, not two.** iOS's document browser offers folders inside
///    the same sheet, so `[.item, .folder]` on a single `fileImporter` is one
///    tap where macOS needs the user to have chosen the right verb first.
///  - **A `TextField(axis: .vertical)` growing 2…6 lines**, matching
///    `DirectTextSessionView`'s composer exactly, because a person who has used
///    one message surface in this app should not meet a second one.
///  - **Full-width `.controlSize(.large)` buttons stacked**, not a row: at the
///    largest Dynamic Type sizes an `HStack` of two buttons truncates both, and
///    44pt is a floor a finger has.
///  - **One `ScrollView`, the tab's own.** Everything here is `LazyVStack`
///    inside it; a nested scroller on a phone is a region the user cannot
///    reliably scroll past. The single exception is `PendingFileList` inside a
///    transfer row, and it is an exception because the thing it bounds is worse:
///    a folder batch's manifest listed in full pushes the Accept it exists to
///    inform off the bottom of the page. `NearbyView` already draws that same
///    component in the same scroll view.
///
/// What the two DO share is the model: `LinkWorkspaceModel` makes every
/// decision. The words come from `LinkEndingCopy`/`LinkBatchCopy` in that same
/// module rather than from a switch written here, so a tenth ending or a seventh
/// batch state has one place on this platform to be answered. `TransferLinkPane`
/// still carries its own copy of those switches; converging it is a macOS edit
/// and is recorded as the follow-up rather than taken in an iOS batch.
///
/// ## The order on screen, and why
///
/// 1. **Who, and the verification.** While the digits are unanswered nothing
///    that could send is drawn — not the composer, not the file verb, not an
///    inbound Accept. The model refuses all of them (`acceptsWork`), and a
///    control whose press would be swallowed is the shape this app forbids.
/// 2. **The conversation, then the composer.** Reading order: the messages are
///    what you came back to, and the field is under them where the keyboard
///    will be.
/// 3. **The files**, inbound and outbound in one list, because the lane numbers
///    them in one space.
/// 4. **The exit**, which is the only thing on screen that ends the link.
struct NearbyLinkWorkspaceView: View {
    @ObservedObject var link: LinkWorkspaceModel
    /// The picker for sends made INSIDE the workspace, and a second selection
    /// owner on purpose — see `RelayiumApp`. It is app-scoped, so the security
    /// scopes it starts are balanced by `SecurityScopedAccess` rather than by
    /// this view's lifetime, which `TabView` decides.
    @ObservedObject var selection: DirectSendSelection

    // The text being composed is `link.draft`, owned by the model that owns
    // the link: `TabView` tears this view down when the user switches tabs
    // while the link lives on, and a view-local draft died with it. The model
    // also clears it when a new attempt begins, so text written for one peer
    // can never be sitting in the next peer's composer.
    //
    // `composerText` is only the FIELD's editing buffer, never a second holder:
    // seeded from `link.draft`, every edit mirrored into it at once WITHOUT
    // publishing (`mirrorComposerDraft`), and re-seeded whenever the model
    // replaces the draft (`draftReplacement`). Neither a `$link.draft` binding
    // nor a publishing mirror: the app root observes this model, so either one
    // re-rendered the whole shell on every keystroke, and on iOS 18 that
    // scrambled what was typed — see `LinkWorkspaceModel.mirrorComposerDraft`.
    // Everything this view derives from the draft reads `composerText`.
    @State private var composerText: String
    @FocusState private var composerFocused: Bool
    @State private var confirmingDone = false
    @State private var isChoosingFiles = false
    @State private var actionError: String?
    /// The one question this view asks before tearing anything down. Leave and
    /// Done both destroy text that exists nowhere else — the transcript is never
    /// stored — so neither may do it on a single tap.
    @State private var confirmingLocalTextDiscard = false

    init(link: LinkWorkspaceModel, selection: DirectSendSelection) {
        self.link = link
        self.selection = selection
        // A view rebuilt by a tab switch opens on the draft the model kept.
        _composerText = State(initialValue: link.draft)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.section) {
            header
            if let message = link.actionError ?? actionError {
                failureLine(message)
            }
            switch link.connection {
            case .idle, .watching:
                // Neither is a session, and `hasSession` is false for both, so
                // this view is not on screen for either. Named rather than
                // defaulted: a new case has to state its answer here.
                //
                // `watching` is additionally unreachable on this platform —
                // iOS composes no pairing-code link at all.
                EmptyView()
            case .requesting:
                ProgressView { Text(L10n.t(.linkRequesting)) }
            case .establishing:
                ProgressView { Text(L10n.t(.linkConnecting)) }
            case .open:
                liveSurface
            case let .ended(reason):
                ended(reason)
            }
            exit
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // `[.item, .folder]`, one sheet: a folder is choosable here and its
        // contents are expanded inside the security scope `DirectSendSelection`
        // starts before anything enumerates them.
        .fileImporter(isPresented: $isChoosingFiles,
                      allowedContentTypes: [.item, .folder],
                      allowsMultipleSelection: true) { result in
            sendChosen(result)
        }
        // **Debug acceptance only.** `UITestMode.linkFixtureSelection` answers
        // nil in Release and without its launch argument; with it, the open
        // link receives the fixture ONCE, through the same `sendChosen` the
        // importer above calls — only the system browser is replaced. Keyed on
        // `acceptsWork` so it runs when the link is open and past any
        // verification, and on appearance if it already was.
        .task(id: link.acceptsWork) {
            guard link.acceptsWork, let fixture = UITestMode.linkFixtureSelection() else { return }
            sendChosen(fixture)
        }
        // A draft the lane never took comes back to the field rather than
        // vanishing. `task(id:)` rather than `onChange`, because the hand-back
        // can happen while this view is being rebuilt by the very state change
        // that caused it. The model refuses to overwrite live text, so the
        // second task retries whenever the composer becomes free — the rule
        // macOS's `TransferLinkPane` follows.
        .task(id: link.returnedDraft) { link.restoreReturnedDraft() }
        .task(id: composerIsFree) { if composerIsFree { link.restoreReturnedDraft() } }
        // The field's buffer and the model's draft, kept one: every edit goes
        // to the model, and only the model's own replacements come back.
        .onChange(of: composerText) { text in
            link.mirrorComposerDraft(text)
        }
        .onChange(of: link.draftReplacement) { _ in
            if composerText != link.draft { composerText = link.draft }
        }
    }

    // MARK: - who

    @ViewBuilder
    private var header: some View {
        VStack(alignment: .leading, spacing: Metrics.hairline) {
            Text(L10n.t(.linkOpenWith, [L10n.token(link.peerLabel ?? "")]))
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
            // The same disclaimer the legacy session header carries: a peer's
            // name is peer-supplied and is never identity.
            Text(L10n.t(.nearbySessionPeerDisclaimer))
                .font(.footnote)
                .foregroundStyle(Palette.supportingLabel)
                .fixedSize(horizontal: false, vertical: true)
            if link.connection.isOpen && !link.isVerificationPending {
                Text(L10n.t(.linkOneConnectionNote))
                    .font(.footnote)
                    .foregroundStyle(Palette.supportingLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if link.relayExpiringSoon {
                // Unreachable today: a code-less link is built from STUN-only
                // servers, so it allocates no relay and has no credential
                // lifetime. Rendered anyway rather than asserted away — the
                // model owns the fact, and a surface that silently dropped it
                // would be the one place a future relayed iOS link went quiet.
                InlineMessage(.warning, L10n.t(.linkRelayExpiringSoon))
            }
            if link.signalingLost {
                // Both halves in one sentence: this connection is fine, and it
                // cannot be recovered if it stops being fine. The iOS wording,
                // because the shipped one names a Mac.
                InlineMessage(.warning, LinkEndingCopy.signalingLost)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - the live link

    @ViewBuilder
    private var liveSurface: some View {
        if let sas = link.sasToCompare {
            verification(sas)
        } else {
            // The phone may have a keyboard and a full transcript on screen.
            // Never wait for a lazy history row to appear before offering consent.
            if let files = link.fileModel {
                LinkTransfersSection(link: link, files: files, offersOnly: true) {
                    composerFocused = false
                }
            }
            conversation
            fileSend
            transfers
        }
    }

    /// The ONE verification boundary for the whole link, and it says so.
    ///
    /// Every later message and every later batch crosses it without asking
    /// again — which is the claim the copy makes and the model actually keeps.
    private func verification(_ sas: String) -> some View {
        SectionCard(L10n.t(.linkVerifyTitle)) {
            PairingCodeText(code: sas, style: .verification)
            Text(L10n.t(.linkVerifyBody))
                .font(.callout)
                .foregroundStyle(Palette.supportingLabel)
                .fixedSize(horizontal: false, vertical: true)
            if !link.armedFiles.isEmpty {
                // The batch the user staged before Connect. Named while it is
                // being held, because "staged and not sent" is the one thing
                // they cannot see from the screen otherwise.
                Text(L10n.t(.linkVerifyHoldingFiles))
                    .font(.callout)
                    .foregroundStyle(Palette.supportingLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(L10n.t(.linkVerifyMatches)) { link.confirmSAS() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .frame(maxWidth: .infinity)
            Button(L10n.t(.linkVerifyDiffers), role: .destructive) { link.rejectSAS() }
                .borderedAction(.destructive)
                .controlSize(.large)
                .frame(maxWidth: .infinity)
        }
    }

    /// The transcript and the composer in one card, in that order.
    ///
    /// The composer is enabled before the peer has consented to a conversation,
    /// because pressing Send is what OPENS one — a field disabled until consent
    /// would be a field nobody could ever use. The waiting note under it says
    /// what is happening in the meantime.
    private var conversation: some View {
        SectionCard(L10n.t(.linkConversationHeading)) {
            if let text = link.textModel {
                LinkConversationTranscript(text: text)
            } else {
                // No text lane yet, so there is no model to observe: the same
                // empty line the transcript child draws, from the same key.
                Text(L10n.t(.linkConversationEmpty))
                    .font(.callout)
                    .foregroundStyle(Palette.supportingLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }
            composer
            if link.isWaitingForConversation {
                Text(L10n.t(.linkWaitingForPeer))
                    .font(.footnote)
                    .foregroundStyle(Palette.supportingLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(L10n.t(.linkHistoryIsLocal))
                .font(.footnote)
                .foregroundStyle(Palette.supportingLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The same composer shape as `DirectTextSessionView`, deliberately.
    ///
    /// **Send is gated on `canSubmitDraft`'s rule — `canSendMessage` and a
    /// non-blank field — asked of the field's own text, not on `canCompose`.**
    /// The latter only
    /// answers "is this link open and verified" and stays true while a first
    /// message is still waiting for the peer to accept, so the button stayed
    /// live for a press that used to replace that first message. The press goes
    /// through `submitDraft`, which clears the field only if the lane took the
    /// message — a refusal leaves every character where it was.
    ///
    /// A person who has written a message on the Direct tab should meet the
    /// same field here: `TextField(axis: .vertical)` growing 2…6 lines, Send
    /// beside it. No keyboard shortcut — macOS binds ⌘Return because it has a
    /// hardware Return key competing with the editor, and iOS does not have
    /// that problem.
    private var composer: some View {
        VStack(alignment: .leading, spacing: Metrics.tight) {
            TextField(L10n.t(.linkComposerPlaceholder), text: $composerText, axis: .vertical)
                .focused($composerFocused)
                .textFieldStyle(.roundedBorder)
                .lineLimit(2...6)
                .accessibilityLabel(L10n.t(.linkComposerLabel))
                .accessibilityIdentifier("link-composer-field")
            Button { sendDraft() } label: {
                Text(L10n.t(.linkSend)).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!canSubmitComposerText)
            .accessibilityIdentifier("link-send-message")
        }
    }

    /// One verb, one sheet, one batch — sent on the SAME link. No new
    /// connection, no new digits.
    private var fileSend: some View {
        VStack(alignment: .leading, spacing: Metrics.tight) {
            Button { isChoosingFiles = true } label: {
                Text(L10n.t(.linkSendFilesOrFolders)).frame(maxWidth: .infinity)
            }
            .borderedAction()
            .controlSize(.large)
            .disabled(!link.acceptsWork)
            // Where an accepted inbound batch lands. iOS has no folder picker
            // for a download, so the destination is fixed and is named rather
            // than discovered by finding a file.
            Text(L10n.t(.linkSavedToAppFolder))
                .font(.footnote)
                .foregroundStyle(Palette.supportingLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - the transfers

    /// The transfer list, drawn by the child that OBSERVES the file model.
    ///
    /// Only the existence of a file lane is decided here; whether there is
    /// anything to show is the child's question, because the answer changes
    /// with `batches` and this view is never told when that happens.
    @ViewBuilder
    private var transfers: some View {
        if let files = link.fileModel {
            LinkTransfersSection(link: link, files: files)
        }
    }

    // MARK: - terminal

    /// The transcript and the transfer list outlive the link on purpose: a
    /// committed batch's saved files and the conversation the user was reading
    /// are what they still need, exactly as the legacy terminal states keep
    /// theirs. `dismiss()` — the Done below — is what clears them.
    @ViewBuilder
    private func ended(_ reason: LinkWorkspaceEnding) -> some View {
        VStack(alignment: .leading, spacing: Metrics.section) {
            InlineMessage(LinkEndingCopy.isFailure(reason) ? .warning : .info,
                          LinkEndingCopy.text(for: reason))
            if let text = link.textModel, !text.textMessages.isEmpty {
                SectionCard(L10n.t(.linkConversationHeading)) {
                    LinkConversationTranscript(text: text)
                }
            }
            transfers
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - the exit

    private var exit: some View {
        VStack(alignment: .leading, spacing: Metrics.hairline) {
            Button(exitTitle, role: isEnded ? nil : .destructive) {
                leaveOrConfirmLocalTextDiscard()
            }
                .borderedAction(isEnded ? .ordinary : .destructive)
                .controlSize(.large)
                .accessibilityIdentifier("link-leave-session")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // **The confirmation the legacy text session always had, and this
        // workspace did not.** Leaving used to destroy the conversation on one
        // tap, while both legacy iOS exits and the macOS link pane asked first.
        // Cross-network now draws this view too, in place of a text session that
        // confirmed, so without this the move to one workspace would have
        // removed a protection rather than carried it over. The wording follows
        // macOS: a transcript is named as history, a lone draft as a draft.
        .confirmationDialog(L10n.t(hasTranscript ? .textDiscardLocalContentConfirmTitle
                                                 : .textDiscardDraftConfirmTitle),
                            isPresented: $confirmingLocalTextDiscard,
                            titleVisibility: .visible) {
            Button(confirmationTitle, role: .destructive) { leaveDiscardingLocalText() }
                .accessibilityIdentifier("link-discard-local-text-confirm")
            Button(L10n.t(.commonCancel), role: .cancel) {
                confirmingLocalTextDiscard = false
            }
        } message: {
            Text(L10n.t(hasTranscript ? .textDiscardLocalContentConfirmBody
                                      : .textDiscardDraftConfirmBody))
        }
    }

    private var hasTranscript: Bool {
        !(link.textModel?.textMessages.isEmpty ?? true)
    }

    /// Everything a teardown would destroy — the draft, a transcript, a message
    /// waiting for the conversation to open, one the lane handed back — all of
    /// it held by the model, so this is the model's one predicate.
    private var holdsLocalText: Bool {
        link.holdsLocalText
    }

    private var isEnded: Bool {
        if case .ended = link.connection { return true }
        return false
    }

    private var confirmationTitle: String {
        confirmingDone ? L10n.t(.commonDone) : L10n.t(.linkLeaveConnection)
    }

    private var exitTitle: String {
        isEnded ? L10n.t(.commonDone) : L10n.t(.linkLeaveConnection)
    }

    // MARK: - actions

    /// Keyed on emptiness rather than on the text, so ordinary typing does not
    /// re-ask for the returned draft on every keystroke.
    private var composerIsFree: Bool {
        composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// `LinkWorkspaceModel.canSubmitDraft`, asked of the field's own text: the
    /// mirror does not publish, so the model's copy cannot re-render this.
    private var canSubmitComposerText: Bool {
        link.canSendMessage && !composerIsFree
    }

    /// **Transactional: the field is cleared only if the model took the
    /// message.** `submitDraft` owns the whole transaction — trim, send, clear
    /// on acceptance — so a second message pressed while the first still waits
    /// for the peer is refused with the words kept in the field, and a double
    /// tap finds an empty draft the second time.
    private func sendDraft() {
        actionError = nil
        // What is on screen is what is sent, even if the mirror has not run.
        link.mirrorComposerDraft(composerText)
        // A completed transfer in the history must not interrupt a later chat.
        if link.submitDraft(), let files = link.fileModel,
           files.batches.contains(where: { !$0.isTerminal }) {
            composerFocused = false
        }
    }

    /// The picker's result, staged and enqueued on the open link.
    ///
    /// Cleared immediately afterwards, and that is the difference between this
    /// selection and the pre-connect one: a send made inside the workspace is
    /// already committed and already addressed, so holding it would leave a
    /// summary line describing files that have gone — and would keep the
    /// security scopes it took for a batch the model now owns the descriptors of.
    private func sendChosen(_ result: Result<[URL], Error>) {
        selection.chooseFiles(result)
        guard !selection.isEmpty else {
            // A cancelled picker chose nothing and is not an error; a refused
            // one already put its own message on `errorMessage`.
            actionError = selection.errorMessage
            return
        }
        guard let staged = selection.stageForSend() else {
            actionError = selection.errorMessage ?? L10n.t(.nearbyAddFilesFirst)
            selection.clear()
            return
        }
        actionError = nil
        link.send(files: staged.metas, sources: staged.sources)
        selection.clear()
    }

    private func leaveOrConfirmLocalTextDiscard() {
        guard holdsLocalText else {
            leave()
            return
        }
        confirmingDone = isEnded
        confirmingLocalTextDiscard = true
    }

    /// The confirmed exit. The model clears every holder it owns — the draft
    /// included — in one operation: leaving an open link, dismissing an ended
    /// one.
    private func leaveDiscardingLocalText() {
        link.leaveDiscardingLocalText(dismissIfEnded: confirmingDone)
    }

    private func leave() {
        if isEnded { link.dismiss() } else { link.leave() }
    }

    private func failureLine(_ message: String) -> some View {
        InlineMessage(.warning, message)
    }
}

/// The transcript and its empty line, in the smallest view that OBSERVES the
/// conversation model itself.
///
/// `LinkWorkspaceModel` exposes `textModel` but does not forward its
/// `objectWillChange`. The consequence lands here: a view that read
/// `textMessages` through the parent would draw once and never hear
/// an inbound message. `@ObservedObject` on the presentation model itself is
/// what makes an arriving message invalidate exactly this subtree.
///
/// A `LazyVStack` inside the tab's own `ScrollView`, never a second scroller:
/// two scroll regions on a phone is something the user cannot reliably get
/// past, and at the largest content sizes an inner one with a fixed height
/// shows about a line and a half.
///
/// **Newest first, with a Copy on every row** — the macOS `LinkTranscriptView`
/// rule, because the two surfaces must not disagree about where the message
/// somebody is waiting for appears or how it is taken out of an ephemeral
/// session. The model's array stays chronological; `textMessagesNewestFirst`
/// reverses it without renaming a row, so `ForEach` identity — and with it
/// VoiceOver focus and the "Copied" acknowledgement — stays on the message it
/// belongs to when a new one lands above it.
private struct LinkConversationTranscript: View {
    @ObservedObject var text: LinkSessionPresentationModel
    /// Presentation state only, and an id rather than a body: acknowledging a
    /// copy must not put a second copy of ephemeral plaintext in view state.
    @State private var copiedMessageID: Int?

    var body: some View {
        Group { rows }
            // A conversation can be cleared and reopened on the same link, and
            // the ids are the model's. An acknowledgement whose row is gone is an
            // acknowledgement about nothing. Attached OUTSIDE the empty/non-empty
            // branch so it stays live while the list is empty too.
            .onChange(of: text.textMessages) { messages in
                guard let copiedMessageID,
                      !messages.contains(where: { $0.id == copiedMessageID }) else { return }
                self.copiedMessageID = nil
            }
            // A different conversation model restarts its ids; an acknowledgement
            // carried over would land on a stranger's row.
            .onChange(of: ObjectIdentifier(text)) { _ in copiedMessageID = nil }
            // Brief: the acknowledgement goes back to "Copy" after a moment, and
            // a second copy restarts the clock rather than being cleared by the
            // first one's timer.
            .task(id: copiedMessageID) {
                guard copiedMessageID != nil else { return }
                do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
                copiedMessageID = nil
            }
    }

    @ViewBuilder
    private var rows: some View {
        if text.textMessages.isEmpty {
            Text(L10n.t(.linkConversationEmpty))
                .font(.callout)
                .foregroundStyle(Palette.supportingLabel)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            LazyVStack(alignment: .leading, spacing: Metrics.tight) {
                ForEach(text.textMessagesNewestFirst) { message in
                    VStack(alignment: .leading, spacing: Metrics.hairline) {
                        VStack(alignment: .leading, spacing: Metrics.hairline) {
                            Text(L10n.t(message.direction == .outgoing ? .textSent : .textReceived))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Palette.supportingLabel)
                            // Verbatim, and never parsed: the body is peer-supplied
                            // text, and `Text(verbatim:)` is what stops it being
                            // read as markup.
                            Text(verbatim: message.body)
                                .font(.body.monospaced())
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        // One element for the message, so VoiceOver reads
                        // "Sent, <body>" rather than stopping on the direction
                        // label alone…
                        .accessibilityElement(children: .combine)
                        // …and the Copy after it as its own button, so it is a
                        // real, focusable control rather than a word folded into
                        // the message's label.
                        HStack {
                            Spacer(minLength: 0)
                            copyButton(message)
                        }
                    }
                    .padding(Metrics.tight)
                    .background(Palette.chip,
                                in: RoundedRectangle(cornerRadius: Metrics.corner,
                                                     style: .continuous))
                    .accessibilityElement(children: .contain)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L10n.t(.linkA11yConversation))
        }
    }

    private func copyButton(_ message: LinkTextMessage) -> some View {
        Button {
            copy(message)
        } label: {
            Label(L10n.t(copiedMessageID == message.id ? .commonCopied : .commonCopy),
                  systemImage: copiedMessageID == message.id ? "checkmark" : "doc.on.doc")
                .font(.caption)
        }
        .buttonStyle(.borderless)
        // The visible label changes to "Copied", so the accessible name is what
        // keeps the sent/received context — the same sentence macOS speaks.
        .accessibilityLabel(TextMessagePresentation.copyActionLabel(
            outgoing: message.direction == .outgoing,
            copied: copiedMessageID == message.id))
        .accessibilityIdentifier("link-message-copy")
    }

    /// The one pasteboard write on this surface, on a tap, of the exact body
    /// this row shows — never trimmed, never re-encoded, never read back.
    private func copy(_ message: LinkTextMessage) {
        UIPasteboard.general.string = message.body
        copiedMessageID = message.id
    }
}

/// The transfer list, its controls, and the share affordance — in the smallest
/// view that OBSERVES the file model itself.
///
/// The same boundary `LinkConversationTranscript` exists for, on the other lane:
/// `LinkWorkspaceModel` exposes `fileModel` without forwarding its
/// `objectWillChange`, so a batch that is offered, accepted, transferred or
/// committed changes only the child observable. A list read through the parent
/// would compile, draw once, and then leave an inbound batch reading *Waiting
/// for you to accept* for as long as the user was willing to look at it.
///
/// The card's own visibility is decided here for the same reason: `batches`
/// going from empty to non-empty is exactly one of the changes the parent never
/// hears.
///
/// `link` is observed too, and stays the owner of everything that is not a
/// batch: the armed-file line is parent state, and every control acts through
/// the workspace model rather than reaching into the lane.
private struct LinkTransfersSection: View {
    @ObservedObject var link: LinkWorkspaceModel
    @ObservedObject var files: LinkFilePresentationModel

    var offersOnly = false
    var onAccept: () -> Void = {}

    var body: some View {
        if offersOnly {
            if let offer = files.batches.first(where: { $0.state == .offered }) {
                SectionCard(L10n.t(.linkTransfersHeading)) {
                    batchRow(offer)
                }
            }
        } else if files.batches.contains(where: { $0.state != .offered }) || !link.armedFiles.isEmpty {
            SectionCard(L10n.t(.linkTransfersHeading)) {
                if !link.armedFiles.isEmpty {
                    // A batch the lane has not seen. Its own state rather than
                    // drawn as queued: queued means the lane took it.
                    Text(L10n.t(.linkBatchArmed))
                        .font(.footnote)
                        .foregroundStyle(Palette.supportingLabel)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // Keep the latest status accessible even when the keyboard
                // pushes this section below the fold. Older rows stay lazy.
                let history = files.batchesNewestFirst.filter { $0.state != .offered }
                VStack(alignment: .leading, spacing: Metrics.inner) {
                    if let latest = history.first {
                        batchRow(latest).id(latest.id)
                    }
                    if history.count > 1 {
                        LazyVStack(alignment: .leading, spacing: Metrics.inner) {
                            ForEach(history.dropFirst()) { batch in
                                batchRow(batch)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(L10n.t(.linkA11yTransfers))
            }
        }
    }

    @ViewBuilder
    private func batchRow(_ batch: LinkFileBatch) -> some View {
        VStack(alignment: .leading, spacing: Metrics.tight) {
            HStack(alignment: .firstTextBaseline, spacing: Metrics.tight) {
                Image(systemName: batch.direction == .outbound
                      ? "arrow.up.doc" : "arrow.down.doc")
                    // secondary-role: symbol — the batch's direction glyph, captioned in words
                    // beside it. Non-text.
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(LinkBatchCopy.summary(files: batch.files.count,
                                           totalBytes: batch.totalBytes))
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Text(LinkBatchCopy.text(for: batch.state))
                    .font(.footnote)
                    .foregroundStyle(Palette.supportingLabel)
                    .fixedSize()
            }
            // One element: VoiceOver reads "3 files, 2 MB, Sending" rather than
            // stopping on an unlabelled image and then on each fragment.
            .accessibilityElement(children: .combine)

            if batch.state == .transferring {
                TransferRateView(bytes: batch.transferredBytes, total: batch.totalBytes).id(batch.id)
            }
            if let fraction = batch.fractionCompleted, !batch.isTerminal {
                ProgressView(value: fraction)
            }
            // **The manifest itself, in every state, above every verb.**
            //
            // `LinkBatchCopy.summary` describes a batch — "3 files, 2 MB" — and
            // that is the right line to LEAD with, but it is not a thing anyone
            // can decide against. Accept below releases a write to this user's
            // disk, and consent to "3 files" is not consent to THESE three
            // files: a peer that announced a name the user would have refused
            // got the same row as one that announced a name they wanted. The
            // same list is what turns a committed batch into a receipt
            // afterwards, naming what landed rather than only that something
            // did — which is the whole of what a user can check against the
            // Files app.
            //
            // Drawn for outbound and in-flight batches too, and deliberately:
            // "what am I sending" and "what is still moving" are the same
            // question asked at a different moment, and a list that appeared
            // only at the two ends would be missing where it is looked at.
            //
            // `PendingFileList` rather than rows written here. It is the file
            // identity list every other iOS send and receive surface already
            // draws, so this is the same row a user has read before; it takes
            // `[FileMeta]`, which is exactly what `LinkFileBatch.files` is —
            // the manifest verbatim, in manifest order, nothing re-ordered or
            // trimmed on the way; it renders a nested entry by its PATH through
            // `FileIdentityPresentation`, so a folder batch shows the shape
            // that will land rather than a flat list of leaf names; and its
            // bounded scroll is what keeps a folder batch of thousands of
            // entries inspectable WITHOUT pushing Accept off the screen.
            //
            // That bounded scroller is the one nested scroll region this view
            // permits, against its own rule at the top of the file. The rule is
            // there because a nested scroller is a region a finger cannot
            // reliably drag past; the exception holds because the alternative —
            // an unbounded list — does not merely make the page long, it puts
            // the consent control beyond reach for exactly the batches where
            // consent matters most. It is also not a new region on this page:
            // `NearbyView`'s staging section draws the same component inside the
            // same `DestinationPage` scroll view.
            PendingFileList(sessionFiles: batch.files)
            if batch.state == .offered {
                // Accepting a manifest releases a write to this user's disk, so
                // it stays behind the verification boundary — `acceptsWork` —
                // exactly as an outbound batch does.
                Button {
                    guard link.acceptsWork,
                          files.batches.first(where: { $0.state == .offered })?.id == batch.id else { return }
                    onAccept()
                    link.acceptInboundBatch()
                } label: {
                    Text(L10n.t(.linkAcceptFiles))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .frame(maxWidth: .infinity)
                    .disabled(!link.acceptsWork)
                Button(L10n.t(.linkDeclineFiles), role: .destructive) {
                    link.rejectInboundBatch()
                }
                    .borderedAction(.destructive)
                    .controlSize(.large)
                    .frame(maxWidth: .infinity)
            }
            if case .queued = batch.state, batch.direction == .outbound {
                Button(L10n.t(.commonCancel), role: .destructive) {
                    link.cancelQueuedBatch(batch.id)
                }
                    .borderedAction(.destructive)
                    .controlSize(.large)
            }
            if case .transferring = batch.state, batch.direction == .outbound {
                Button(L10n.t(.commonCancel), role: .destructive) {
                    link.cancelOutboundBatch()
                }
                    .borderedAction(.destructive)
                    .controlSize(.large)
            }
            received(batch)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A committed inbound batch, and the one thing iOS can offer over it.
    ///
    /// `dragURLs`, not the file list: a folder batch offers its CONTAINER as one
    /// item, so *Save to Files* copies the tree in one piece instead of
    /// flattening it. Built by the same function the legacy receive uses, so a
    /// foldered link batch shares behaves exactly as a foldered legacy one does.
    @ViewBuilder
    private func received(_ batch: LinkFileBatch) -> some View {
        if let files = batch.receivedFiles, !files.isEmpty {
            let payload = receivedPayload(files: files, container: batch.receivedContainer)
            if !payload.dragURLs.isEmpty {
                ShareLink(items: payload.dragURLs) {
                    Text(L10n.t(.commonShare)).frame(maxWidth: .infinity)
                }
                .borderedAction()
                .controlSize(.large)
            }
        }
    }
}
