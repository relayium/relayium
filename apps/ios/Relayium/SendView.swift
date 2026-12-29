import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import RelayiumAppKit
import RelayiumKit

/// Choose files, folders, photos or videos; encrypt them here; upload the
/// ciphertext to this account; hand the link to the share sheet.
///
/// **One product on this screen, since 0.3.0.** It used to open on a segmented
/// *As a link / To a device* control, with a device list and a second Send
/// underneath it. Those are different products — a link publishes a stored
/// object anybody holding it can open, a device delivery seals the content key
/// to one device and creates no link at all — and a control whose job was to
/// swap between them made the distinction something a user could slide past. The
/// choice is now made by which destination you are on: this one is links, and a
/// device send starts from that device's conversation in Device Inbox, beside
/// the history it belongs to. macOS has always worked that way; `SendRoute`'s
/// own documentation is the argument.
///
/// Two layers, in this order: a gate that decides what is DRAWN, and beneath it
/// `CloudUploadModel`'s existing states, reused verbatim. Nothing about the
/// account is decided here — the gate is presentation only. Cancelling an
/// upload and clearing what an account owned is `SendSelectionModel`'s job,
/// driven by the session, and it happens whether or not this view has ever been
/// mounted. A gate that switched to "you need an account" while an upload
/// continued behind it would be hiding a live transfer; after isolation there is
/// nothing left to hide.
///
/// The view holds no selection, no security scope, no staging directory and no
/// bearer. It renders four published properties on `SendSelectionModel` and
/// `CloudUploadModel`'s state, and it reads `session.bearerToken` once, at the
/// moment Send is tapped.
struct SendView: View {
    @ObservedObject var upload: CloudUploadModel
    @ObservedObject var selection: SendSelectionModel
    /// Selects the Account destination. A closure rather than a session read,
    /// which is what lets `RootView` stay ignorant of the account entirely.
    ///
    /// **No `deliveries` and no `routes` any more.** Device deliveries are not
    /// this screen's product: the outstanding list moved to the Device Inbox,
    /// where every device send now starts, and the route chooser went with the
    /// segmented control. This view holds nothing that could address a device.
    let onOpenAccount: () -> Void

    @EnvironmentObject private var session: AccountSession

    @State private var isChoosingFiles = false
    /// The Photos picker's binding, reset to empty immediately after each
    /// capture so choosing the SAME items again is a change again.
    @State private var picked: [PhotosPickerItem] = []
    /// Feedback only. The capability link itself remains owned by the upload
    /// model and never gains a second lifetime in SwiftUI state.
    @State private var copiedGeneratedLink = false

    var body: some View {
        NavigationStack {
            DestinationPage {
                // ABOVE the account gate, and outside it.
                //
                // The share extension can be used from any app at any time,
                // including on a device nobody has signed in on, and it
                // tells the user their files are waiting in Relayium. A
                // draft rendered inside the `.ready` arm would make that
                // sentence false for exactly the person most likely to be
                // confused by it: they would open Relayium, see a sign-in
                // form, and have no way to know their files arrived at all.
                //
                // What signing in changes is whether the draft can be USED,
                // not whether it exists — and `SharedDraftGate` says which,
                // in words, right next to it.
                sharedDrafts
                availability
                // A20: last on the page and collapsed — see `IOSHelpCard`.
                IOSHelpCard(surface: .storedSend)
            }
            // The DESTINATION's name, not the action inside it. `upload.heading`
            // ("Send files") titles the card below and the progress line, and
            // titling the screen with it too made the one surface a person
            // navigates to disagree with the tab and sidebar row that opened it
            // — `RootView.title(for:)` already answers `nav.storedSend` for this
            // surface. One name per destination, and this is where it belongs.
            .navigationTitle(L10n.t(.navStoredSend))
            // Keep the full destination name visible on narrow screens.
            .navigationBarTitleDisplayMode(.inline)
        }
        // Re-read on arrival. A draft can be staged while this tab is off screen
        // — that is the normal case, since the user was in another app — and
        // SwiftUI may have torn this view down in the meantime. The scene root
        // refreshes too, on every activation, which is what covers the user who
        // shares a file and then switches back to a Relayium that was already
        // running with this tab on screen. This read only ever LISTS: loading a
        // newly shared draft by itself is reserved to the scene becoming
        // active, and a tab appearing is not the user coming back.
        .task { selection.refreshSharedDrafts() }
    }

    // MARK: - drafts the share extension left behind

    /// What is waiting from another app, and what may be done with it.
    ///
    /// One card per draft, oldest first, because several shares are several
    /// separate things the user asked for and merging them would send files they
    /// never chose to send together.
    @ViewBuilder
    private var sharedDrafts: some View {
        if !selection.sharedDrafts.isEmpty {
            // The shared card role rather than the hand-rolled quaternary fill
            // this and the delivery list each had their own copy of — two fills
            // that were meant to be the same one and were only equal by
            // coincidence.
            SectionCard(L10n.t(.shareWaitingTitle)) {
                ForEach(selection.sharedDrafts) { draft in
                    sharedDraftCard(draft)
                }
                Text(L10n.t(.shareStaysHere))
                    .font(.footnote)
                    .foregroundStyle(Palette.supportingLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func sharedDraftCard(_ draft: SharedDraftSummary) -> some View {
        VStack(alignment: .leading, spacing: Metrics.inner) {
            Text(SharedDraftGate.waitingBody(fileCount: draft.fileCount))
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Text(ByteCountFormatter.string(fromByteCount: Int64(draft.totalBytes),
                                           countStyle: .file))
                .font(.footnote)
                .foregroundStyle(Palette.supportingLabel)
            // Safe manifest identities only — no App Group path or staged URL.
            // This is the decision point between several waiting drafts, so a
            // count and total are not enough to tell the user which one Use or
            // Discard will act on.
            PendingFileList(sessionFiles: draft.files)

            // The refusal, in words, above the control it explains. A disabled
            // button with no sentence beside it is indistinguishable from a bug,
            // and the two reasons — no account, or something on this screen
            // would be overwritten — need completely different responses.
            //
            // Scoped to THIS draft. The notice names the draft whose button was
            // pressed, so pressing Use on the third of five puts the sentence
            // under the third and nowhere else; an unscoped reason would have
            // read as all five being refused.
            if let refusal = selection.sharedDraftRefusal, refusal.applies(to: draft.id) {
                Text(SharedDraftGate.message(for: refusal.reason))
                    .font(.footnote)
                    .foregroundStyle(Palette.supportingLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button { selection.useSharedDraft(draft.id) } label: {
                Text(L10n.t(.shareUse)).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)

            // Destructive and marked as such: this deletes the only copy of what
            // the user shared that is not still in the app they shared it from.
            Button(role: .destructive) { selection.discardSharedDraft(draft.id) } label: {
                Text(L10n.t(.uploadDiscard)).frame(maxWidth: .infinity)
            }
            .borderedAction(.destructive)
            .controlSize(.large)
        }
        .accessibilityElement(children: .contain)
    }

    // MARK: - the gate

    /// Presentation only. Every case is mapped in `SendAvailability`, where a
    /// test can read it, rather than in this `switch`.
    @ViewBuilder
    private var availability: some View {
        switch SendAvailability.state(for: session.state) {
        case .checking:
            ProgressView { Text(L10n.t(.accountRestoring)) }

        case .needsAccount:
            route
            accountPanel(title: L10n.t(.sendAccountTitle),
                         message: L10n.t(.sendAccountBody))

        case .accountUnavailable:
            // A different fact from "you need an account": this user IS signed
            // in, and telling them to sign in would be a false sentence with a
            // useless remedy. Both route to the same place; neither renders a
            // second sign-in form.
            accountPanel(title: L10n.t(.contentAccountLoadFailed),
                         message: L10n.t(.sendAccountUnavailableBody))

        case .ready:
            ready
        }
    }

    /// The signed-in screen: one card, one product.
    ///
    /// **One untitled card, and the rail is the title.** A card here could only
    /// be titled with the destination's own name, which the navigation bar has
    /// just said — the exact repetition the Mac's second audit found and
    /// removed. What the card needed instead was a statement of where the bytes
    /// go, which is what the rail is: three stops, no new claim, and a real
    /// position along them read from `upload.state`.
    ///
    /// **And what this destination is FOR, in one sentence.** It is the same
    /// `nav.storedSendSubtitle` the tab bar and the iPad sidebar carry as the
    /// row's accessibility hint, and it is here because that is the other half
    /// of taking the visible subtitle off the sidebar row: the purpose belongs
    /// on the destination the reader selected, not printed five times over on
    /// the way in. It is also the only place the two things a person needs
    /// before choosing this route — picked up later, and plan limits apply —
    /// are stated to a sighted user at all.
    ///
    /// The outstanding-delivery list that used to sit below this is gone from
    /// here, and its absence is not a transfer left unwatched: it renders in the
    /// Device Inbox, which is both where those sends now start and where the
    /// conversation they belong to is. A device delivery has one place, not two.
    ///
    /// **The route sits above the card, on the page** — the macOS 1.4.0 Share a
    /// link layout — so the card holds only the task, and a signed-out reader
    /// sees the same route above the account card rather than a different page.
    @ViewBuilder
    private var ready: some View {
        route
        SectionCard {
            flow
        }
    }

    /// Where the bytes go and what this destination is for, stated once above
    /// whichever card the account state draws. No wash and no card: it is not a
    /// status of this device, so it does not take the status head's surface.
    private var route: some View {
        VStack(alignment: .leading, spacing: Metrics.snug) {
            PathRail(stops: PathRailPresentation.iosStoredSend(upload.state))
            Text(L10n.t(.navStoredSendSubtitle))
                .font(.footnote)
                .foregroundStyle(Palette.supportingLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Metrics.hairline)
    }

    /// In a card, and its heading is the card's: this is the whole screen for a
    /// signed-out sender, and a bare heading with a paragraph and a button under
    /// it on an otherwise empty page reads as something that failed to load.
    private func accountPanel(title: String, message: String) -> some View {
        SectionCard(title) {
            Text(message)
                .font(.callout)
                .foregroundStyle(Palette.supportingLabel)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: onOpenAccount) {
                Text(L10n.t(.sendOpenAccount)).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
    }

    // MARK: - the upload flow, under `.ready`

    @ViewBuilder
    private var flow: some View {
        switch upload.state {
        case .idle:
            choosing
        case .picked:
            choosing
            options
        case .checkingRecovery:
            VStack(alignment: .leading, spacing: Metrics.inner) {
                ProgressView { Text(L10n.t(.uploadCheckingRecovery)) }
                Button(L10n.t(.commonCancel)) { upload.cancel() }
                    .borderedAction()
                    .controlSize(.large)
            }
        case .preparing:
            // Copying the selection into this app's own storage. Labelled, not
            // a bare spinner: on a large video this is the longest part of the
            // send, and a spinner says nothing at all to VoiceOver.
            VStack(alignment: .leading, spacing: Metrics.inner) {
                ProgressView { Text(L10n.t(.uploadPreparing)) }
                Button(L10n.t(.commonCancel)) { upload.cancel() }
                    .borderedAction()
                    .controlSize(.large)
            }
        case let .uploading(sent, total):
            uploading(sent: sent, total: total)
        case .restarting:
            restarting
        case let .interrupted(files, bytes, message):
            interrupted(files: files, bytes: bytes, message: message)
        case let .done(link, expiresAt, keyWarning, policy):
            linkReady(link: link, expiresAt: expiresAt, keyWarning: keyWarning, policy: policy)
        case let .failed(message):
            failure(message)
        }
    }

    /// The offer made for a job whose bytes are on this device.
    ///
    /// Two actions, and the destructive one is marked as such: Discard deletes
    /// this device's only copy of what the user chose. Nothing here happens on
    /// its own — the app never resumes an upload the user did not ask it to.
    private func interrupted(files: Int, bytes: Int, message: String?) -> some View {
        VStack(alignment: .leading, spacing: Metrics.inner) {
            Text(L10n.t(.uploadInterruptedTitle)).font(.headline)
            Text(L10n.t(.uploadInterruptedBody, [
                L10n.plural(.selectionFiles, files),
                ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file),
            ]))
            .font(.callout)
            .foregroundStyle(Palette.supportingLabel)
            // Wrapping rather than truncating: at the largest Dynamic Type
            // sizes this sentence is several lines on an iPhone, and the part
            // that would be cut is the part that says where the files are.
            .fixedSize(horizontal: false, vertical: true)
            PendingFileList(sessionFiles: upload.sessionFiles)

            if let message {
                Text(L10n.t(.uploadInterruptedReason, [L10n.token(message)]))
                    .font(.footnote)
                    .foregroundStyle(Palette.supportingLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button(action: resume) {
                Text(L10n.t(.uploadResume)).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)

            // Through the send model, not `upload.discardPendingJob()`: for a
            // job copied out of a shared draft this is the SECOND destruction —
            // the draft went when the job became durable — so what the screen
            // returns to is a policy, and it belongs where `swift test` can
            // drive it rather than in whatever this button happens to call.
            Button(role: .destructive) { selection.discardPendingUpload() } label: {
                Text(L10n.t(.uploadDiscard)).frame(maxWidth: .infinity)
            }
            .borderedAction(.destructive)
            .controlSize(.large)
        }
        // One element for the explanation, so VoiceOver reads the situation as
        // a sentence and then lands on the two actions.
        .accessibilityElement(children: .contain)
    }

    /// The server dropped an idle session, so the bar is about to go back to
    /// zero. Said out loud, because a progress bar that restarts silently reads
    /// as a bug rather than as the honest thing that just happened.
    private var restarting: some View {
        VStack(alignment: .leading, spacing: Metrics.inner) {
            ProgressView { Text(L10n.t(.uploadHeading)) }
            Text(L10n.t(.uploadRestarting))
                .font(.footnote)
                .foregroundStyle(Palette.supportingLabel)
                .fixedSize(horizontal: false, vertical: true)
            Button(L10n.t(.commonCancel)) { upload.cancel() }
                .borderedAction()
                .controlSize(.large)
        }
    }

    private func resume() {
        // A recovered job can outlive the render that exposed Resume. Preserve
        // it and route to Account if the credential became empty, expired or
        // otherwise unusable before activation; never change the model to
        // uploading only to make an unauthorized request.
        guard let token = session.bearerToken, !token.isEmpty,
              case .allowed = AccountGate.from(session.state, bearer: token) else {
            onOpenAccount()
            return
        }
        upload.resume(token: token)
    }

    /// The two sources, the line describing what they produced, and the two
    /// failures that can come out of preparing it.
    ///
    /// Both controls are disabled while an import is running or an upload is in
    /// flight. That is a COURTESY, not the safety mechanism: the model
    /// supersedes a newer intent correctly either way, which is exactly what
    /// makes disabling them safe to be merely cosmetic.
    private var choosing: some View {
        VStack(alignment: .leading, spacing: Metrics.inner) {
            if let summary = selection.summary {
                HStack(spacing: Metrics.inner) {
                    // The same weight the nearby tab states its staged batch
                    // at. It was `.headline` here and `.subheadline` there for
                    // no reason anybody wrote down, which is what a token layer
                    // is for.
                    Text(summary).font(.subheadline.weight(.semibold))
                    Spacer(minLength: 0)
                    Button(L10n.t(.commonClear)) { selection.clear() }
                        .textAction()
                        .disabled(busy)
                }
                // One element, so VoiceOver reads "3 files" rather than
                // stopping on each fragment of the summary.
                .accessibilityElement(children: .combine)
            }
            PendingFileList(files: selection.selectedFiles)

            if selection.isImportingPhotos {
                // Labelled rather than a bare spinner: staging copies bytes and
                // takes time, and a bare spinner says nothing at all to
                // VoiceOver.
                ProgressView { Text(L10n.t(.sendPreparingPhotos)) }
            }

            // Above the actions they qualify, in reading order.
            if let importError = selection.importError { failureLine(importError) }
            if let preparationError = selection.selectionError { failureLine(preparationError) }
            if let cleanupWarning = upload.cleanupWarning { failureLine(cleanupWarning) }

            // **Exactly one prominent control on the screen at a time.**
            //
            // With nothing chosen this IS the task: Send does not exist yet,
            // and the screen was two identical grey capsules with no first
            // move. Once something is chosen the emphasis moves to Send and
            // both choosers become the ordinary way to change what is going.
            // Files rather than Photos carries it because it is the superset —
            // the Photos library is reachable from the document browser, and
            // the reverse is not true.
            if selection.selectedFiles.isEmpty {
                Button { isChoosingFiles = true } label: {
                    Text(L10n.t(.commonChooseFilesOrFolders)).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(busy)
            } else {
                Button { isChoosingFiles = true } label: {
                    Text(L10n.t(.commonChooseFilesOrFolders)).frame(maxWidth: .infinity)
                }
                .borderedAction()
                .controlSize(.large)
                .disabled(busy)
            }

            PhotosPicker(selection: $picked,
                         maxSelectionCount: PHOTO_IMPORT_MAX,
                         matching: .any(of: [.images, .videos])) {
                Text(L10n.t(.sendChoosePhotos)).frame(maxWidth: .infinity)
            }
            .borderedAction()
            .controlSize(.large)
            .disabled(busy)
        }
        // `[.item, .folder]`, so a folder is choosable and its contents are
        // expanded inside the security scope the model starts before anything
        // enumerates them.
        .fileImporter(isPresented: $isChoosingFiles,
                      allowedContentTypes: [.item, .folder],
                      allowsMultipleSelection: true) { result in
            selection.chooseFiles(result)
        }
        .onChange(of: picked) { items in
            // An empty change is OUR OWN reset below — never a product change,
            // and never `importPhotos(count: 0)`, which would clear a selection
            // the user did not ask to clear. Cancelling the system picker
            // changes the binding not at all, so it changes nothing here either.
            guard case let .importItems(count) = PhotoPickerChange.decide(itemCount: items.count)
            else { return }
            let captured = items          // import from the CAPTURED array…
            picked = []                   // …and reset now, so choosing the same
                                          // items again fires this again.
            Task {
                await selection.importPhotos(count: count) { index in
                    guard let staged = try await captured[index]
                            .loadTransferable(type: StagedPhotoFile.self)
                    else { throw PhotoImportError.unusable }
                    return staged.candidate
                }
            }
        }
    }

    /// How long the link lives, whether it burns, and Send.
    ///
    /// `ttlChoices` is already narrowed to this account's plan by
    /// `SendSelectionModel`, which applies the caps the session and
    /// `GET /api/config` supply — so an option shown here is one the server will
    /// accept.
    private var options: some View {
        VStack(alignment: .leading, spacing: Metrics.inner) {
            Picker(L10n.t(.uploadExpiresAfter), selection: $upload.ttl) {
                ForEach(upload.ttlChoices, id: \.self) { secs in
                    Text(TtlPresentation.label(seconds: secs)).tag(secs)
                }
            }
            .pickerStyle(.menu)

            Toggle(L10n.t(.uploadBurnAfterRead), isOn: $upload.burnAfterRead)

            Button(action: send) {
                Text(L10n.t(.commonSend)).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(busy)
            // Hidden from the accessibility tree rather than merely dimmed
            // while a request is in flight: a dimmed control is still something
            // VoiceOver offers to activate.
            .accessibilityHidden(busy)
        }
    }

    private func uploading(sent: Int, total: Int) -> some View {
        VStack(alignment: .leading, spacing: Metrics.inner) {
            TransferRateView(bytes: sent, total: total).id(total)
            ProgressView(value: Double(sent), total: Double(max(total, 1))) {
                Text(L10n.t(.uploadHeading))
            } currentValueLabel: {
                Text(L10n.percent(done: sent, total: total) ?? L10n.t(.commonStarting))
            }
            // Two supporting sentences, styled once as a group.
            VStack(alignment: .leading, spacing: Metrics.inner) {
                // Bytes that left this device are not bytes the server has
                // confirmed. Said separately, so waiting for its answer — or a
                // retry — is not mistaken for a hang.
                if let activity = UploadPresentation.activityText(upload.currentUploadActivity) {
                    Text(activity)
                }
                // Above Cancel, in reading order. Still the foreground-only
                // truth — nothing uploads while the app is suspended — but R3-G
                // gave it a second half: the bytes are staged on this device, so
                // reopening Relayium offers to carry on. Both halves are in the
                // sentence.
                Text(L10n.t(.uploadKeepOpen))
            }
            .font(.footnote)
            .foregroundStyle(Palette.supportingLabel)
            .fixedSize(horizontal: false, vertical: true)
            PendingFileList(sessionFiles: upload.sessionFiles)
            Button(L10n.t(.commonCancel)) { upload.cancel() }
                .borderedAction()
                .controlSize(.large)
        }
    }

    /// Finished: one statement about the key, the link itself, and the
    /// platform's own hand-off.
    private func linkReady(link: String, expiresAt: Int64, keyWarning: String?, policy: ShareUploadPolicy) -> some View {
        VStack(alignment: .leading, spacing: Metrics.inner) {
            Text(L10n.t(.uploadLinkReady)).font(.headline)
            PendingFileList(sessionFiles: upload.sessionFiles)
            if let expiry = UploadPresentation.expiry(expiresAt, policy: policy) {
                Text(expiry)
                    .font(.footnote)
                    .foregroundStyle(Palette.supportingLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(UploadPresentation.downloadLimit(policy))
                .font(.footnote)
                .fontWeight(policy.maxDownloads == 1 || policy.maxDownloads == nil ? .semibold : .regular)
                .fixedSize(horizontal: false, vertical: true)
            // Exactly one statement, decided in `UploadPresentation` where it is
            // tested: after a successful save the key really is on this device
            // and the Account tab can hand this link back, so "this link is the
            // only copy" would be false on the common path and would contradict
            // the warning on the rare one.
            keyNotice(UploadPresentation.keyNotice(warning: keyWarning))
            // A separate fact from the key notice, and only ever shown when it
            // is true: the upload succeeded and this device's copy of the files
            // could not be removed. The user's files staying on their own
            // device is theirs to know about.
            if let cleanupWarning = upload.cleanupWarning {
                Text(cleanupWarning)
                    .font(.footnote)
                    .foregroundStyle(Palette.supportingLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // Visible first, then explicit hand-off choices. Copy is a
            // user-initiated write; the app still never reads the pasteboard or
            // writes this credential automatically.
            Text(link)
                .textSelection(.enabled)
                // This capability URL is the upload result and contains the
                // only server-absent decryption key. Keep the whole value
                // inspectable before the user hands it to another person.
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button {
                    copyCapabilityLink(link)
                    copiedGeneratedLink = true
                } label: {
                    Label(L10n.t(copiedGeneratedLink ? .commonCopied : .commonCopy),
                          systemImage: copiedGeneratedLink ? "checkmark" : "doc.on.doc")
                        .frame(maxWidth: .infinity)
                }
                ShareLink(item: link) {
                    Label(L10n.t(.commonShare), systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                }
            }
            .borderedAction()
            .controlSize(.large)
            // Same reason as Discard above: after a sent shared draft there is
            // no selection to go back to, and after an ordinary send there is.
            // The send model owns which.
            Button(L10n.t(.uploadSendAnother)) {
                copiedGeneratedLink = false
                selection.resetUpload()
            }
                .borderedAction()
                .controlSize(.large)
        }
        .onChange(of: link) { _ in copiedGeneratedLink = false }
    }

    private func failure(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: Metrics.inner) {
            failureLine(text)
            PendingFileList(sessionFiles: upload.sessionFiles)
            // A reset, not a clear: a failure must not make the user choose
            // every file again. A shared draft that failed before its job became
            // durable is still selected here, which is what makes Try again
            // retry the same staged bytes rather than sending them back to the
            // app they came from.
            Button(L10n.t(.commonTryAgain)) { selection.resetUpload() }
                .borderedAction()
                .controlSize(.large)
        }
    }

    @ViewBuilder
    private func keyNotice(_ notice: UploadKeyNotice) -> some View {
        if notice.isWarning {
            failureLine(notice.text)
        } else {
            Text(notice.text)
                .font(.footnote)
                .foregroundStyle(Palette.supportingLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// A failure line. The icon carries the label rather than sitting beside an
    /// unlabelled image, so VoiceOver reads the sentence and not "image".
    private func failureLine(_ text: String) -> some View {
        InlineMessage(.warning, text)
    }

    // MARK: - actions

    private var busy: Bool { upload.isBusy || selection.isImportingPhotos || selection.stagingDraftID != nil }

    /// The one place in this app that reads the bearer, and it reads it at the
    /// moment of use.
    ///
    /// It is stored in no `@State`, no stored property and no `@Published` — a
    /// credential has no business in the view-update surface — so the button's
    /// ENABLEMENT comes from the session state above and its ACTION re-reads the
    /// token. A sign-out that lands between the button being enabled and the
    /// button being tapped therefore produces an honest refusal rather than a
    /// request with an empty bearer.
    private func send() {
        guard selection.stagingDraftID == nil else { return }
        guard let token = session.bearerToken, !token.isEmpty else {
            upload.fail(L10n.t(.errorCloudUnauthorized))
            return
        }
        copiedGeneratedLink = false
        upload.start(token: token)
    }
}
