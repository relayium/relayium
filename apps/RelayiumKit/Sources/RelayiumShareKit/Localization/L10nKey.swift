import Foundation

/// Every localizable string the native clients render, named once.
///
/// This enum is the CANON. `LocalizationIntegrityTests` walks `allCases` against
/// both shipped catalogs and fails on a key that either catalog is missing, and
/// walks each catalog's own keys back against this enum and fails on one that
/// nothing references. So a string cannot be added to a `.strings` file and
/// forgotten in code, or added in code and forgotten in Simplified Chinese.
///
/// "Both" means `en` and `zh-Hans`. The seven frozen catalogs under
/// `apps/RelayiumKit/LocalizationArchive/frozen-locales/` are NOT walked and are not held
/// to this enum — they are history, and they will drift as keys are added here.
///
/// It also removes the class of bug that a bare string key invites: a typo in
/// `"account.filesHedaing"` compiles, ships, and renders the typo.
public enum L10nKey: String, CaseIterable, Sendable {

    case discoveryTitle = "nearby.discoveryTitle"
    case discoveryServer = "nearby.discoveryServer"
    case discoveryLocal = "nearby.discoveryLocal"
    case discoveryServerHint = "nearby.discoveryServerHint"
    case discoveryLocalHint = "nearby.discoveryLocalHint"
    case discoverySwitch = "nearby.discoverySwitch"
    case discoveryApply = "nearby.discoveryApply"
    case discoveryLocalNotice = "nearby.discoveryLocalNotice"
    case discoveryServerNotice = "nearby.discoveryServerNotice"
    case discoveryLocalConnection = "nearby.discoveryLocalConnection"
    case discoveryLocalConsent = "nearby.discoveryLocalConsent"
    case discoveryLocalEmpty = "nearby.discoveryLocalEmpty"
    case discoveryLocalRetry = "nearby.discoveryLocalRetry"

    // MARK: - Shared controls

    case commonCancel = "common.cancel"
    case commonClear = "common.clear"
    case commonCopy = "common.copy"
    case commonCopied = "common.copied"
    case commonDone = "common.done"
    case commonJoin = "common.join"
    case commonSend = "common.send"
    case commonAccept = "common.accept"
    case commonReject = "common.reject"
    case commonRevoke = "common.revoke"
    case commonDelete = "common.delete"
    case commonDismiss = "common.dismiss"
    case commonRefresh = "common.refresh"
    case commonSignOut = "common.signOut"
    case commonTryAgain = "common.tryAgain"
    case commonStarting = "common.starting"
    case commonCode = "common.code"
    case commonChooseFilesOrFolders = "common.chooseFilesOrFolders"
    case commonEndSession = "common.endSession"
    /// The system share sheet. iOS reveals nothing and drags nothing out; this
    /// is how a finished transfer reaches the rest of the device.
    case commonShare = "common.share"
    /// %@ — a formatted date/time. Technical only in the sense that it is data:
    /// it is rendered through `L10n.date`, so it is already in this language.
    case commonExpires = "common.expires"

    // MARK: - Presentation formats
    //
    // In the catalog so a language can reorder them. Arabic puts the percent
    // sign on the other side, and French wants a space before it.

    /// %@ — an already-formatted number.
    case formatPercent = "format.percent"
    /// %1$@ number, %2$@ unit symbol (B/KB/MB/…, never translated).
    case formatBytes = "format.bytes"
    /// %1$@ and %2$@ joined by the middot the whole product uses for details.
    case formatDetailPair = "format.detailPair"
    /// %1$@ the step's number, %2$@ the step. In the catalog so the numeral,
    /// its separator and their order are the language's business — `"\(n). "`
    /// is English punctuation, and a restored language need not agree with it.
    /// (This was originally written because Arabic, then shipped, reads right to
    /// left; no shipped language does today, and the key stays keyed anyway.)
    case formatHelpStep = "format.helpStep"

    // MARK: - App lifecycle, menus

    case appCheckForUpdates = "app.checkForUpdates"

    // MARK: - Settings (macOS ⌘,)
    //
    // The login-item rows are FIVE states rather than a switch and a message,
    // because "registered but held for approval" is neither on nor an error —
    // and because `notFound` is two different situations with opposite remedies.
    // A bundle in Applications that the system holds no record for can ask to be
    // registered; a translocated one, or one on a disk image, cannot, and
    // telling its owner to move it to Applications when it is already there was
    // the dead end this set of keys now avoids.

    case settingsGeneral = "settings.general"
    case settingsUpdates = "settings.updates"
    case settingsOpenAtLogin = "settings.openAtLogin"
    case settingsOpenAtLoginBody = "settings.openAtLoginBody"
    case settingsLoginNeedsApproval = "settings.loginNeedsApproval"
    /// The bundle is somewhere macOS will not manage. Renamed from
    /// `settings.loginUnavailable`, which named a state ("unavailable") rather
    /// than the situation, and so was rendered for the case it does not describe.
    case settingsLoginUnmanagedLocation = "settings.loginUnmanagedLocation"
    /// The system reports no record for a bundle that IS in an Applications
    /// folder — an ordinary situation with a working remedy, not a failure.
    case settingsLoginUnconfirmed = "settings.loginUnconfirmed"
    /// The non-interactive state line that replaces the switch in the two states
    /// that have no working switch. Never a greyed `Toggle`.
    case settingsLoginNotRegistered = "settings.loginNotRegistered"
    case settingsLoginTryRegistration = "settings.loginTryRegistration"
    /// The confirmation both ways of turning residency ON must pass, added after
    /// App Review found a single press enough to auto-launch the app. The body
    /// is the part that has to do the work: it names Login Items, says macOS
    /// will open Relayium at every login, and says it can be undone.
    case settingsLoginConsentTitle = "settings.loginConsentTitle"
    case settingsLoginConsentBody = "settings.loginConsentBody"
    case settingsLoginConsentConfirm = "settings.loginConsentConfirm"
    /// The third outcome of an explicit registration: the call succeeded and the
    /// system still reports nothing. Neither a success nor a failure, so it
    /// borrows neither sentence — and it says outright that nothing was removed.
    case settingsLoginStillUnconfirmed = "settings.loginStillUnconfirmed"
    case settingsLoginRefused = "settings.loginRefused"
    case settingsOpenLoginItems = "settings.openLoginItems"
    case settingsAutomaticUpdates = "settings.automaticUpdates"
    case settingsAutomaticUpdatesBody = "settings.automaticUpdatesBody"
    /// %@ — a date and time already formatted in the user's own locale.
    case settingsLastChecked = "settings.lastChecked"
    case settingsNeverChecked = "settings.neverChecked"
    case settingsCheckNow = "settings.checkNow"

    // MARK: - Supported version
    //
    // The sentences a remotely configured version policy renders. Two surfaces
    // and one vocabulary: below the minimum the product does not run and this
    // copy is the whole window; below the recommendation it is one dismissible
    // line above a product that works normally.
    //
    // The update ACTION has two labels because it has two mechanisms — Sparkle
    // in the direct build, the App Store in the other — and a button that said
    // "Update Now" and opened the App Store would be describing an install this
    // app cannot perform.

    case updateRequiredTitle = "update.requiredTitle"
    /// %1$@ the running version, %2$@ the minimum required, %3$@ the newest
    /// published. All three are digits, never translated.
    case updateRequiredBody = "update.requiredBody"
    case updateRecommendedTitle = "update.recommendedTitle"
    /// %1$@ the running version, %2$@ the newest published.
    case updateRecommendedBody = "update.recommendedBody"
    case updateActionUpdate = "update.actionUpdate"
    case updateActionOpenAppStore = "update.actionOpenAppStore"
    case updateActionQuit = "update.actionQuit"
    case updateActionDismiss = "update.actionDismiss"

    /// The Share extension is registered by installing the app but is OFF until
    /// the user enables it — macOS ships every third-party sharing extension
    /// disabled. Without saying so, the feature is invisible and looks broken.
    case settingsShareExtension = "settings.shareExtension"
    case settingsShareExtensionBody = "settings.shareExtensionBody"
    case settingsOpenExtensionSettings = "settings.openExtensionSettings"
    /// %1$@ marketing version, %2$@ build number. Both are digits, never
    /// translated; the key exists so a language can order the two around them.
    case settingsVersion = "settings.version"

    case quitTitle = "quit.title"
    case quitBody = "quit.body"
    case quitLocalTextTitle = "quit.localTextTitle"
    case quitLocalTextBody = "quit.localTextBody"
    case quitTransferAndLocalTextBody = "quit.transferAndLocalTextBody"
    case quitNow = "quit.now"
    case quitStay = "quit.stay"

    // MARK: - Menu bar

    /// %1$@ plan name, %2$@ traffic used.
    case menubarPlanUsage = "menubar.planUsage"
    case menubarLoadingAccount = "menubar.loadingAccount"
    case menubarSigningIn = "menubar.signingIn"
    case menubarSignedInUnreachable = "menubar.signedInUnreachable"
    /// %@ — the account's email address, never translated.
    case menubarEmailUnverified = "menubar.emailUnverified"
    case menubarPendingDeletion = "menubar.pendingDeletion"
    case menubarNotSignedIn = "menubar.notSignedIn"
    case menubarResumeNearby = "menubar.resumeNearby"
    case menubarPauseNearby = "menubar.pauseNearby"
    case menubarOpenToSeeTransfer = "menubar.openToSeeTransfer"
    case menubarOpen = "menubar.open"
    /// %1$@ and %2$@ are the literal diagnostic tokens `ok` / `FAILED`.
    case menubarCoreStatus = "menubar.coreStatus"
    case menubarQuit = "menubar.quit"

    // MARK: - Background receive status

    case nearbyStatusOff = "nearby.status.off"
    case nearbyStatusPaused = "nearby.status.paused"
    case nearbyStatusJoining = "nearby.status.joining"
    case nearbyStatusReady = "nearby.status.ready"
    case nearbyStatusReconnecting = "nearby.status.reconnecting"
    case nearbyStatusReceivingFiles = "nearby.status.receivingFiles"
    case nearbyStatusMessageSession = "nearby.status.messageSession"

    // MARK: - Account states
    //
    // Shared: the macOS Account destination and the iOS Account tab both render
    // these. The two keys that used to head this group — `content.haveLink` and
    // `content.nearbyOrCode` — were the old macOS root's two choices, and left
    // with the root picker they labelled.

    case contentAccountLoadFailed = "content.accountLoadFailed"
    case contentCheckEmailTitle = "content.checkEmailTitle"
    /// %@ — the account's email address.
    ///
    /// Says *come back here* rather than "open relayium.com": the link in the
    /// email is the only web step in the flow, and the app is where the session
    /// is created afterwards.
    case contentCheckEmailBody = "content.checkEmailBody"
    /// The action on the check-email screen. It replaces `content.openRelayium`,
    /// which sent the user to a website to compensate for the app having no way
    /// to ask for another email — which it now has.
    case contentResendVerification = "content.resendVerification"
    /// The request is in flight. Labelled, for the same reason every other busy
    /// state in the app is: a bare spinner reads as nothing to VoiceOver.
    case contentResendVerificationBusy = "content.resendVerificationBusy"
    /// What a 200 from the resend endpoint actually establishes: the server
    /// accepted the request. It answers 200 whether or not it sent anything (see
    /// `AccountClient.resendVerification`), so the copy claims acceptance and
    /// names the spam folder rather than promising a delivery it cannot observe.
    case contentResendVerificationSent = "content.resendVerificationSent"
    case contentPendingDeletionTitle = "content.pendingDeletionTitle"
    /// %@ — the purge date.
    case contentPendingDeletionBody = "content.pendingDeletionBody"
    case contentReactivate = "content.reactivate"
    case contentBackToSignIn = "content.backToSignIn"
    /// **No longer a tab, and kept deliberately.**
    ///
    /// Opening a stored link was one of iOS's five tabs until 0.3.0, when it
    /// became what it had always been in product terms — something the OS hands
    /// this app, from a verified Universal Link or an Account stored-file row,
    /// rather than somewhere a person sets out to go. `IOSSurface.browseable`
    /// records that decision and the screen is now presented over whichever
    /// surface the user was on, keeping its own `download.heading` title.
    ///
    /// The key stays because the decision is reversible and the translation is
    /// done; it renders nowhere today. macOS never rendered it: `nav.*` names
    /// that shell's five sidebar destinations, and `nav.storedReceive` is the
    /// title its equivalent screen carries.
    case tabReceive = "tab.receive"
    /// The iOS send tab. A third register again: `upload.heading` ("Send files")
    /// is a screen title and `common.send` is the button that starts a transfer,
    /// while this names a place in the tab bar.
    case tabSend = "tab.send"
    case tabAccount = "tab.account"
    case tabDirect = "tab.direct"
    /// The iOS Device Inbox tab.
    ///
    /// A third register again, and a shorter one than `inbox.title` on purpose:
    /// *Device Inbox* is the screen's name and the iPad sidebar row's, and it
    /// does not fit under a tab-bar glyph at the accessibility text sizes this
    /// app supports. The two are the same feature and are allowed to be, in the
    /// way `tab.send` and `upload.heading` already are.
    case tabDeviceInbox = "tab.deviceInbox"

    // MARK: - Navigation
    //
    // The macOS sidebar. Five rows, all visible at once, each with a one-line
    // subtitle — so what a destination does is readable before it is opened
    // rather than after. The subtitles are also the rows' accessibility hints,
    // which is why each one is a sentence and not a fragment.
    //
    // They are also, since the page headings went, the ONLY place a destination
    // is named and explained. Nothing on the screen itself repeats them.

    /// Sidebar section: the two destinations where the other person is present.
    case navSectionDirect = "nav.sectionDirect"
    /// Sidebar section: the destinations that go through a stored link.
    case navSectionLinks = "nav.sectionLinks"
    /// Sidebar section: what this Mac itself does while nobody is watching it.
    /// A section of its own rather than a row under Links, because the Device
    /// Inbox is neither a link nor a conversation with somebody present — it is
    /// this machine as a destination.
    case navSectionDevice = "nav.sectionDevice"
    case navNearby = "nav.nearby"
    case navPairingCodeSubtitle = "nav.pairingCodeSubtitle"
    case navStoredSend = "nav.storedSend"
    case navStoredSendSubtitle = "nav.storedSendSubtitle"
    /// The Open a link screen's window title. **No subtitle key**, because it
    /// has no sidebar row: it is reached by a `relayium.com` download link the
    /// OS handed this app, not browsed to, so there is no row for a subtitle to
    /// explain.
    case navStoredReceive = "nav.storedReceive"
    /// The Device Inbox row's subtitle, and therefore its accessibility hint.
    /// It has no title key of its own: the row renders `inbox.title`, so the
    /// sidebar, the menu bar and the window title cannot end up calling one
    /// feature three things.
    case navDeviceInboxSubtitle = "nav.deviceInboxSubtitle"
    /// The iPad sidebar's Device Inbox subtitle, and therefore its
    /// accessibility hint.
    ///
    /// Separate from `nav.deviceInboxSubtitle` because that one makes two
    /// promises this platform cannot keep — *a folder you choose* and *works
    /// with the window closed*. Both are the macOS product; on iOS the folder is
    /// fixed and the receiver runs only while Relayium is open. A subtitle is
    /// the last thing somebody reads before committing to a destination, so it
    /// is the worst place for either claim.
    case navIOSDeviceInboxSubtitle = "nav.iosDeviceInboxSubtitle"
    case navAccount = "nav.account"
    case navAccountSubtitle = "nav.accountSubtitle"
    /// The sidebar list's accessibility label.
    case navA11ySections = "nav.a11ySections"
    /// Announced on the row whose destination is presenting a live session, so
    /// a VoiceOver user is not told to look for it on the wrong screen.
    case navA11yLiveSession = "nav.a11yLiveSession"
    /// The macOS LAN Transfer row: the other device is on this network.
    ///
    /// Its subtitle carries the limitation that rules the destination out —
    /// both sides have to be online at the same time — because that is what a
    /// person needs before committing to a live transport.
    case navLanTransfer = "nav.lanTransfer"
    case navLanTransferSubtitle = "nav.lanTransferSubtitle"
    /// The macOS Cross-network Transfer row: the other device is anywhere.
    ///
    /// Its subtitle has one more job than the others. The single question
    /// separating these two destinations is whether the devices must share a
    /// network, so this one says outright that they need not — and the screen
    /// repeats it in `crossNetwork.explain`, because a sidebar hint is not where
    /// somebody looks to confirm it.
    case navCrossNetwork = "nav.crossNetwork"
    case navCrossNetworkSubtitle = "nav.crossNetworkSubtitle"

    /// The Cross-network Transfer screen's own explanation, beside the pairing
    /// controls — the counterpart to `nearby.explain` on the LAN screen.
    case crossNetworkExplain = "crossNetwork.explain"

    /// Why a transfer screen's controls are inert.
    ///
    /// One `TransferPresence` arbitrates one session between the two transfer
    /// destinations, so the screen that does NOT own it has every control
    /// disabled. A greyed control with no stated reason is the dead end this
    /// app's design rules forbid, and it is a reason the user can act on: the
    /// sidebar marks the row the session is on.
    case transferBusyElsewhere = "transfer.busyElsewhere"

    // MARK: - The path a transfer travels (macOS and iOS)
    //
    // Six nouns and one accessibility name, shared by every Path Rail. They name
    // the two ends of a transfer and the encrypted middle, and NOTHING else:
    // there is deliberately no word here for "direct", "relayed", "peer to peer"
    // or "fast", because the client cannot prove any of them at the moment the
    // rail is drawn. Each one restates something the same screen already says in
    // full — the connection is encrypted (`session.checkMatchesBody`), the
    // stored copy is encrypted and unreadable to Relayium (`help.storedSend.*`),
    // the key rides in the link (`upload.keyKept`) — so the rail adds a shape
    // for a fact rather than a fact.
    /// The near end of a path, on macOS: the machine the window is open on.
    case pathThisMac = "path.thisMac"
    /// The same near end, on a platform where "this Mac" is a false sentence.
    ///
    /// A separate key rather than a rewrite of `path.thisMac`: that string is
    /// rendered by four shipped macOS rails, where naming the Mac is the more
    /// concrete truth, and changing it there is not this batch's to make. The
    /// two are the same role in different words, which is exactly what a second
    /// key is for.
    case pathThisDevice = "path.thisDevice"
    /// The far end of a live transfer. Deliberately not a name: before
    /// verification there is nothing this side can honestly call the peer.
    case pathOtherDevice = "path.otherDevice"
    /// The far end of a Device Inbox delivery, which is the user's own account
    /// rather than a second person.
    case pathYourAccount = "path.yourAccount"
    /// The middle of a live transfer. It says encrypted, and stops there: this
    /// build cannot tell a direct connection from a relayed one at draw time.
    case pathEncryptedConnection = "path.encryptedConnection"
    /// The middle of a stored transfer — a link, or a queued Device Inbox
    /// delivery. Both are ciphertext Relayium holds and cannot read.
    case pathEncryptedOnRelayium = "path.encryptedOnRelayium"
    /// The far end of a stored link, which is whoever holds the whole link and
    /// not an identity Relayium knows.
    case pathAnyoneWithLink = "path.anyoneWithLink"
    /// The rail's own accessibility name. Without it the stops read as loose
    /// fragments between the controls above and below them.
    case pathA11yRoute = "path.a11yRoute"

    // MARK: - Transfer surfaces (macOS)
    //
    // Two destinations, one connection method each, one live session between
    // them. The copy here carries one obligation the rest of the app does not:
    // the surfaces are unified per method and the shipped wire is not, so three
    // of these strings exist purely to say what a connection can and cannot
    // carry. They are deliberately plain about it — a user who is told
    // "messages need their own connection" can act; one who finds a composer
    // that silently does nothing cannot.
    //
    // The `workspace.` prefix is the namespace these strings shipped under and
    // is deliberately left alone: it names nothing on screen, and renaming
    // thirty keys across the shipped catalogs to rename a namespace is churn
    // with a translation-loss risk and no user-visible result.

    case workspaceSameNetworkHeading = "workspace.sameNetworkHeading"
    case workspacePairingHeading = "workspace.pairingHeading"
    /// **The pre-connect staging section's copy, now dormant with it.**
    ///
    /// `TransferStagingSection` is the only thing that rendered these and it is
    /// constructed by nobody: "Files and folders" is exactly the lane-shaped
    /// heading a connect-first Pairing surface must not show. Retained with the
    /// section itself, for the same reason.
    case workspaceStagingHeading = "workspace.stagingHeading"
    /// Said the quiet part: nothing has to be chosen before connecting. It is
    /// now the structure rather than a caption.
    case workspaceStagingOptional = "workspace.stagingOptional"
    case workspaceDropHint = "workspace.dropHint"
    /// **The one verb on a chosen same-network device, and its hint.**
    ///
    /// macOS is connect-first: the screen opens the connection and what it
    /// carries is chosen inside the session. So there is one action here where
    /// there were two, and it names the only thing this screen does.
    case workspaceConnectToDevice = "workspace.connectToDevice"
    case workspaceConnectToDeviceHint = "workspace.connectToDeviceHint"
    /// **Retired from macOS, still defined.**
    ///
    /// These four labelled the pre-connect pair — `Send a message` prominent,
    /// `Send files` gated on a staged batch — and the staging hint that pointed
    /// at the batch. macOS renders none of them since the transfer screens became
    /// connect-first; `nearby.addFilesHint` and `nearby.selectionSendHint` are
    /// still iOS's, which stages before connecting. Kept so a re-enable of
    /// pre-staging restores the copy rather than reinventing it, and so its
    /// translations are not discarded for a decision that may be revisited.
    case workspaceSendMessage = "workspace.sendMessage"
    /// The Workspace's own version of `nearby.addFilesHint`, which says
    /// "above" — true on the iOS layout that still renders it, and false on the
    /// macOS layout it was written for.
    case workspaceAddFilesHint = "workspace.addFilesHint"
    case workspaceSendMessageHint = "workspace.sendMessageHint"
    case workspaceSendFiles = "workspace.sendFiles"
    /// **The two pairing-code actions, and there are only two.**
    ///
    /// They replace four — create a code for messages, create a code for files,
    /// join messages, join files — which asked the user to answer a question a
    /// pairing code does not carry. One code is minted for both; which legacy
    /// lane an older peer ends up on is decided from evidence once that peer
    /// exists (`LegacyLane.mode`), and on a current peer the question never
    /// arises at all.
    case workspaceCreatePairingCode = "workspace.createPairingCode"
    /// What the code is for, and where the work is chosen — after connecting,
    /// not before it.
    case workspaceCreatePairingCodeHint = "workspace.createPairingCodeHint"
    case workspaceConnectWithCode = "workspace.connectWithCode"
    /// **A connected file lane with nothing moving yet.**
    ///
    /// The legacy wire's `.transferring(0, 0)` means "cleared, and waiting to see
    /// whose manifest arrives first", which is where a connect-first session
    /// lands and where a receiver waits. Both halves have to be said: nothing is
    /// in flight, and either side may be the one that starts it.
    case workspaceSessionReadyToSend = "workspace.sessionReadyToSend"
    /// **A batch that was chosen while the session stopped being able to carry
    /// it.** The file picker is modal to the user, not to the connection, so the
    /// peer can start its own transfer, or the connection can end, between the
    /// press and the files coming back. `RealtimeSessionModel.sendNow` refuses
    /// rather than queueing — a legacy lane carries one batch — and these two
    /// say which of the two happened, because the alternative is the user's
    /// chosen files disappearing with nothing on screen about it.
    case workspaceSendRefusedBusy = "workspace.sendRefusedBusy"
    case workspaceSendRefusedUnavailable = "workspace.sendRefusedUnavailable"
    /// The bounded limitation, stated once before anything is connected.
    case workspaceOneConnectionNote = "workspace.oneConnectionNote"
    /// The same fact from inside a live session, per lane.
    case workspaceMessagesOnlyNote = "workspace.messagesOnlyNote"
    case workspaceFilesOnlyNote = "workspace.filesOnlyNote"
    /// **The action that makes the file-only note followable.**
    ///
    /// The note says a message needs a session of its own and that leaving this
    /// one is how you start it. On a connect-first pairing surface there was no
    /// way to do that: the code had been consumed by the file lane and nothing
    /// on the platform could start a message session over it. These two are that
    /// route, offered where the note is and only where the same rendezvous can
    /// actually be re-entered.
    case workspaceStartMessageSession = "workspace.startMessageSession"
    case workspaceStartMessageSessionHint = "workspace.startMessageSessionHint"
    /// The one exit from a live or terminal session, whichever route opened it.
    case workspaceLeaveSession = "workspace.leaveSession"
    /// A pairing-code session has no roster label to snapshot, so it says how
    /// the peer was reached rather than inventing a name for them.
    case workspaceSessionWithCode = "workspace.sessionWithCode"

    // MARK: - The unified link
    //
    // Copy for a `link/1` session: ONE connection carrying messages and repeated
    // file/folder batches behind ONE verification. Every string here is reachable
    // only while such a link is live or has just ended — a legacy session keeps
    // the one-lane notes above, and the two sets are never on screen together.

    /// The composer's placeholder. Present from the moment the link opens,
    /// because pressing Send is what opens the conversation.
    ///
    /// A placeholder and NOT a name: the editor it sits over carries
    /// `link.composerLabel`, and a placeholder that doubled as the accessible
    /// name would disappear from VoiceOver the moment somebody typed.
    case linkComposerPlaceholder = "link.composerPlaceholder"
    /// The multiline editor's accessible name.
    case linkComposerLabel = "link.composerLabel"
    case linkSend = "link.send"
    /// Under the composer: the two file verbs, side by side with it rather than
    /// behind a mode.
    case linkSendFile = "link.sendFile"
    case linkSendFolder = "link.sendFolder"
    /// The claim the whole batch exists to make, stated once inside a live link.
    case linkOneConnectionNote = "link.oneConnectionNote"
    /// While the peer is being asked to accept the first message.
    case linkWaitingForPeer = "link.waitingForPeer"
    /// The peer declined messages. The draft is handed back, not lost.
    case linkMessagesDeclined = "link.messagesDeclined"
    /// A command arrived before the link could take it.
    case linkNotReady = "link.notReady"
    //
    // There is no copy here for an incoming conversation request, and that is
    // the point: entering a link and comparing its digits IS the consent, so a
    // request on a verified link is admitted rather than asked about. See
    // `LinkWorkspaceModel.admitConversation`.

    /// The one verification boundary, and the promise that it is the only one.
    case linkVerifyTitle = "link.verifyTitle"
    case linkVerifyBody = "link.verifyBody"
    case linkVerifyMatches = "link.verifyMatches"
    case linkVerifyDiffers = "link.verifyDiffers"
    /// What is being held while the digits are unanswered.
    case linkVerifyHoldingFiles = "link.verifyHoldingFiles"

    /// Connection states, each naming what the user can do next.
    case linkConnecting = "link.connecting"
    case linkRequesting = "link.requesting"
    case linkOpenWith = "link.openWith"
    /// The room socket is gone but the link is not. Truthful about both halves.
    ///
    /// Two keys for one fact, because the shipped English names the machine —
    /// "This Mac left the discovery room" — and that sentence is simply false on
    /// an iPhone. Same split, same reason, as `nearby.savedToDownloads` versus
    /// `nearby.savedToAppFolder`. `LinkEndingCopy.signalingLost` picks.
    case linkSignalingLost = "link.signalingLost"
    case linkSignalingLostIOS = "link.signalingLostIOS"

    /// Terminal reasons. One per observed transition, never a guess.
    case linkEndedRefused = "link.endedRefused"
    case linkEndedTimedOut = "link.endedTimedOut"
    /// This device is already busy with another session — and it names the
    /// device, so it splits per platform for the reason above.
    case linkEndedUnavailable = "link.endedUnavailable"
    case linkEndedUnavailableIOS = "link.endedUnavailableIOS"
    case linkEndedFailed = "link.endedFailed"
    case linkEndedClosed = "link.endedClosed"
    case linkEndedVerificationRejected = "link.endedVerificationRejected"
    case linkEndedRoomLost = "link.endedRoomLost"
    /// A relayed link reached the bound its TURN credential stated. Not a
    /// failure: the allocation the server issued has a lifetime, and the remedy
    /// is a new code rather than a retry that would end the same way.
    case linkEndedRelayExpired = "link.endedRelayExpired"
    case linkEndedRoomUnavailable = "link.endedRoomUnavailable"
    /// The last few minutes of a relayed link, said once while it still works.
    case linkRelayExpiringSoon = "link.relayExpiringSoon"

    /// The transfer list inside a link.
    case linkTransfersHeading = "link.transfersHeading"
    case linkBatchOffered = "link.batchOffered"
    case linkBatchQueued = "link.batchQueued"
    case linkBatchTransferring = "link.batchTransferring"
    case linkBatchFinished = "link.batchFinished"
    case linkBatchReceived = "link.batchReceived"
    case linkBatchFailed = "link.batchFailed"
    case linkBatchArmed = "link.batchArmed"
    case linkAcceptFiles = "link.acceptFiles"
    case linkDeclineFiles = "link.declineFiles"
    /// The whole conversation is local to this window and goes when it does.
    case linkHistoryIsLocal = "link.historyIsLocal"

    // MARK: - the iOS unified workspace
    //
    // The keys the iOS surface needs and macOS does not. Everything the two
    // screens genuinely share — the composer, the verify strip, the nine
    // endings, the six batch states — is reused from above rather than
    // duplicated with an `IOS` suffix.

    /// What backgrounding took away, when what it took was a link.
    ///
    /// Separate from `direct.interrupted`, which names a *direct session* and a
    /// partly received file. A link that ends takes the conversation too, and
    /// this app keeps no copy of that anywhere, so the shipped sentence would be
    /// right about the mechanism and wrong about the loss.
    case linkInterrupted = "link.interrupted"
    /// The one verb on a chosen device that announced exact `link/1`.
    case linkConnectToDevice = "link.connectToDevice"
    /// What that one verb will produce, said before it is pressed.
    case linkConnectToDeviceHint = "link.connectToDeviceHint"
    /// The heading over the conversation on a screen that also lists transfers.
    case linkConversationHeading = "link.conversationHeading"
    /// Nothing has been said yet. An empty transcript with no explanation reads
    /// as a conversation that failed to load.
    case linkConversationEmpty = "link.conversationEmpty"
    /// Where an inbound link batch lands on this platform. iOS has no folder
    /// picker for a download, so the destination is fixed and named.
    case linkSavedToAppFolder = "link.savedToAppFolder"
    /// The iOS file verb. One picker, both kinds, because iOS's document browser
    /// already offers folders inside the same sheet — macOS's two verbs exist
    /// because `NSOpenPanel` has to be told which it is opening.
    case linkSendFilesOrFolders = "link.sendFilesOrFolders"
    /// Leaving is what ends the connection, and it says what goes with it.
    case linkLeaveConnection = "link.leaveConnection"
    /// VoiceOver's name for the transfer list, which is a container of rows.
    case linkA11yTransfers = "link.a11yTransfers"
    /// VoiceOver's name for the conversation.
    case linkA11yConversation = "link.a11yConversation"

    // MARK: - Capability gates
    //
    // What `CapabilityGateView` renders when a feature genuinely needs an
    // account. Each body names the REAL server-side reason — an account pays for
    // stored bytes, an account pays for the relayed traffic a minted code
    // reserves — and each ends by naming the half that needs no account, because
    // the most damaging thing the old shell did was imply the whole product did.
    // That final clause is load-bearing and is asserted in both shipped
    // languages.

    case gateSendLinkTitle = "gate.sendLinkTitle"
    case gateSendLinkBody = "gate.sendLinkBody"
    case gateCreateCodeTitle = "gate.createCodeTitle"
    case gateCreateCodeBody = "gate.createCodeBody"
    /// Selects the Account destination. Distinct from `login.signIn`, which
    /// submits the form once the user is already looking at it.
    case gateSignIn = "gate.signIn"
    case gateCreateAccount = "gate.createAccount"
    /// Selects the Account destination for a user who already has an account and
    /// something to finish there — verifying an address, chiefly. Distinct from
    /// `gate.signIn`, which promises a form, and from `content.openRelayium`,
    /// which promised a website and no longer exists.
    case gateOpenAccount = "gate.openAccount"

    // MARK: - Sign in and create account
    //
    // One form, two modes. Registration happens IN THE APP against
    // `POST /api/auth/register`; the only web step in the flow is the link in
    // the verification email, which is the server's own confirmation endpoint.

    case loginEmail = "login.email"
    case loginPassword = "login.password"
    /// Mode-specific heading and explanation above the one account-access form.
    /// These make the screen explain the value of an account rather than
    /// presenting four unexplained fields as the whole product experience.
    case loginSignInTitle = "login.signInTitle"
    case loginSignInBody = "login.signInBody"
    case loginRegisterTitle = "login.registerTitle"
    case loginRegisterBody = "login.registerBody"
    /// The optional name field, offered only in create-account mode. Marked
    /// optional in the label itself, because a form that refuses a submission
    /// over a field nobody said was required is the more expensive mistake.
    case loginDisplayName = "login.displayName"
    case loginConfirmPassword = "login.confirmPassword"
    case loginSignIn = "login.signIn"
    /// A sign-in in flight, for the same reason as `account.restoring`.
    case loginSigningIn = "login.signingIn"
    /// A registration in flight. Separate from `login.signingIn` because they
    /// are different operations with different outcomes — this one ends on the
    /// check-email screen, never on an account.
    case loginCreatingAccount = "login.creatingAccount"
    /// The macOS browser device flow.
    ///
    /// It used to be labelled "Sign in with Apple", which was a claim about a
    /// mechanism the macOS app does not implement: it opens relayium.com in a
    /// sheet and polls `/api/cli/device/*` for an approval. The wording now
    /// names what actually happens.
    ///
    /// iOS ships the real system Apple button (`SignInView`) AND, since A17, the
    /// same browser device flow under this key, for accounts that have neither
    /// a password nor an Apple ID. The macOS app still cannot: a Developer ID build
    /// cannot carry `com.apple.developer.applesignin`, so the honest control on
    /// that platform stays a browser sign-in until a Mac App Store track exists.
    case loginBrowserSignIn = "login.browserSignIn"
    /// The submit button in create-account mode.
    case loginCreateAccount = "login.createAccount"
    /// The control that switches the form from sign-in into create-account mode.
    /// A different register from the button it reveals, so the two do not read as
    /// two ways to do the same thing.
    case loginNeedAccount = "login.needAccount"
    /// The form's own refusals, checked before any request goes out. There is no
    /// key for the password rule: it is the server's rule, so both sides say it
    /// through `error.account.passwordTooShort`.
    case loginErrorEmailMissing = "login.errorEmailMissing"
    case loginErrorPasswordsDiffer = "login.errorPasswordsDiffer"
    /// Separates the email/password form from Sign in with Apple.
    ///
    /// One word, and it is in the catalog rather than a literal because it is
    /// the shortest kind of copy that goes wrong silently: an English "or" in
    /// the middle of an Arabic screen. There is deliberately no key for the
    /// Apple button's own label — the system button carries Apple's wording,
    /// already localized and already correct for sign-in versus sign-up, and
    /// re-titling it would be both a guideline violation and a translation we
    /// would then own.
    case loginAppleDivider = "login.appleDivider"

    // MARK: - Direct hub and verification setting

    case hubTransferType = "hub.transferType"
    case hubFiles = "hub.files"
    case hubText = "hub.text"
    case hubTransferTypeHint = "hub.transferTypeHint"
    case verifyToggle = "verify.toggle"
    /// The name of the group the toggle sits in. Short on purpose: a group
    /// caption says what the rows are about, and the row says what it does.
    case verifyHeading = "verify.heading"
    case verifyExplainWhat = "verify.explainWhat"
    case verifyExplainEncryption = "verify.explainEncryption"
    /// Names the disclosure the two `verify.explain*` paragraphs moved into on
    /// iOS. It is what stops a closed chevron from being an unlabelled control
    /// over an explanation nobody can guess the subject of.
    case verifyHowItWorks = "verify.howItWorks"

    // MARK: - Single-session presence
    //
    // Nearby and Pairing code drive the SAME realtime models, so exactly one of
    // them presents a running session. These three are what the OTHER one says
    // instead of drawing a second copy of it with a second Cancel button. The
    // body names the reason rather than only the fact, because "already running"
    // on its own reads as a bug on the screen that is refusing to show it.

    case presenceBusyTitle = "presence.busyTitle"
    case presenceBusyBody = "presence.busyBody"
    /// Selects the destination that owns the session. Not a cancel and not a
    /// second Cancel — the whole point is that there is one of each.
    case presenceShowIt = "presence.showIt"

    // MARK: - Pairing-code file transfer

    case directSendHeading = "direct.sendHeading"
    case directCreateCode = "direct.createCode"
    case directReceiveHeading = "direct.receiveHeading"
    case directCreatingCode = "direct.creatingCode"
    case directGiveCode = "direct.giveCode"
    case pairingJoinLink = "pairing.joinLink"
    case pairingLinkCopied = "pairing.linkCopied"
    case pairingCodeExpiryNote = "pairing.codeExpiryNote"
    /// %@ — the live countdown, `4:32`.
    ///
    /// It replaces a static clock time as the code's own deadline line. The
    /// static one was true and unusable for what a person does with a pairing
    /// code — read it out to somebody on the phone — because it never said
    /// whether the digits still being dictated were worth anything.
    case pairingCodeExpiresIn = "pairing.codeExpiresIn"
    /// Said the moment the deadline passes, in place of the countdown.
    case pairingCodeExpired = "pairing.codeExpired"
    /// The one action an expired code offers, and it mints rather than merely
    /// returning to the screen that mints.
    case pairingNewCode = "pairing.newCode"
    case directScanOnPhone = "direct.scanOnPhone"
    case directWaitingForDevice = "direct.waitingForDevice"
    case directChooseFilesFirst = "direct.chooseFilesFirst"
    case directModeMatchHint = "direct.modeMatchHint"
    /// Sits with the join field, which is rendered and enabled identically
    /// signed out. Only minting a code is gated, and only because the code's
    /// owner is billed for the relay capacity it reserves.
    case directJoinNoAccountNeeded = "direct.joinNoAccountNeeded"

    // MARK: - Reading the join link off the other screen (iOS)
    //
    // The sending device already draws its code as a QR join link. These are the
    // other end of that: a camera that reads one back into the six-digit field.
    //
    // Two things every sentence here has to keep true, because both are product
    // decisions rather than wording:
    //
    //  1. **A scan fills the field. It never joins.** The digits land where a
    //     typed code lands, and the user still presses Join. So the success line
    //     says what was filled in and what is left to do, rather than announcing
    //     a transfer.
    //  2. **Every refusal leaves typing available.** Denied, restricted, no
    //     camera and a capture failure are four different true statements, and
    //     each one names the six-digit field as the way through. A single
    //     "camera unavailable" would be wrong three times out of four and would
    //     leave the reader with no next action.

    /// The control that opens the scanner, beside the six-digit field.
    case pairingScanCode = "pairing.scanCode"
    /// The scanner sheet's own title.
    case pairingScanTitle = "pairing.scanTitle"
    /// Under the viewfinder, while the camera is running.
    case pairingScanHint = "pairing.scanHint"
    /// The viewfinder itself has no text, so this is what VoiceOver reads in
    /// place of an unlabelled rectangle of live video.
    case pairingScanViewfinderLabel = "pairing.scanViewfinderLabel"
    /// Between the tap and the system's answer.
    case pairingScanRequesting = "pairing.scanRequesting"
    /// The user, or this device's management, said no. Four distinct causes,
    /// four sentences — see the note above.
    case pairingScanDeniedTitle = "pairing.scanDeniedTitle"
    case pairingScanDeniedBody = "pairing.scanDeniedBody"
    case pairingScanRestrictedBody = "pairing.scanRestrictedBody"
    /// The heading over the two states that are about the hardware rather than
    /// about permission. "Camera access is off" would be a false diagnosis on a
    /// device that has no camera to grant.
    case pairingScanUnavailableTitle = "pairing.scanUnavailableTitle"
    case pairingScanUnavailableBody = "pairing.scanUnavailableBody"
    case pairingScanFailedBody = "pairing.scanFailedBody"
    /// Deep-links to this app's own Settings page. Only offered for `denied`,
    /// which is the one of the four a person can actually change.
    case pairingScanOpenSettings = "pairing.scanOpenSettings"
    /// A QR code was read and it was not a Relayium join code. Says that
    /// nothing was changed, because the six digits already typed are the thing
    /// a silent refusal would appear to have eaten.
    case pairingScanRejected = "pairing.scanRejected"
    /// After a good scan, beside the filled field. It names the remaining step
    /// on purpose: this product never joins a session the user did not press
    /// Join for.
    case pairingScanFilled = "pairing.scanFilled"

    // MARK: - Direct, positioned and bounded (iOS)

    /// The honest limit of a peer-to-peer transfer, said where the user is
    /// deciding rather than after they have waited: both devices hold the
    /// connection, so a large file is slower and does not survive either of them
    /// leaving the app. The stored Send tab is the answer for that case, and
    /// this names it rather than leaving the user to infer it.
    case directLargeFilesTitle = "direct.largeFilesTitle"
    case directLargeFilesBody = "direct.largeFilesBody"
    case directOpenSend = "direct.openSend"
    /// Rendered while a transfer is actually moving. Distinct from
    /// `upload.keepOpen`, which is about one device and one upload.
    case directKeepBothOpen = "direct.keepBothOpen"
    /// What `ForegroundSessionCoordinator` says after ending a session the app
    /// could not carry into the background. Never an API name.
    case directInterrupted = "direct.interrupted"

    // MARK: - Live file session

    case sessionConnecting = "session.connecting"
    case sessionCheckMatches = "session.checkMatches"
    case sessionCheckMatchesBody = "session.checkMatchesBody"
    case sessionTheyMatch = "session.theyMatch"
    case sessionTheyDontMatch = "session.theyDontMatch"
    case sessionFilesSent = "session.filesSent"
    case sessionFilesReceived = "session.filesReceived"
    case sessionTransferProgress = "session.transferProgress"
    case sessionInvalidFileList = "session.invalidFileList"
    case sessionPeerDisconnected = "session.peerDisconnected"

    // MARK: - Stored upload

    case uploadHeading = "upload.heading"
    case uploadDropHint = "upload.dropHint"
    /// The empty state of the stored-send selection, whose explanation is
    /// `upload.dropHint` — the drop zone below it is the way out, so this names
    /// the state and the hint names the action rather than one string trying to
    /// do both.
    case storedSendIdleTitle = "storedSend.idleTitle"
    case uploadReady = "upload.ready"
    case uploadLinkReady = "upload.linkReady"
    case uploadSendAnother = "upload.sendAnother"

    // The CLI equivalent of a finished stored send, which the web has shown
    // since this feature existed and the Mac app had not.
    //
    // The warning is not decoration. Unquoted, everything from `#` onwards is a
    // shell comment, so pasting the bare link runs a command with the key
    // removed and fails complaining about something else — and the command, once
    // run, is written to a history file with the key in it.
    case storedSendCliHeading = "storedSend.cliHeading"
    case storedSendCliCopy = "storedSend.cliCopy"
    case storedSendCliWarning = "storedSend.cliWarning"
    case storedSendCliDocs = "storedSend.cliDocs"
    case uploadExpiresAfter = "upload.expiresAfter"
    case uploadBurnAfterRead = "upload.burnAfterRead"
    case uploadUnlimited = "upload.unlimited"
    case uploadSingleDownload = "upload.singleDownload"
    case uploadLimited = "upload.limited"
    case uploadLimitUnknown = "upload.limitUnknown"
    case uploadRetentionHours = "upload.retentionHours"
    /// The foreground-only truth, rendered while an upload is in flight.
    ///
    /// R3-G changed what this has to say. There is still no background
    /// `URLSession` and iOS still stops the process when the user leaves — but
    /// the bytes are now staged on this device, so reopening the app offers to
    /// carry on. Both halves have to be in the sentence: a limitation the app
    /// stays silent about is one the user discovers by losing a transfer, and a
    /// recovery it stays silent about is one they never use.
    case uploadKeepOpen = "upload.keepOpen"
    /// Mac uploads stop when the app closes; reopening offers explicit
    /// recovery from its saved ciphertext, without a background upload service.
    case uploadMacKeepOpen = "upload.macKeepOpen"
    /// Uncertain completion never authorizes another upload.
    case uploadRecoveryUnconfirmed = "upload.recoveryUnconfirmed"
    case uploadRecoveryUnavailable = "upload.recoveryUnavailable"
    case uploadRecoveryStateWriteFailed = "upload.recoveryStateWriteFailed"
    case uploadDiscardConfirmTitle = "upload.discardConfirmTitle"
    case uploadDiscardConfirmBody = "upload.discardConfirmBody"
    /// Copying/sealing into this app's own storage before any upload.
    case uploadPreparing = "upload.preparing"
    /// Checking local disk and Keychain for an interrupted stored upload.
    case uploadCheckingRecovery = "upload.checkingRecovery"
    /// The heading of the offer made for a job that stopped.
    case uploadInterruptedTitle = "upload.interruptedTitle"
    /// %1$@ files, %2$@ size — what is waiting, and where it lives.
    case uploadInterruptedBody = "upload.interruptedBody"
    /// The reason it stopped, when there is one. %@ — the failure sentence.
    case uploadInterruptedReason = "upload.interruptedReason"
    case uploadResume = "upload.resume"
    /// Destructive: it deletes this device's copy of the user's files.
    case uploadDiscard = "upload.discard"
    /// The server dropped an idle session, so the upload starts over. Named
    /// because the progress bar is about to return to zero.
    case uploadRestarting = "upload.restarting"
    /// What a running upload is doing beside the bytes-sent bar
    /// (`UploadActivity`). The bar counts bytes that LEFT this device; these say
    /// whether the server has confirmed them, so a wait is not read as a hang.
    case uploadActivityOpeningSession = "upload.activity.openingSession"
    case uploadActivitySending = "upload.activity.sending"
    /// Every byte of the current part has left; the server has not confirmed.
    case uploadActivityAwaitingConfirmation = "upload.activity.awaitingConfirmation"
    case uploadActivityCheckingOffset = "upload.activity.checkingOffset"
    /// A failed or empty answer; retrying from what the server already holds.
    case uploadActivityWaitingToRetry = "upload.activity.waitingToRetry"
    case uploadActivityFinalizing = "upload.activity.finalizing"
    /// The upload finished but its staged copy could not be removed. Never a
    /// failed upload — the link works — and never silent either.
    case uploadCleanupFailed = "upload.cleanupFailed"
    case uploadKeyKept = "upload.keyKept"
    /// %@ — the stored-link-key failure sentence this warning leads with.
    case uploadKeyWarning = "upload.keyWarning"
    /// %@ — a user's own file name, never translated.
    case uploadFileTooLarge = "upload.fileTooLarge"

    // MARK: - The iOS Send tab
    //
    // The gate above the send flow, and the two picker sources beneath it. The
    // gate exists because sending genuinely needs an account and receiving
    // genuinely does not, so each body says that asymmetry out loud rather than
    // leaving a greyed-out button to imply the whole product is gated.

    /// There is no existing "this needs an account" string: the account tab's
    /// copy is about *signing in*, which is the remedy, not the reason.
    case sendAccountTitle = "send.accountTitle"
    /// Names the honest asymmetry — uploads go to your account, receiving a link
    /// never needs one.
    case sendAccountBody = "send.accountBody"
    /// Selects the Account tab. It has never opened a browser, and now nothing
    /// on the account path does: `content.openRelayium` — the key that did — is
    /// gone, replaced by in-app registration and `content.resendVerification`.
    /// `gate.openAccount` is its macOS counterpart.
    case sendOpenAccount = "send.openAccount"
    /// "Signed in, but the account did not load" is a different sentence from
    /// "you need an account", and telling this user to sign in would be false.
    case sendAccountUnavailableBody = "send.accountUnavailableBody"
    /// The Photos button. `common.chooseFilesOrFolders` is reused verbatim for
    /// the Files button beside it.
    case sendChoosePhotos = "send.choosePhotos"
    /// Staging copies bytes out of the photo library and takes time; a bare
    /// spinner says nothing to VoiceOver.
    case sendPreparingPhotos = "send.preparingPhotos"

    // MARK: - The iOS share extension, and the draft it hands over

    /// The extension's own title. It names the product because the sheet it
    /// appears in belongs to another app entirely.
    case shareHeading = "share.heading"
    /// The disclosure the whole surface exists for: the files are COPIED, on
    /// this device, and nothing leaves it until Send is pressed in Relayium.
    /// Both halves are load-bearing — a user who thinks the share sheet
    /// uploaded something has been misled about where their file is.
    case shareDisclosure = "share.disclosure"
    /// The one action, and it names what actually happens: a copy onto this
    /// device. It must not promise to open Relayium — a Share Extension is not
    /// an extension point Apple lets open its containing app.
    case shareContinue = "share.continue"
    /// %@ — how many files have been copied so far. A count rather than a
    /// percentage: a shared folder's size is not known until it has been walked.
    case shareCopying = "share.copying"
    /// The terminal success state. Both halves are load-bearing: the files are
    /// SAVED, on this device, and nothing has been uploaded — and the next step
    /// is the user opening Relayium themselves, because the extension cannot.
    case shareSavedTitle = "share.savedTitle"
    case shareSavedBody = "share.savedBody"
    /// The Send tab's heading for work that arrived from another app.
    case shareWaitingTitle = "share.waitingTitle"
    /// %@ — a pluralized file count, already formatted.
    case shareWaitingBody = "share.waitingBody"
    /// Stated on both surfaces, and true on both: a complete draft is never
    /// expired, deleted on a timer, or uploaded on its own.
    case shareStaysHere = "share.staysHere"
    case shareUse = "share.use"
    /// Signed out. The draft is still visible and still safe; what it cannot do
    /// is become an upload, because an upload belongs to an account.
    case shareSignedOutBody = "share.signedOutBody"
    /// Something else on the Send tab would be overwritten. Naming the reason,
    /// rather than a disabled button with no explanation.
    case shareBusyBody = "share.busyBody"

    case ttlOneHour = "ttl.oneHour"
    case ttlOneDay = "ttl.oneDay"
    case ttlThreeDays = "ttl.threeDays"
    case ttlSevenDays = "ttl.sevenDays"
    case ttlFourteenDays = "ttl.fourteenDays"
    /// %@ — a raw second count, for a retention value the server offers that
    /// this build has no name for.
    case ttlSeconds = "ttl.seconds"

    // MARK: - Stored download

    case downloadHeading = "download.heading"
    case downloadLinkPlaceholder = "download.linkPlaceholder"
    case downloadOpen = "download.open"
    /// %1$@ file count, %2$@ total size.
    case downloadManifestSummary = "download.manifestSummary"
    case downloadBurnNotice = "download.burnNotice"
    case downloadSave = "download.save"
    case downloadSavePanelPrompt = "download.savePanelPrompt"
    case downloadBadLink = "download.badLink"
    /// The download action where there is no folder picker to open.
    ///
    /// Separate from `download.save` rather than shared with it: macOS's `Save…`
    /// promises a panel, and on iOS the destination is already decided, so the
    /// ellipsis would be a lie about what the next tap does.
    case downloadReceive = "download.receive"
    /// Labelled status for the two waits. macOS shows a bare spinner beside a
    /// pane the user is already reading; a touch screen showing only a spinner
    /// says nothing, and VoiceOver reads nothing at all.
    case downloadResolving = "download.resolving"
    case downloadInProgress = "download.inProgress"
    /// Where the files actually are, said once, after they are there. The
    /// counterpart of macOS's "Reveal in Finder" for a platform whose file
    /// browser is a separate app.
    ///
    /// %@ — the route through the Files app, `Relayium/Received`, supplied by
    /// `ReceiveDestinationCopy.savedLocation()` from the same constants the
    /// destination failures name and isolated as a technical token. Interpolated
    /// rather than written into each translation because the receive folder sits
    /// one level below the app's own folder, and a sentence that spelled the
    /// route out was free to stop at `Relayium` — which is where the files are
    /// not.
    case downloadSavedLocation = "download.savedLocation"
    /// What the receive surface says before a link is pasted. The second
    /// sentence is the reason this destination needs nothing from the user but
    /// the link: the key travels in the fragment, which never leaves the client.
    /// It replaces an `EmptyView()` — literally what this state used to render.
    case downloadIdleHint = "download.idleHint"
    /// The third of the three "needs no account" lines, and the one that carries
    /// the most weight: receiving a stored link is the capability the old
    /// sign-in-first shell hid most completely. Its clause must survive
    /// translation in both shipped languages — it is the same sentence
    /// `gate.sendLinkBody` ends with, said where the capability actually is.
    case downloadNoAccountNeeded = "download.noAccountNeeded"

    // MARK: - Ephemeral text

    case textCreatingCode = "text.creatingCode"
    case textStartHeading = "text.startHeading"
    case textStartBody = "text.startBody"
    case textCreateCode = "text.createCode"
    case textGiveCode = "text.giveCode"
    case textConnecting = "text.connecting"
    case textCheckMatches = "text.checkMatches"
    case textCheckMatchesBody = "text.checkMatchesBody"
    case textWaitingAccept = "text.waitingAccept"
    /// %@ — the SAS, a technical token that is never translated.
    case textVerifiedPhrase = "text.verifiedPhrase"
    case textIncomingHeading = "text.incomingHeading"
    case textNothingDecrypted = "text.nothingDecrypted"
    case textSessionHeading = "text.sessionHeading"
    case textNoServerHistory = "text.noServerHistory"
    case textNoMessages = "text.noMessages"
    case textComposerLabel = "text.composerLabel"
    /// The keyboard contract, shown beside every Send button in the app rather
    /// than left to be discovered: plain Return is a newline, ⌘Return sends. One
    /// key, so the legacy composer and the unified link's cannot describe the
    /// same binding in two ways.
    ///
    /// The symbols are not translated — they are what is printed on the keys.
    case composerShortcutHint = "composer.shortcutHint"
    /// %1$@ draft byte count, %2$@ the limit.
    case textByteCounter = "text.byteCounter"
    case textClipboardNotice = "text.clipboardNotice"
    case textClipboardNoticeShort = "text.clipboardNoticeShort"
    case textClearHistory = "text.clearHistory"
    case textClearHistoryConfirmTitle = "text.clearHistory.confirmTitle"
    case textClearHistoryConfirmBody = "text.clearHistory.confirmBody"
    case textDiscardDraftConfirmTitle = "text.discardDraft.confirmTitle"
    case textDiscardDraftConfirmBody = "text.discardDraft.confirmBody"
    case textDiscardLocalContentConfirmTitle = "text.discardLocalContent.confirmTitle"
    case textDiscardLocalContentConfirmBody = "text.discardLocalContent.confirmBody"
    case textLocalHistoryHeading = "text.localHistoryHeading"
    case textLocalHistoryBody = "text.localHistoryBody"
    case textUnsentDraftHeading = "text.unsentDraftHeading"
    case textUnsentDraftBody = "text.unsentDraftBody"
    case textSent = "text.sent"
    case textReceived = "text.received"
    case textNotSent = "text.notSent"
    case textCopySentMessage = "text.copySentMessage"
    case textCopyReceivedMessage = "text.copyReceivedMessage"
    case textRefused = "text.refused"
    case textUnsupported = "text.unsupported"
    case textEnded = "text.ended"
    case textMessageTooLong = "text.messageTooLong"
    case textSendFailed = "text.sendFailed"
    case textSessionFailed = "text.sessionFailed"
    case textTooManyMessages = "text.tooManyMessages"
    case textSafetyLimits = "text.safetyLimits"

    // MARK: - Nearby pane

    /// The full mechanism paragraph: what the room is, why it usually but not
    /// always means the user's own network, and that nothing is scanned. On the
    /// narrow platform it is the body of a collapsed disclosure rather than the
    /// first thing on the screen — at the largest accessibility content sizes it
    /// alone filled several screens before any control could be reached.
    case nearbyExplain = "nearby.explain"
    /// The one claim that may never be a tap away: the roster is grouped by
    /// public address, and a carrier, VPN or shared gateway puts strangers on
    /// that address. Always visible, and short enough to stay that way.
    case nearbySafetySummary = "nearby.safetySummary"
    /// The disclosure's own title, which has to say what is behind it — a
    /// chevron labelled nothing is a control nobody opens.
    case nearbyHowItWorks = "nearby.howItWorks"
    /// A rescan of a roster that is already being listened for — the iOS
    /// residency refresh. **Not** the recovery for a listener that never
    /// started: that one begins receiving, so it is `nearbyStartReceiving`
    /// below and the two must not be swapped.
    case nearbyLookAgain = "nearby.lookAgain"
    /// The recovery offered when nearby receiving is off. It calls
    /// `LanDiscoveryModel.start()`, which opens the room socket and makes this
    /// device reachable, so it says so — this used to be `nearbyLookAgain`,
    /// which named a search and performed a subscription.
    case nearbyStartReceiving = "nearby.startReceiving"
    case nearbyResumeReceiving = "nearby.resumeReceiving"
    case nearbyPauseReceiving = "nearby.pauseReceiving"
    case nearbyPausedBody = "nearby.pausedBody"
    case nearbyListeningBody = "nearby.listeningBody"
    // Where an unsolicited transfer lands, which is the one part of the
    // listening explanation that is genuinely different per platform: macOS
    // writes to the user's Downloads folder, iOS into the app's own folder,
    // published through the Files app. One shared sentence would have to be
    // false somewhere, so the location is its own key and the paragraph above
    // keeps only what is true on both.
    case nearbySavedToDownloads = "nearby.savedToDownloads"
    case nearbySavedToAppFolder = "nearby.savedToAppFolder"
    case nearbyA11yReceiving = "nearby.a11yReceiving"

    // What this Mac IS on the network, which the receive surface could not say.
    //
    // Two questions somebody asks the moment the device they expect is missing
    // from the roster — "which of these is me?" and "am I even on the right
    // network?" — plus the two disclaimers without which the answers mislead.
    // The address list is read locally while listening and is never stored,
    // logged or transmitted, and rooms are grouped by the network path the
    // service observes rather than by anything shown here.

    /// The identity card's own title.
    case nearbyThisMacHeading = "nearby.thisMacHeading"
    /// Under the announced name, which is rendered as itself rather than
    /// interpolated into a sentence: the name IS the answer, and a sentence
    /// around it made the one readable fact on the card the smallest thing on
    /// it. Not the live system name either — renaming the Mac changes that and
    /// not what the room was told.
    case nearbyAnnouncedNameCaption = "nearby.announcedNameCaption"
    /// Under the live system name while receiving is off. It promises only the
    /// name the next room join will use; once joined, the socket snapshot above
    /// replaces it and remains the authoritative value other devices see.
    case nearbyConfiguredNameCaption = "nearby.configuredNameCaption"
    /// No peer id yet, so no name to show and no reachability to claim. Work is
    /// in flight and the only thing to do is wait.
    case nearbyIdentityAnnouncing = "nearby.identityAnnouncing"
    /// Nothing is listening, so no other device can see this Mac at all. The
    /// recovery is the Start receiving button below, which this points at rather
    /// than duplicating.
    case nearbyIdentityNotListening = "nearby.identityNotListening"
    case nearbyLocalAddressesHeading = "nearby.localAddressesHeading"
    /// %1$@ the address, %2$@ the interface it is on. Both technical values.
    case nearbyLocalAddressRow = "nearby.localAddressRow"
    case nearbyNoLocalAddresses = "nearby.noLocalAddresses"
    case nearbyAddressesPrivacyNote = "nearby.addressesPrivacyNote"
    case nearbyAddressesNotGroupingNote = "nearby.addressesNotGroupingNote"
    case nearbyA11yThisMac = "nearby.a11yThisMac"

    /// The whole state in one sentence, address included — what iOS renders,
    /// where the address can only be prose.
    case nearbyEmptyRoster = "nearby.emptyRoster"
    /// **The same state split in two, for the platform that can make the
    /// address a control.** macOS draws `relayium.com` as a real `Link` under
    /// these two lines, so neither of them may name it: the address would
    /// otherwise appear twice on one small card — once as text that looks
    /// clickable and is not, and once as the thing that is. Nothing renders
    /// both halves and the sentence above; iOS keeps the sentence.
    case nearbyEmptyRosterTitle = "nearby.emptyRosterTitle"
    /// Points at the link below it. "This address" rather than the address, for
    /// the reason above, and it keeps the part the sentence exists for: the
    /// page has to stay open, because closing it leaves the room.
    case nearbyEmptyRosterOpen = "nearby.emptyRosterOpen"
    /// The hint on that link. Its visible label is the address itself, which is
    /// an honest name and says nothing about what activating it does — and
    /// "opens" is the whole of what this one does: it hands the address to the
    /// system, which is the browser's job from there.
    case nearbyEmptyRosterOpenHint = "nearby.emptyRosterOpenHint"
    case nearbyNamesDisclaimer = "nearby.namesDisclaimer"
    case nearbyA11yDevices = "nearby.a11yDevices"
    case nearbyA11yChooseDevice = "nearby.a11yChooseDevice"
    /// %@ — the peer's own device name, never translated.
    case nearbySendTo = "nearby.sendTo"
    /// The name of the tab's primary task, on the card that holds all of it.
    ///
    /// The tab is a send surface with a passive receiver attached, and before
    /// this the two were one undifferentiated column: an explanation, a
    /// receiving status, a mode picker, a file chooser and a roster, each a peer
    /// of the others. Naming the task is what lets the receiving half be
    /// second without being hidden.
    case nearbySendTaskTitle = "nearby.sendTaskTitle"
    /// The first of the task's two acts. Both headings restate a fact the
    /// surface already relies on — choosing what to send and choosing who to
    /// send it to are separate, and only Send combines them — so they are
    /// structure rather than decoration.
    case nearbyWhatToSend = "nearby.whatToSend"
    /// The second act.
    case nearbyWhoToSend = "nearby.whoToSend"
    /// %@ — the snapshotted peer label shown throughout an admitted session.
    case nearbySessionWith = "nearby.sessionWith"
    case nearbySessionPeerDisclaimer = "nearby.sessionPeerDisclaimer"
    /// %@ — the selection summary sentence.
    case nearbySelectionSendHint = "nearby.selectionSendHint"
    case nearbyAddFilesHint = "nearby.addFilesHint"
    case nearbyTextIntent = "nearby.textIntent"
    case nearbyStartMessageSession = "nearby.startMessageSession"
    case nearbyAcceptanceNote = "nearby.acceptanceNote"
    case nearbyBackToDevices = "nearby.backToDevices"
    case nearbyLeavingClearsHistory = "nearby.leavingClearsHistory"
    case nearbyDeviceGone = "nearby.deviceGone"
    case nearbyAddFilesFirst = "nearby.addFilesFirst"
    case nearbyReconnecting = "nearby.reconnecting"
    case nearbyUnnamedDevice = "nearby.unnamedDevice"
    case nearbySetupFailed = "nearby.setupFailed"
    /// Both directions, stated once where the roster is. The code-less room
    /// mints nothing and `/api/ice` answers it STUN-only, so neither sending nor
    /// receiving here ever reaches the transport with a credential.
    case nearbyNoAccountNeeded = "nearby.noAccountNeeded"

    // MARK: - Nearby pane, the iOS transport
    //
    // **iOS does not join the code-less rendezvous room, so it may not render
    // the six sentences above that describe one.** Its Nearby tab is composed
    // through `RelayiumLocalPeerKit`: it publishes and browses exactly one
    // Bonjour service, `_relayium._tcp`, on the local link this device has
    // joined, and no server is asked who is nearby. Every claim the shared copy
    // makes about a public address, a carrier or VPN gateway putting strangers
    // on that address, a browser on the production host being a peer, or a
    // rendezvous to reconnect to, is therefore FALSE on that platform — which
    // is how a Release screenshot of the shipped tab came to state four things
    // the binary does not do.
    //
    // The Mac server list keeps its own copy. Local Mac discovery can reuse
    // the Bonjour explanation without promising access to a browser.
    //
    // Maintained in English and Simplified Chinese only, per the supported-
    // language policy; the frozen locales fall back to English rather than
    // gaining a seventh half-maintained translation of a claim about a wire.

    /// The always-visible iOS summary. Same job as `nearbySafetySummary` — the
    /// one thing that has to be read before a device is chosen — with the
    /// grouping that is actually true: everything on this local network, which
    /// on a café, hotel or office network includes strangers' devices.
    case nearbyIOSSafetySummary = "nearby.iosSafetySummary"
    /// The iOS mechanism paragraph, behind the same closed disclosure. Names the
    /// Bonjour service by the string the transport actually registers, states
    /// that nothing outside the network is asked, and says what cannot appear —
    /// a web browser does not publish this service and is not a peer here.
    case nearbyIOSExplain = "nearby.iosExplain"
    /// The iOS empty roster. The remedy is the Relayium app on the other device
    /// on this same network — never a page on the production host, which
    /// advertises no Bonjour service and can never join this roster.
    case nearbyIOSEmptyRoster = "nearby.iosEmptyRoster"
    /// What receiving allows on iOS, including the limit this platform actually
    /// has: the app claims no background mode, so
    /// `NearbyResidencyCoordinator` leaves the link on `.background` and the
    /// window in which an unsolicited transfer can arrive is the window in
    /// which the app is open.
    case nearbyIOSListeningBody = "nearby.iosListeningBody"
    /// What happens on the other end of an iOS Nearby send. The peer is another
    /// Relayium app on this link, not a browser, so the shared note's
    /// production-host sentence describes a device that cannot be there.
    case nearbyIOSAcceptanceNote = "nearby.iosAcceptanceNote"

    // A23-A25: an unrequested nearby connection asks first. One contiguous block.
    /// %@ — the asking device's peer-supplied roster label. Title of the prompt.
    case nearbyIncomingTitle = "nearby.incomingTitle"
    /// Why to accept only a recognised device, and that files still ask.
    case nearbyIncomingDetail = "nearby.incomingDetail"
    /// Shown only when accepting would clear text still on the ended page.
    case nearbyIncomingDiscardsText = "nearby.incomingDiscardsText"
    case nearbyIncomingAccept = "nearby.incomingAccept"
    case nearbyIncomingDecline = "nearby.incomingDecline"
    // End A23-A25.
    // A32: files the OS handed over wait instead of displacing a result or a session.
    /// Shell indicator for a batch staged without navigating, because the
    /// destination on screen holds a live transfer session.
    case storedSendFilesWaiting = "storedSend.filesWaiting"
    /// The indicator's one action: go to the send flow holding the batch.
    case storedSendFilesWaitingShow = "storedSend.filesWaitingShow"
    /// Beside a finished link or a failure: the waiting batch joins the next
    /// selection, never this result.
    case storedSendFilesWaitingNext = "storedSend.filesWaitingNext"
    // End A32.
    /// The iOS drop banner. There is no rendezvous to lose here — what dropped
    /// is the local link — so `LanDiscoveryModel` renders this key instead of
    /// `nearbyReconnecting` when `LocalNearbyEnvironment` composed it.
    case nearbyIOSReconnecting = "nearby.iosReconnecting"

    // MARK: - Drop zone, picker, received result, QR

    case dropA11yLabel = "drop.a11yLabel"
    case dropA11yHint = "drop.a11yHint"
    /// The invitation on a surface whose file affordance is a BUTTON, so the
    /// drop target has no dashed box of its own to announce it. It names the
    /// second half too — a drop stages, and Send is still pressed by hand.
    case dropSendHint = "drop.sendHint"
    /// A drag whose items could not all be decoded. Says that NOTHING was
    /// staged, because the failure mode this replaces staged the ones that
    /// worked and left the user to discover the gap after pressing Send.
    case dropRefusedUnreadable = "drop.refusedUnreadable"
    case pickerPrompt = "picker.prompt"
    case fileUnnamed = "file.unnamed"
    case receivedRevealInFinder = "received.revealInFinder"
    case receivedDragHint = "received.dragHint"
    case receivedA11yDragHint = "received.a11yDragHint"
    case qrA11yLabel = "qr.a11yLabel"

    // MARK: - Notifications

    case notifyTitleComplete = "notify.title.complete"
    case notifyTitleFailed = "notify.title.failed"
    case notifyTitleMessage = "notify.title.message"
    case notifyTitleIncoming = "notify.title.incoming"
    case notifyUploadReady = "notify.uploadReady"
    case notifyFilesDelivered = "notify.filesDelivered"
    case notifyTransferStopped = "notify.transferStopped"
    case notifyNewMessage = "notify.newMessage"
    case notifyIncomingFiles = "notify.incomingFiles"
    case notifyIncomingText = "notify.incomingText"
    case notifyIncomingFailed = "notify.incomingFailed"

    // MARK: - In-app subscription (Mac App Store build)
    //
    // The purchase surface the App Store build renders in place of the direct
    // build's link to the website. Every string here describes a state the
    // orchestration can actually reach; `AppleSubscriptionPresentation` is the
    // one place that chooses between them, and its tests walk this list.
    //
    // Prices are deliberately absent from this catalog. What a subscription
    // costs is the store's own localized answer for the caller's storefront, and
    // the only thing owned here is the sentence it is placed into.

    case subscriptionHeading = "subscription.heading"
    case subscriptionBody = "subscription.body"
    case subscriptionLoading = "subscription.loading"
    /// Nothing on sale: no live mapping for this build, or a store that knows
    /// none of the products there are. Not an error — nothing went wrong.
    case subscriptionNone = "subscription.none"
    /// An operator has closed this deployment's global App Store purchase gate.
    /// Distinct from `subscriptionNone`: that is a standing fact about what this
    /// build has to sell, this is a temporary one about the server, and the
    /// sentence has to say so — and say that nothing already paid for is
    /// affected, which is the second question a reader asks.
    case subscriptionPaused = "subscription.paused"
    case subscriptionSubscribe = "subscription.subscribe"
    /// The billing period as a label of its own, beside the tier's name. The
    /// two products of one tier are otherwise told apart only by their prices,
    /// and what is being chosen there is a commitment length.
    case subscriptionCycleMonthly = "subscription.cycleMonthly"
    case subscriptionCycleYearly = "subscription.cycleYearly"
    /// %1$@ storage, %2$@ monthly traffic — both already formatted by
    /// `L10n.bytes`, or the "Unlimited" word for a cap of 0. The FIGURES come
    /// from the server's own plan row; nothing in the app carries a copy of what
    /// a tier grants. Worded to match the web pricing page's own perks line, so
    /// the same tier reads the same way in a browser and in the app.
    case subscriptionEntitlements = "subscription.entitlements"
    /// The badge on the offer whose tier this account already holds.
    case subscriptionCurrent = "subscription.current"
    /// %@ — the store's own formatted price, never reformatted here.
    case subscriptionPriceMonthly = "subscription.priceMonthly"
    /// %@ — the store's own formatted price, never reformatted here.
    case subscriptionPriceYearly = "subscription.priceYearly"
    case subscriptionPurchasing = "subscription.purchasing"
    /// The gap between "Apple charged" and "Relayium recorded it". Named
    /// separately from `purchasing` because it is the interval in which nothing
    /// may be cancelled and nothing is lost if it fails.
    case subscriptionSubmitting = "subscription.submitting"
    case subscriptionRestoring = "subscription.restoring"
    case subscriptionRestore = "subscription.restore"
    case subscriptionNothingToRestore = "subscription.nothingToRestore"
    /// Ask to Buy, or a bank approval. No transaction exists yet.
    case subscriptionDeferred = "subscription.deferred"
    case subscriptionEffectImmediate = "subscription.effect.immediate"
    case subscriptionEffectRenewal = "subscription.effect.renewal"
    case subscriptionRenewalPending = "subscription.renewal.pending"
    case subscriptionGrace = "subscription.grace"
    case subscriptionBillingRetry = "subscription.billing.retry"
    case subscriptionAutoRenewOff = "subscription.auto_renew.off"
    case subscriptionPriceConsent = "subscription.price.consent"
    case subscriptionExpiredAttention = "subscription.expired.attention"
    case subscriptionErrorReconciliation = "subscription.error.reconciliation"
    case subscriptionCompleted = "subscription.completed"
    /// Opens the App Store's own subscription management — the only place an
    /// App Store subscription can be changed or cancelled.
    case subscriptionManage = "subscription.manage"
    case subscriptionManagedByApple = "subscription.managedByApple"
    /// The two legal links the purchase surface must carry, worded as the pages
    /// they open — Relayium's privacy policy and the terms the subscription is
    /// sold under. Each language uses the title its own copy of that page
    /// already has on relayium.com, so the label names the document the reader
    /// arrives at rather than a second name for it.
    case subscriptionPrivacy = "subscription.privacy"
    case subscriptionTerms = "subscription.terms"
    /// The four ways the server can refuse a purchase before one starts.
    case subscriptionBlockedByWeb = "subscription.blockedByWeb"
    case subscriptionBlockedByAdmin = "subscription.blockedByAdmin"
    case subscriptionBlockedByAppleApp = "subscription.blockedByAppleApp"
    case subscriptionBlockedByOther = "subscription.blockedByOther"
    case subscriptionErrorNotSignedIn = "subscription.errorNotSignedIn"
    case subscriptionErrorNetwork = "subscription.errorNetwork"
    case subscriptionErrorBusy = "subscription.errorBusy"
    case subscriptionErrorNotAccepted = "subscription.errorNotAccepted"
    case subscriptionErrorOtherAccount = "subscription.errorOtherAccount"
    case subscriptionErrorAlreadyLinked = "subscription.errorAlreadyLinked"
    /// Apple completed a second purchase which Relayium retained but could not
    /// attach while another Apple subscription is still live on the account.
    case subscriptionErrorAppleConflict = "subscription.errorAppleConflict"
    case subscriptionErrorNotReady = "subscription.errorNotReady"
    case subscriptionErrorWrongBuild = "subscription.errorWrongBuild"
    /// %@ — an HTTP status, isolated as a token.
    case subscriptionErrorServer = "subscription.errorServer"
    /// %@ — an error type name, isolated as a token.
    case subscriptionErrorStore = "subscription.errorStore"

    // MARK: - Account tab

    case accountManagePlan = "account.managePlan"
    case accountTraffic = "account.traffic"
    case accountStorage = "account.storage"
    case accountCollect = "account.collect"
    case accountCollectFiles = "account.collectFiles"
    case accountCollectExpiry = "account.collectExpiry"
    case rateDetails = "transfer.rateDetails"
    case rateAverage = "transfer.rateAverage"
    case ratePeak = "transfer.ratePeak"
    case collectNative = "account.collectNative"
    case collectSync = "account.collectSync"
    case collectHelp = "account.collectHelp"
    case collectReview = "account.collectReview"
    case collectNext = "account.collectNext"
    case collectRefresh = "account.collectRefresh"
    case collectEmailDisclosure = "collection.emailDisclosure"
    case collectSixDigits = "collection.sixDigits"
    case collectGenerate = "collection.generate"
    case collectReplaceWarning = "collection.replaceWarning"
    case collectCopyBoth = "collection.copyBoth"
    case collectProtectedLink = "collection.protectedLink"
    case collectOpenLink = "collection.openLink"
    case collectActivate = "collection.activate"
    case collectSoon = "collection.soon"
    case collectAllRows = "collection.allRows"
    case collectLegacy = "collection.legacy"
    case collectEditPassword = "collection.editPassword"
    case collectRequestSettings = "collection.requestSettings"
    case collectServerUpdate = "collection.serverUpdate"
    case collectCreate = "collection.create"
    case collectSignedIn = "collection.signedIn"
    case collectRequire = "collection.require"
    case collectUnprotected = "collection.unprotected"
    case mailboxTitle = "collection.mailboxTitle"
    case mailboxManage = "collection.mailboxManage"
    case mailboxRelay = "collection.mailboxRelay"
    case mailboxAnother = "collection.mailboxAnother"
    case mailboxChange = "collection.mailboxChange"
    case mailboxVerify = "collection.mailboxVerify"
    case mailboxAdd = "collection.mailboxAdd"
    case mailboxNeeded = "collection.mailboxNeeded"
    case mailboxVerified = "collection.mailboxVerified"
    case mailboxPurpose = "collection.mailboxPurpose"
    case mailboxWarning = "collection.mailboxWarning"
    case mailboxRemove = "collection.mailboxRemove"
    case mailboxConfirm = "collection.mailboxConfirm"
    case mailboxAddress = "collection.mailboxAddress"
    case mailboxCode = "collection.mailboxCode"
    case mailboxSend = "collection.mailboxSend"
    case mailboxSent = "collection.mailboxSent"
    case mailboxBind = "collection.mailboxBind"
    case mailboxResend = "collection.mailboxResend"
    case mailboxUnavailable = "collection.mailboxUnavailable"
    case mailboxInvalid = "collection.mailboxInvalid"
    case mailboxFormat = "collection.mailboxFormat"
    case mailboxRate = "collection.mailboxRate"
    case mailboxConflict = "collection.mailboxConflict"
    case mailboxFailed = "collection.mailboxFailed"
    case collectInviteLabel = "collection.inviteLabel"
    case collectInviteIntro = "collection.inviteIntro"
    case collectIncludePIN = "collection.includePIN"
    case collectIncludePassword = "collection.includePassword"
    case collectAskPassword = "collection.askPassword"
    case collectSendPIN = "collection.sendPIN"
    case collectSendPassword = "collection.sendPassword"
    case collectInviteShare = "collection.inviteShare"
    case collectInviteCopy = "collection.inviteCopy"
    case collectInviteReset = "collection.inviteReset"
    case collectInviteRisk = "collection.inviteRisk"
    case collectShowPIN = "collection.showPIN"
    case collectHidePIN = "collection.hidePIN"
    case collectNewLink = "collection.newLink"
    case collectEdit = "collection.edit"
    case collectLimits = "collection.limits"
    case collectType = "collection.type"
    case collectName = "collection.name"
    case collectNameHint = "collection.nameHint"
    case collectDescription = "collection.description"
    case collectOptional = "collection.optional"
    case collectPassword = "collection.password"
    case collectPasswordHint = "collection.passwordHint"
    case collectPasswordKeep = "collection.passwordKeep"
    case collectPasswordRemove = "collection.passwordRemove"
    case collectHours = "collection.hours"
    case collectPerUpload = "collection.perUpload"
    case collectCount = "collection.count"
    case collectSize = "collection.size"
    case collectPinInfo = "collection.pinInfo"
    case collectTempInfo = "collection.tempInfo"
    case collectKeyInfo = "collection.keyInfo"
    case collectApply = "collection.apply"
    case collectPause = "collection.pause"
    case collectResume = "collection.resume"
    case collectClose = "collection.close"
    case collectReset = "collection.reset"
    case collectWeekly = "collection.weekly"
    case collectManual = "collection.manual"
    case collectConfirmClose = "collection.confirmClose"
    case collectConfirmPause = "collection.confirmPause"
    case collectConfirmPIN = "collection.confirmPIN"
    case collectChangeWarning = "collection.changeWarning"
    case collectSettingsSaved = "collection.settingsSaved"
    case collectProtected = "collection.protected"
    case collectPin = "collection.pin"
    case collectSeparate = "collection.separate"
    case collectQr = "collection.qr"
    case collectUnavailable = "collection.unavailable"
    case collectQuota = "collection.quota"
    case collectInvalid = "collection.invalid"
    case collectConflict = "collection.conflict"
    case collectUncertain = "collection.uncertain"
    case collectKeyError = "collection.keyError"
    case collectSyncError = "collection.syncError"
    case collectSyncNow = "collection.syncNow"
    case collectSyncSaved = "collection.syncSaved"
    case collectSyncWarning = "collection.syncWarning"
    case collectSynced = "collection.synced"
    case collectCodeLabel = "collection.codeLabel"
    case collectLocal = "collection.local"
    case collectRemaining = "collection.remaining"
    case collectSubmissions = "collection.submissions"
    case collectFixedTaken = "collection.fixedTaken"
    case collectTempFull = "collection.tempFull"
    case collectMore = "collection.more"
    case collectRetry = "collection.retry"
    case collectTitle = "collection.title"
    case collectIntro = "collection.intro"
    case collectFlow = "collection.flow"
    case collectOutgoing = "collection.outgoing"
    case collectOutgoingInfo = "collection.outgoingInfo"
    case collectPrompt = "collection.prompt"
    case collectPromptBody = "collection.promptBody"
    case collectInbox = "collection.inbox"
    case collectLinks = "collection.links"
    case collectSettings = "collection.settings"
    case collectNone = "collection.none"
    case collectWaiting = "collection.waiting"
    case collectStart = "collection.start"
    case collectFirst = "collection.first"
    case collectNoResults = "collection.noResults"
    case collectClear = "collection.clear"
    case collectLocked = "collection.locked"
    case collectSetup = "collection.setup"
    case collectSetupInfo = "collection.setupInfo"
    case collectNeedCopy = "collection.needCopy"
    case collectLock = "collection.lock"
    case collectPending = "collection.pending"
    case collectComplete = "collection.complete"
    case collectHandled = "collection.handled"
    case collectManifest = "collection.manifest"
    case collectFixed = "collection.fixed"
    case collectTemp = "collection.temp"
    case collectActive = "collection.active"
    case collectPaused = "collection.paused"
    case collectClosed = "collection.closed"
    case collectExpired = "collection.expired"
    case collectUntil = "collection.until"
    case collectPrevious = "collection.previous"
    case collectFailed = "collection.failed"
    case collectPurpose = "collection.purpose"
    case collectStep1 = "collection.step1"
    case collectStep2 = "collection.step2"
    case collectStep3 = "collection.step3"
    case collectBoundary = "collection.boundary"
    case collectWhere = "collection.where"
    case collectFailure = "collection.failure"
    case collectRecovery = "collection.recovery"

    case collectCheck = "account.collectCheck"
    case collectMatch = "account.collectMatch"
    case collectMismatch = "account.collectMismatch"
    case collectSave = "account.collectSave"
    case collectDismiss = "account.collectDismiss"
    case collectError = "account.collectError"
    case collectSaved = "account.collectSaved"
    case collectTrust = "account.collectTrust"
    case collectForget = "account.collectForget"
    case collectRetryMark = "account.collectRetryMark"
    case collectReveal = "account.collectReveal"
    case collectSearch = "account.collectSearch"
    case collectWatch = "account.collectWatch"
    case collectNew = "account.collectNew"
    case collectNotSynced = "account.collectNotSynced"
    case collectCancel = "account.collectCancel"
    case accountCollectOpen = "account.collectOpen"
    /// %1$@ used, %2$@ cap.
    case accountMeterOf = "account.meterOf"
    case accountStaleFigures = "account.staleFigures"
    /// Launch restore. macOS shows a bare `ProgressView`; a full-screen touch
    /// state needs a label, and VoiceOver reads nothing from a bare spinner.
    /// Same sentence as `menubar.loadingAccount` under a key that names the
    /// right surface.
    case accountRestoring = "account.restoring"
    case accountDevicesHeading = "account.devicesHeading"
    case accountDevicesBody = "account.devicesBody"
    case accountNoDevices = "account.noDevices"
    case accountUnnamedDevice = "account.unnamedDevice"
    /// The badge on the row for the credential this app is holding.
    ///
    /// The key still spells *thisMac* because renaming it would rewrite every
    /// catalog for no user-visible gain; the WORDING is device-neutral from
    /// R3-D onwards, because iOS renders the same badge. `LocalizedCopyTests`
    /// pins the phrase itself in every language.
    case accountThisMac = "account.thisMac"
    /// Both lists load from one call, but each says which list is loading: a
    /// bare spinner reads as nothing to VoiceOver and says nothing to anybody on
    /// a screen with two lists on it.
    case accountLoadingDevices = "account.loadingDevices"
    case accountLoadingFiles = "account.loadingFiles"
    case accountSigningOut = "account.signingOut"
    case accountDeviceKindCli = "account.deviceKindCli"
    case accountDeviceKindApp = "account.deviceKindApp"
    case accountDeviceNeverUsed = "account.deviceNeverUsed"
    /// %@ — a formatted date.
    case accountDeviceLastUsed = "account.deviceLastUsed"
    /// %@ — a formatted date.
    case accountDeviceAdded = "account.deviceAdded"
    /// %@ — the last network address the SERVER observed this credential from,
    /// isolated rather than translated. Rendered only when the server has one;
    /// there is deliberately no "unknown" wording, because a row with no address
    /// simply does not say anything about one.
    case accountDeviceLastAddress = "account.deviceLastAddress"
    /// What that address is, said once under the list instead of as a caveat on
    /// every row. It must not promise a location: a NAT, mobile carrier or VPN
    /// address is the common case, not the exception.
    case accountDevicesAddressNote = "account.devicesAddressNote"
    /// %@ — the device's own name, never translated.
    case accountRevokeTitle = "account.revokeTitle"
    case accountRevokeThisMac = "account.revokeThisMac"
    case accountRevokeOther = "account.revokeOther"
    /// The revoke button's accessible label. %1$@ — the device's own name, never
    /// translated; %2$@ — its detail line, which is what tells two devices with
    /// the SAME name apart to somebody who cannot see the list.
    case accountRevokeDeviceLabel = "account.revokeDeviceLabel"
    case accountFilesHeading = "account.filesHeading"
    case accountFilesBody = "account.filesBody"
    case accountNoFiles = "account.noFiles"
    case accountCopyLink = "account.copyLink"
    case accountKeyNotOnThisMac = "account.keyNotOnThisMac"
    /// %@ — the keychain failure sentence.
    case accountKeyLookupFailed = "account.keyLookupFailed"
    case accountDeleteFileTitle = "account.deleteFileTitle"
    case accountDeleteFileBody = "account.deleteFileBody"
    /// The two stored-row actions' accessible labels. %@ — the object's
    /// server-issued id, isolated rather than translated. A list of rows whose
    /// only controls read "Share" and "Delete" is unusable without sight.
    case accountShareFileLabel = "account.shareFileLabel"
    case accountDeleteFileLabel = "account.deleteFileLabel"
    /// %@ — a formatted byte size.
    case accountFileEncryptedSize = "account.fileEncryptedSize"
    case accountFileNoExpiry = "account.fileNoExpiry"
    /// %@ — a formatted date.
    case accountFileExpires = "account.fileExpires"
    case accountFileBurn = "account.fileBurn"
    case accountFileDownloaded = "account.fileDownloaded"
    case accountFileNotDownloaded = "account.fileNotDownloaded"
    case accountFileDownloadedOnce = "account.fileDownloadedOnce"
    /// Device-neutral since the account-deletion slice: `AccountSession` renders
    /// it when a deletion request comes back 401, and that runs on iOS too, so
    /// the sentence may not say "Mac" any more.
    case accountBearerInvalid = "account.bearerInvalid"
    /// %1$@ stored-file id (technical), %2$@ the key-removal failure sentence.
    case accountKeyCleanupWarning = "account.keyCleanupWarning"
    case accountSignOutFailed = "account.signOutFailed"

    // MARK: - Deleting the account itself
    //
    // Every one of these is held to the same three claims, in both shipped
    // languages, by `LocalizedCopyTests`: the confirmation still happens by
    // EMAIL, asking is NOT yet deleting, and what confirming destroys is stated
    // rather than implied. The wording is device-neutral — iOS renders these
    // too, so nothing here may name a platform.

    case accountDeleteAccountHeading = "account.deleteAccountHeading"
    /// %@ — the account's own email address, never translated.
    case accountDeleteAccountBody = "account.deleteAccountBody"
    /// The control that opens the confirmation, not the one that acts.
    case accountDeleteAccount = "account.deleteAccount"
    case accountDeleteAccountConfirmTitle = "account.deleteAccountConfirmTitle"
    /// %@ — the account's own email address. The one string that has to carry
    /// the whole consequence: which server-side access confirming revokes,
    /// what it erases, and that the account itself goes permanently once the
    /// grace period ends.
    case accountDeleteAccountConfirmBody = "account.deleteAccountConfirmBody"
    /// The destructive button INSIDE the confirmation. It is labelled with what
    /// pressing it actually does — send an email — because it does not delete
    /// anything, and a button reading "Delete" would be the app's own copy
    /// contradicting the sentence directly above it.
    case accountDeleteAccountConfirmAction = "account.deleteAccountConfirmAction"
    case accountDeleteAccountRequesting = "account.deleteAccountRequesting"
    /// %@ — the account's own email address. Says what was established (the
    /// server took the request) and not what was not: the endpoint answers the
    /// same way whether it mailed anything or throttled it.
    case accountDeleteAccountRequested = "account.deleteAccountRequested"

    // MARK: - Plan meters and badges

    case usageUnlimited = "usage.unlimited"
    case usageResetsToday = "usage.resetsToday"
    case badgeTrial = "badge.trial"
    case badgePaymentFailed = "badge.paymentFailed"
    case badgeCanceled = "badge.canceled"
    case badgeUnpaid = "badge.unpaid"
    case badgePaymentIncomplete = "badge.paymentIncomplete"
    case badgePaused = "badge.paused"
    case badgeInactive = "badge.inactive"

    // MARK: - Errors

    case errorAccountInvalidCredentials = "error.account.invalidCredentials"
    case errorAccountNotSignedIn = "error.account.notSignedIn"
    case errorAccountRateLimited = "error.account.rateLimited"
    /// %@ — an HTTP status, verbatim.
    case errorAccountServer = "error.account.server"
    case errorAccountDecoding = "error.account.decoding"
    case errorAccountNetwork = "error.account.network"
    /// The four registration refusals. Each names the remedy rather than the
    /// status code, because each has a different one.
    case errorAccountEmailInvalid = "error.account.emailInvalid"
    /// Rendered by the form's own check as well as by the server's 400 — one
    /// rule, one sentence.
    case errorAccountPasswordTooShort = "error.account.passwordTooShort"
    case errorAccountEmailTaken = "error.account.emailTaken"
    case errorAccountPendingDeletion = "error.account.pendingDeletion"
    /// Native Sign in with Apple. Separate sentences for very different kinds
    /// of failure, and none of them may reuse `error.account.invalidCredentials`
    /// — that one tells the user to check an email and a password, and an Apple
    /// authorization involves neither.
    ///
    /// The server refused the credential: the identity token, its audience, or
    /// the one-time authorization code. All of those are one fact to the user.
    case errorAppleRejected = "error.apple.rejected"
    /// The exchange could not be completed with Apple at all — an outage, or a
    /// server that holds no Apple key. The only one of the four worth retrying
    /// unchanged, so it is the only one that says so.
    case errorAppleUnavailable = "error.apple.unavailable"
    /// Apple returned no address for an identity that has not been linked here.
    /// The copy points to the system authorization record that can be reset;
    /// displaying server status 400 would give the user nothing to act on.
    case errorAppleEmailUnavailable = "error.apple.emailUnavailable"
    /// The account or its Apple link changed while the server was signing the
    /// user in, and nothing was issued. A fresh Apple sign-in resolves it; the
    /// raw 409 would give the user nothing to act on.
    case errorAppleLoginConflict = "error.apple.loginConflict"
    /// The authorization came back without the identity token or the one-time
    /// code, so nothing was sent. It may not describe a refusal: no server ever
    /// saw this attempt.
    case errorAppleIncompleteCredential = "error.apple.incompleteCredential"
    /// `AuthenticationServices` itself failed. Deliberately NOT rendered for a
    /// user who cancelled — cancelling asks for nothing to happen, and an error
    /// sentence is something happening.
    case errorAppleAuthorizationFailed = "error.apple.authorizationFailed"
    /// %@ — an OSStatus, verbatim.
    case errorKeychainSignIn = "error.keychain.signIn"
    /// %@ — an OSStatus, verbatim.
    case errorStoredKeyKeychainSave = "error.storedKey.keychain.save"
    case errorStoredKeyKeychainRead = "error.storedKey.keychain.read"
    case errorStoredKeyKeychainRemove = "error.storedKey.keychain.remove"
    case errorStoredKeyBadIdSave = "error.storedKey.badId.save"
    case errorStoredKeyBadIdRead = "error.storedKey.badId.read"
    case errorStoredKeyBadIdRemove = "error.storedKey.badId.remove"
    case errorStoredKeyBadKeySave = "error.storedKey.badKey.save"
    case errorStoredKeyBadKeyRemove = "error.storedKey.badKey.remove"
    case errorHandshakeMitm = "error.handshake.mitm"
    case errorPeerProtocol = "error.peer.protocol"
    case errorRealtimeTamper = "error.realtime.tamper"
    case errorRealtimeDropped = "error.realtime.dropped"
    case errorRealtimeLegacyPeer = "error.realtime.legacyPeer"
    case errorRealtimeCliPeer = "error.realtime.cliPeer"
    case errorSenderManifestTooLarge = "error.sender.manifestTooLarge"
    case errorSenderInvalidManifest = "error.sender.invalidManifest"
    /// %@ — a user's own file name, never translated.
    case errorSenderSourceShorter = "error.sender.sourceShorter"
    /// %@ — a user's own file name, never translated.
    case errorSenderSourceLonger = "error.sender.sourceLonger"
    case errorConnectionPeerBusy = "error.connection.peerBusy"
    case errorConnectionUnsupportedPeer = "error.connection.unsupportedPeer"
    case errorConnectionFailed = "error.connection.failed"
    case errorConnectionAlreadySending = "error.connection.alreadySending"
    case errorConnectionRejected = "error.connection.rejected"
    case errorConnectionTimedOut = "error.connection.timedOut"
    case errorConnectionTextSendBufferFull = "error.connection.textSendBufferFull"
    case errorConnectionTextSendFailed = "error.connection.textSendFailed"
    case errorConnectionTextReceiveBufferFull = "error.connection.textReceiveBufferFull"
    case errorFactoryNoPeerAppeared = "error.factory.noPeerAppeared"
    case errorNearbyNotScanning = "error.nearby.notScanning"
    case errorNearbyNoAnswer = "error.nearby.noAnswer"
    /// The seventh iOS-only Nearby key, and the one that is not on the Nearby
    /// screen at all — which is why the first six did not catch it.
    ///
    /// `error.nearby.noAnswer` is a RECOVERY instruction, not a diagnosis: it
    /// tells the user what makes a device answer. On the hub-backed room macOS
    /// joins, the answer is a listening peer, and a browser on the production
    /// host is one — so the shared sentence sends the user there and is true.
    /// On the `_relayium._tcp` link iOS ships, a browser publishes no Bonjour
    /// service and can never answer, so the same sentence is an instruction
    /// that cannot work, printed at the exact moment the user is stuck.
    ///
    /// Reached from `RealtimeSessionModel.armAnswerTimeout` and
    /// `RealtimeTextSessionModel.armAnswerTimeout` — both nearby timeout
    /// paths, file and text — and from nowhere else. It is rendered instead of
    /// the shared key only when a composition passed it in; see
    /// `AppEnvironment.localNearbyNoAnswerCopy`, which is the one place the
    /// substitution is made.
    case errorNearbyIOSNoAnswer = "error.nearby.iosNoAnswer"
    /// %@ — the file-count limit, verbatim.
    case errorStagingFileCount = "error.staging.fileCount"
    case errorStagingUnreadable = "error.staging.unreadable"
    case errorTextAuthenticationFailed = "error.text.authenticationFailed"
    case errorTextOutOfOrder = "error.text.outOfOrder"
    case errorTextMessageTooLarge = "error.text.messageTooLarge"
    case errorTextInvalid = "error.text.invalid"
    case errorDeviceAuthDenied = "error.deviceAuth.denied"
    case errorDeviceAuthExpired = "error.deviceAuth.expired"
    /// %@ — a directory name, never translated.
    case errorDestinationDirectoryExists = "error.destination.directoryExists"
    /// %@ — a file name from the manifest, never translated.
    case errorDestinationUnsafeName = "error.destination.unsafeName"
    /// %@ — a file name, never translated.
    case errorDestinationFileExists = "error.destination.fileExists"
    /// %1$@ — a file name, never translated. %2$@ — the folder's path in the
    /// Files app, never translated.
    ///
    /// The first of the five `.filesApp` keys. Each answers a shared
    /// `error.destination.*` string that only makes sense behind a folder
    /// picker: four of them end in *choose another folder*, and two of those
    /// also speak of *the folder you chose*. iOS receives into one app-owned
    /// folder and offers no picker, so on that platform those sentences name an
    /// action the user cannot take, or describe a choice nobody made.
    ///
    /// All five preserve the underlying outcome and the rule behind it; what
    /// they change is only what the shared copy gets wrong on iOS. For the two
    /// collisions that is the RECOVERY: go to the named folder in Files, rename
    /// or remove the item that is in the way, and download again — while the
    /// refusal itself, and the reason a container will not be merged into, are
    /// carried over from the shared copy on purpose, so the two platforms do not
    /// drift into explaining one rule two ways. For `unsafeName` it is the
    /// PREMISE: the shared copy assumes a folder the user chose, which does not
    /// exist on this platform, so the replacement drops that premise rather than
    /// the verdict. For the two write failures it is again the RECOVERY, since
    /// the folder they name cannot be swapped for another. Used by
    /// `ReceiveDestinationCopy`; nothing on macOS reaches any of the five.
    case errorDestinationFileExistsFilesApp = "error.destination.fileExists.filesApp"
    /// %1$@ — a directory name, never translated. %2$@ — the folder's path in
    /// the Files app, never translated.
    case errorDestinationDirectoryExistsFilesApp = "error.destination.directoryExists.filesApp"
    case errorDestinationIncomplete = "error.destination.incomplete"
    case errorDestinationNoSpace = "error.destination.noSpace"
    case errorDestinationNotPermitted = "error.destination.notPermitted"
    /// %@ — an errno value, verbatim.
    case errorDestinationSystemError = "error.destination.systemError"
    /// %@ — the unsafe name or path the link asked for, never translated.
    ///
    /// The shared key says the file would land *outside the folder you chose*,
    /// which on iOS is false in its subject as well as its advice — no folder
    /// was chosen. This says what is actually wrong: the link asks for a path
    /// the app will not write. There is no folder in it at all, because the
    /// destination is not what failed and the sender is the only fix.
    case errorDestinationUnsafeNameFilesApp = "error.destination.unsafeName.filesApp"
    /// %@ — the receive folder's path in the Files app, never translated.
    ///
    /// The shared key ends in *choose another folder*. The folder here is the
    /// app's own and fixed, so the only honest recovery is to retry and, if it
    /// persists, report it.
    case errorDestinationNotPermittedFilesApp = "error.destination.notPermitted.filesApp"
    /// %1$@ — the receive folder's path in the Files app, never translated.
    /// %2$@ — an errno value, verbatim.
    ///
    /// As above, and it keeps the errno for the same reason the shared key does:
    /// it is the only diagnosable part, and here it is the thing worth putting
    /// in the report.
    case errorDestinationSystemErrorFilesApp = "error.destination.systemError.filesApp"
    /// %@ — a manifest path, never translated.
    case errorManifestUnsafePath = "error.manifest.unsafePath"
    /// %@ — a manifest path, never translated.
    case errorManifestDuplicatePath = "error.manifest.duplicatePath"
    /// %@ — a manifest path, never translated.
    case errorManifestPathCollision = "error.manifest.pathCollision"
    /// %@ — a user's own file name, never translated.
    case errorPlaintextUnreadable = "error.plaintext.unreadable"
    /// %@ — a user's own file name, never translated.
    case errorPlaintextReadFailed = "error.plaintext.readFailed"
    /// %@ — the process's open-file limit, verbatim.
    case errorPlaintextTooManyOpenFiles = "error.plaintext.tooManyOpenFiles"
    case errorSelectionNoFiles = "error.selection.noFiles"
    /// %@ — the file-count limit, verbatim.
    case errorSelectionTooManyFiles = "error.selection.tooManyFiles"
    /// %@ — a user's own file name, never translated.
    case errorSelectionUnreadable = "error.selection.unreadable"
    /// %@ — a user's own file name, never translated.
    case errorSelectionSymbolicLink = "error.selection.symbolicLink"
    /// %@ — a path, never translated.
    case errorSelectionPathTooLong = "error.selection.pathTooLong"
    /// A refused photo batch: one item could not be staged, so none of them
    /// were. `error.selection.unreadable` names a path the user never saw — the
    /// staged name is this app's own invention, not the one they chose in the
    /// Photos picker.
    case errorPhotoImportFailed = "error.photoImport.failed"
    /// The same refusal, when the reason is known to be a full device: staging
    /// copies every picked item, so it is the step that runs out of room, and
    /// "choose again" would send the user round the same failure. Not
    /// `error.destination.noSpace` — that one is about SAVING a received
    /// transfer, and nothing is being saved here.
    case errorPhotoImportNoSpace = "error.photoImport.noSpace"
    /// The App Group container could not be resolved, so there is nowhere the
    /// app would ever find what was shared. Deliberately not "try again": a
    /// missing entitlement does not fix itself, and the honest remedy is to open
    /// Relayium and choose the files there.
    case errorShareUnavailable = "error.share.unavailable"
    /// The share carried nothing this product can send.
    case errorShareNothingUsable = "error.share.nothingUsable"
    /// %@ — a user's own file name, never translated.
    case errorShareDuplicatePath = "error.share.duplicatePath"
    /// Anything the filesystem or a provider refused. One sentence rather than
    /// an `NSError` domain: a code is not something a user can act on, and a
    /// path inside one would put their directory names on screen.
    case errorShareStorageFailed = "error.share.storageFailed"
    case errorCloudUnauthorized = "error.cloud.unauthorized"
    case errorCloudQuota = "error.cloud.quota"
    case errorCloudRateLimited = "error.cloud.rateLimited"
    case errorCloudDailyQuota = "error.cloud.dailyQuota"
    case errorCloudMonthlyTraffic = "error.cloud.monthlyTraffic"
    /// The download-side 429. Separate from `error.cloud.rateLimited` because
    /// that one is an uploader's, and from `error.cloud.monthlyTraffic` because
    /// the exhausted allowance is the SENDER's — the reader of this sentence
    /// cannot upgrade their way out of it.
    case errorCloudDownloadLimited = "error.cloud.downloadLimited"
    /// A stored download the service could not answer. Separate from
    /// `error.cloud.server` because that one only says the request failed, and
    /// the recipient's next question — is my link bad? — is exactly what this
    /// sentence has to answer. Deliberately carries no status: the number is on
    /// the error case for bug reports, and a sentence built around it reads as
    /// something the reader is supposed to act on.
    case errorCloudDownloadUnavailable = "error.cloud.downloadUnavailable"
    case errorCloudNotFound = "error.cloud.notFound"
    /// %@ — an HTTP status, verbatim.
    case errorCloudServer = "error.cloud.server"
    case errorCloudNetwork = "error.cloud.network"
    case errorCloudDecoding = "error.cloud.decoding"
    case errorStoredLinkKeyInvalidIdentifier = "error.storedLinkKey.invalidIdentifier"
    case errorStoredLinkKeyInvalidKey = "error.storedLinkKey.invalidKey"
    case errorStoredWireInvalidKey = "error.storedWire.invalidKey"
    case errorStoredWireCorrupt = "error.storedWire.corrupt"
    /// %@ — the failing Swift type's name, verbatim, so a bug report is actionable.
    case errorUnknown = "error.unknown"

    // MARK: - Device Inbox (macOS Settings, menu bar, notifications)
    //
    // Two rules run through every sentence below and are worth stating once.
    //
    //  1. **Nothing here may claim readiness the app cannot back up.** There is a
    //     separate line for every state, including the awkward ones — no folder,
    //     a revoked grant, a full disk, paused, offline — because a single
    //     optimistic label is how a receiver ends up telling a sender it can take
    //     a file when it cannot.
    //  2. **No sentence renders a file name or a path.** The notification bodies
    //     are counts, and the menu bar names no destination at all: a macOS
    //     notification preview is readable on a locked screen by anyone in the
    //     room. Only the Settings result list, which is on the user's own screen
    //     behind their own login, offers Show in Finder.

    case inboxTitle = "inbox.title"
    case inboxExplain = "inbox.explain"
    case inboxSignedOut = "inbox.signedOut"
    case inboxSignedOutBody = "inbox.signedOutBody"
    /// The heading of the first Device Inbox section — the one holding the
    /// status badge, the route and the recovery action.
    ///
    /// It used to be `inboxTitle`, which printed *Device Inbox* a third time on
    /// a screen the window title and the sidebar row had already named twice,
    /// and named the whole surface rather than the section. A section heading
    /// says what a PART of a screen is; this one is the part that answers
    /// "can this Mac take a delivery right now".
    case inboxStatusHeading = "inbox.statusHeading"

    // The folder grant. Separate from the policy in the copy as well as in the
    // storage, because the whole product invariant is that they are two
    // decisions.
    case inboxFolderHeading = "inbox.folderHeading"
    case inboxFolderExplain = "inbox.folderExplain"
    case inboxFolderNone = "inbox.folderNone"
    case inboxChooseFolder = "inbox.chooseFolder"
    case inboxChangeFolder = "inbox.changeFolder"
    case inboxRemoveFolder = "inbox.removeFolder"
    /// The system folder picker's own message and confirm button.
    case inboxPickerMessage = "inbox.pickerMessage"
    case inboxPickerPrompt = "inbox.pickerPrompt"

    case inboxPolicyHeading = "inbox.policyHeading"
    case inboxPolicyExplain = "inbox.policyExplain"
    case inboxPolicyOff = "inbox.policyOff"
    case inboxPolicyAsk = "inbox.policyAsk"
    case inboxPolicyAuto = "inbox.policyAuto"

    // One line per state. `L10nKey` is `CaseIterable` and the integrity test
    // walks it, so a state added without its sentence fails the suite rather
    // than rendering a raw key on somebody's menu bar.
    case inboxStatusSignedOut = "inbox.statusSignedOut"
    case inboxStatusLoading = "inbox.statusLoading"
    case inboxStatusDisabled = "inbox.statusDisabled"
    case inboxStatusFolderMissing = "inbox.statusFolderMissing"
    case inboxStatusReadyAuto = "inbox.statusReadyAuto"
    case inboxStatusReadyAsk = "inbox.statusReadyAsk"
    case inboxStatusPaused = "inbox.statusPaused"
    case inboxReceiveBytes = "inbox.receiveBytes"
    case inboxReceiveReconnecting = "inbox.receiveReconnecting"
    case inboxDownloadInterrupted = "inbox.downloadInterrupted"
    case inboxReceiveNoProgress = "inbox.receiveNoProgress"
    case inboxStatusWorking = "inbox.statusWorking"
    case inboxStatusOffline = "inbox.statusOffline"
    /// %@ — an already-formatted duration such as “30 seconds”.
    case inboxStatusOfflineRetry = "inbox.statusOfflineRetry"
    /// %@ — a whole number of seconds, already formatted in this language.
    case inboxRetrySeconds = "inbox.retrySeconds"

    // Why the folder cannot be used, and what to do about it. Four causes, four
    // different actions; collapsing them is how a stalled inbox looks fine.
    case inboxFolderAccessDenied = "inbox.folderAccessDenied"
    case inboxFolderUnresolvable = "inbox.folderUnresolvable"
    case inboxFolderNotWritable = "inbox.folderNotWritable"
    case inboxFolderStale = "inbox.folderStale"

    // Why one delivery stopped. The closed device error codes, one sentence each.
    case inboxBlockedDiskFull = "inbox.blockedDiskFull"
    case inboxBlockedPermission = "inbox.blockedPermission"
    case inboxBlockedDirectory = "inbox.blockedDirectory"
    case inboxBlockedNameConflict = "inbox.blockedNameConflict"
    case inboxBlockedDownload = "inbox.blockedDownload"
    case inboxBlockedDecrypt = "inbox.blockedDecrypt"
    case inboxBlockedVerify = "inbox.blockedVerify"
    case inboxBlockedDeclined = "inbox.blockedDeclined"
    case inboxBlockedUnsupported = "inbox.blockedUnsupported"
    case inboxBlockedInternal = "inbox.blockedInternal"

    // Terminal, per generation.
    case inboxFailedEnrolment = "inbox.failedEnrolment"
    case inboxFailedKey = "inbox.failedKey"
    case inboxFailedIdentity = "inbox.failedIdentity"
    case inboxFailedUnknown = "inbox.failedUnknown"

    case inboxPause = "inbox.pause"
    case inboxResume = "inbox.resume"
    case inboxReveal = "inbox.reveal"
    /// The menu bar's route to the Device Inbox.
    ///
    /// It replaces `inbox.openSettings`, and the rename is the point rather than
    /// tidiness: the item used to promise a settings window, which was the only
    /// full surface the feature had. It now opens the main window on the Device
    /// Inbox destination, so a title naming Settings would send the user
    /// somewhere the click no longer goes.
    case inboxOpenDeviceInbox = "inbox.openDeviceInbox"

    case inboxAskHeading = "inbox.askHeading"
    case inboxAskExplain = "inbox.askExplain"
    case inboxAskAccept = "inbox.askAccept"
    case inboxAskDecline = "inbox.askDecline"

    case inboxResultsHeading = "inbox.resultsHeading"
    case inboxResultsEmpty = "inbox.resultsEmpty"
    /// The Recently received section's ONE Finder action, on the section itself.
    ///
    /// Every row used to carry its own, which put a column of identical **Show
    /// in Finder** buttons beside a column of identical "1 file saved" summaries
    /// — a list where nothing distinguished a row and every control did the same
    /// visible thing. The rows now name their files and carry no button at all,
    /// and the one action opens the folder they ALL landed in, which is what a
    /// person means by "show me what arrived".
    case inboxRevealFolder = "inbox.revealFolder"
    /// %@ — the spoken name of that action, naming the folder it opens.
    case inboxRevealFolderAction = "inbox.revealFolderAction"
    /// %@ — how many files a receipt's row did NOT have room to name.
    ///
    /// **Deliberately not a `PluralKey`.** "+4 more" is a tail marker, not a
    /// sentence with a noun in it, so neither maintained language inflects it —
    /// and a plural key must define every category in every shipped catalog, to
    /// add a string whose grammar does not vary.
    ///
    /// It is also deliberately a different key from `inbox.savedFiles`: that one
    /// is the NOTIFICATION's count, it must never grow a file name, and reusing
    /// it here is exactly how the two would drift into each other.
    case inboxMoreFiles = "inbox.moreFiles"

    // Refusals of one user action, distinct from what the inbox IS.
    case inboxErrorNotWritable = "inbox.errorNotWritable"
    case inboxErrorBookmark = "inbox.errorBookmark"
    case inboxErrorNoFolder = "inbox.errorNoFolder"
    case inboxErrorAskFailed = "inbox.errorAskFailed"
    case inboxErrorNotificationSettings = "inbox.errorNotificationSettings"

    case inboxNotifyTitleSaved = "inbox.notifyTitleSaved"
    case inboxNotifyTitleAttention = "inbox.notifyTitleAttention"

    /// One Device Inbox delivery that was a MESSAGE rather than files.
    ///
    /// It says that a message arrived and nothing about what it says. This one
    /// string is rendered in three places — the menu-bar status line, a
    /// notification banner macOS draws on a locked screen, and the row in
    /// Recently received — and the strictest of the three sets the rule for all
    /// of them. There is deliberately no preview key beside it to be reached for
    /// later.
    case inboxSavedMessage = "inbox.savedMessage"

    /// The second line of the message banner: where to go, and nothing else.
    ///
    /// The banner used to render `inbox.savedMessage` as both halves, which read
    /// as the same sentence twice and told a user who had never opened the
    /// Device Inbox nothing about where the message now is. This says that, and
    /// only that.
    ///
    /// It takes NO argument, and that is the property rather than a convenience:
    /// a body with a `%@` in it is a slot, and the only value anyone would ever
    /// be tempted to put in this particular slot is the message. `L10nKey` has no
    /// preview key for the same reason — there is nothing here to reach for.
    case inboxNotifyBodyMessage = "inbox.notifyBodyMessage"

    /// The Device Inbox section that shows received messages, in the app the
    /// user opened themselves.
    ///
    /// This is the surface `inbox.text.v1` is a claim about, so the heading says
    /// what the section holds rather than repeating the status line's "Message
    /// received". The bodies are rendered beneath it; nothing else in the
    /// product prints one.
    case inboxMessagesHeading = "inbox.messagesHeading"
    case inboxSearchHistory = "inbox.searchHistory"
    case inboxFindDevice = "inbox.findDevice"
    case inboxNoDeviceMatches = "inbox.noDeviceMatches"
    case inboxPickFiles = "inbox.pickFiles"
    case inboxSendFilesNow = "inbox.sendFilesNow"
    case inboxDraftSaveFailed = "inbox.draftSaveFailed"
    case inboxKeepRemaining = "inbox.keepRemaining"
    case inboxJumpDate = "inbox.jumpDate"
    case inboxJumpHint = "inbox.jumpHint"
    case inboxHistoryRange = "inbox.historyRange"
    case inboxStorageUsage = "inbox.storageUsage"
    case inboxStorageDetails = "inbox.storageDetails"
    case inboxCacheUsage = "inbox.cacheUsage"
    case inboxUsageDetail = "inbox.usageDetail"
    case inboxUnavailableCount = "inbox.unavailableCount"
    case inboxDeviceSeen = "inbox.deviceSeen"
    case inboxSortFiles = "inbox.sortFiles"
    case inboxRecentFirst = "inbox.recentFirst"
    case inboxOldestFirst = "inbox.oldestFirst"
    case inboxByName = "inbox.byName"
    case inboxBySize = "inbox.bySize"
    case inboxAllPeers = "inbox.allPeers"
    case inboxDayFilter = "inbox.dayFilter"
    case inboxUnavailableBadge = "inbox.unavailableBadge"
    case inboxNextHit = "inbox.nextHit"
    case inboxPreviousHit = "inbox.previousHit"
    case inboxZoomIn = "inbox.zoomIn"
    case inboxZoomOut = "inbox.zoomOut"
    case inboxRotate = "inbox.rotate"
    case inboxOriginalCopy = "inbox.originalCopy"
    case inboxSaveOriginal = "inbox.saveOriginal"
    case inboxExportFailed = "inbox.exportFailed"
    case inboxFileType = "inbox.fileType"
    case inboxShowAllFiles = "inbox.showAllFiles"
    case inboxCopyName = "inbox.copyName"
    case inboxDeviceNote = "inbox.deviceNote"
    case inboxDeviceNoteInfo = "inbox.deviceNoteInfo"
    case inboxDeviceNoteEdit = "inbox.deviceNoteEdit"
    case inboxDeviceNoteLimit = "inbox.deviceNoteLimit"
    case inboxDeviceNoteFailed = "inbox.deviceNoteFailed"
    case inboxShortcutTitle = "inbox.shortcutTitle"
    case inboxShortcutOff = "inbox.shortcutOff"
    case inboxShortcutModifiers = "inbox.shortcutModifiers"
    case inboxShortcutKey = "inbox.shortcutKey"
    case inboxShortcutConflict = "inbox.shortcutConflict"
    case inboxShortcutInfo = "inbox.shortcutInfo"
    case inboxCleanRange = "inbox.cleanRange"
    case inboxCleanTitle = "inbox.cleanTitle"
    case inboxCleanAll = "inbox.cleanAll"
    case inboxCleanMessages = "inbox.cleanMessages"
    case inboxCleanFiles = "inbox.cleanFiles"
    case inboxCleanThrough = "inbox.cleanThrough"
    case inboxCleanScope = "inbox.cleanScope"
    case inboxCleanPreview = "inbox.cleanPreview"
    case inboxCleanExplain = "inbox.cleanExplain"
    case inboxCleanFailed = "inbox.cleanFailed"
    case inboxSelectItems = "inbox.selectItems"
    case inboxSelectedCount = "inbox.selectedCount"
    case inboxForwardReview = "inbox.forwardReview"
    case inboxForwardStart = "inbox.forwardStart"
    case inboxForwardProgress = "inbox.forwardProgress"
    case inboxForwardStopped = "inbox.forwardStopped"
    case inboxForwardPending = "inbox.forwardPending"
    case inboxSelectionOnlySaved = "inbox.selectionOnlySaved"
    case inboxForwardSource = "inbox.forwardSource"
    case inboxStopAfterCurrent = "inbox.stopAfterCurrent"
    case inboxStoppingAfterCurrent = "inbox.stoppingAfterCurrent"
    case inboxMeasuringStorage = "inbox.measuringStorage"
    case inboxDraftFilesUnavailable = "inbox.draftFilesUnavailable"
    case inboxTimelineNewer = "inbox.timelineNewer"
    case inboxTimelineLatest = "inbox.timelineLatest"
    case inboxPin = "inbox.pin"
    case inboxUnpin = "inbox.unpin"
    case inboxRead = "inbox.read"
    case inboxUnread = "inbox.unread"
    case inboxUnreadLine = "inbox.unreadLine"
    case inboxFirstUnread = "inbox.firstUnread"
    case inboxToday = "inbox.today"
    case inboxYesterday = "inbox.yesterday"
    case inboxFind = "inbox.find"
    case inboxFiles = "inbox.files"
    case inboxFavorites = "inbox.favorites"
    case inboxStar = "inbox.star"
    case inboxUnstar = "inbox.unstar"
    case inboxFavoritesEmpty = "inbox.favoritesEmpty"
    case inboxFindHint = "inbox.findHint"
    case inboxFindFiles = "inbox.findFiles"
    case inboxAllFiles = "inbox.allFiles"
    case inboxImages = "inbox.images"
    case inboxDocuments = "inbox.documents"
    case inboxMedia = "inbox.media"
    case inboxOther = "inbox.other"
    case inboxOpenRecord = "inbox.openRecord"
    case inboxForward = "inbox.forward"
    case inboxResend = "inbox.resend"
    case inboxLocateOriginal = "inbox.locateOriginal"
    case inboxSourceMismatch = "inbox.sourceMismatch"
    case inboxPaste = "inbox.paste"
    case inboxPasteFailed = "inbox.pasteFailed"
    case inboxEarlier = "inbox.earlier"
    case inboxOldest = "inbox.oldest"
    case inboxFirstLocal = "inbox.firstLocal"
    case inboxDraftBadge = "inbox.draftBadge"
    case inboxLoadingImage = "inbox.loadingImage"
    case inboxPreviousImage = "inbox.previousImage"
    case inboxNextImage = "inbox.nextImage"
    case inboxDragCopy = "inbox.dragCopy"
    case inboxPreview = "inbox.preview"
    case inboxRevealFile = "inbox.revealFile"
    case inboxUnavailableFile = "inbox.unavailableFile"
    case inboxQuick = "inbox.quick"
    case inboxChooseTarget = "inbox.chooseTarget"
    case inboxSendTarget = "inbox.sendTarget"
    case inboxQuickHint = "inbox.quickHint"
    case inboxPickAgain = "inbox.pickAgain"
    case inboxFileLocation = "inbox.fileLocation"
    case inboxDropTarget = "inbox.dropTarget"
    case inboxUnsentFile = "inbox.unsentFile"
    case inboxSavedHere = "inbox.savedHere"
    case inboxFinderHint = "inbox.finderHint"
    case inboxSearchMore = "inbox.searchMore"
    case inboxSearchEmpty = "inbox.searchEmpty"
    case inboxConversationsHeading = "inbox.conversationsHeading"
    case inboxConversationLegacy = "inbox.conversationLegacy"
    case inboxConversationMessageMissing = "inbox.conversationMessageMissing"
    case inboxConversationRemoved = "inbox.conversationRemoved"
    case inboxConversationStoreIssue = "inbox.conversationStoreIssue"
    case inboxConversationUnread = "inbox.conversationUnread"

    // MARK: - one device conversation: both directions, and erasable

    /// The section holding one device's whole local history.
    ///
    /// It says HISTORY rather than "received", because 1.2.11 makes the same
    /// list carry what this Mac sent. The old heading would have made an
    /// outgoing row read as something that arrived.
    case inboxTimelineHeading = "inbox.timelineHeading"
    /// A device with no local history yet — a real state, and a different one
    /// from a device that cannot be sent to.
    case inboxTimelineEmpty = "inbox.timelineEmpty"
    /// %@ — the other device. Direction is stated in WORDS on every row.
    ///
    /// Alignment and colour are how a chat app says this, and neither survives
    /// VoiceOver, a high-contrast setting or a screenshot in monochrome. These
    /// two keys are the accessible name and the visible badge at once.
    case inboxTimelineReceivedFrom = "inbox.timelineReceivedFrom"
    case inboxTimelineSentTo = "inbox.timelineSentTo"
    /// The composer heading on a device's own conversation page.
    case inboxComposeHeading = "inbox.composeHeading"
    /// Why a legacy or removed device shows history and no composer.
    ///
    /// An honest sentence rather than a disabled composer: a control that cannot
    /// work is worse than one that is absent with a reason beside it.
    case inboxComposeUnavailable = "inbox.composeUnavailable"

    // MARK: - the iOS Device Inbox
    //
    // **Why these are separate keys and not edits to the ones above.**
    //
    // Every key in this section has a macOS counterpart whose sentence is FALSE
    // on iPhone and iPad, and false in a way that costs the reader something:
    //
    //  | macOS key | what it says | why it does not hold on iOS |
    //  |---|---|---|
    //  | `inbox.explain` | *Choose a folder on this Mac* | there is no folder to choose |
    //  | `inbox.signedOutBody` | *signed in on this Mac* | this is a phone |
    //  | `inbox.policyExplain` | *even while the window is closed* | there is no window, and no background receive |
    //  | `inbox.folderExplain` | *Choosing a folder does not switch receiving on* | as above |
    //  | `inbox.folderAccessDenied` | *macOS refused access… Choose it again* | no panel, no grant, nothing to renew |
    //  | `inbox.folderUnresolvable` | *was renamed, or is on a disk that isn't connected* | it is inside the app |
    //  | `inbox.folderNotWritable` | *or choose another one* | there is no other one |
    //  | `inbox.blockedPermission` | *Choose the folder again to renew permission* | as above |
    //  | `inbox.blockedDirectory` | *Reconnect the disk, or choose another folder* | as above |
    //  | `inbox.blockedNameConflict` | *Open your receive folder* (Finder) | the route is the Files app |
    //  | `inbox.blockedDecrypt` | *this Mac's key* | this device's key |
    //
    // What is deliberately NOT duplicated is everything whose advice is already
    // platform-neutral — every status line, every ask, every failure, the
    // timeline and the composer — so the two platforms cannot drift into
    // explaining one rule two ways. `IOSInboxCopy` is where the eleven
    // substitutions are made, and it is the only thing that reads them.

    /// What the Device Inbox is on this device: a destination the account's own
    /// devices can send to, with no folder to choose and nothing to configure
    /// beyond the one consent below.
    case inboxIOSExplain = "inbox.iosExplain"
    case inboxIOSSignedOutBody = "inbox.iosSignedOutBody"
    /// The receiving consent, stated with the limit that actually applies here.
    case inboxIOSPolicyExplain = "inbox.iosPolicyExplain"
    /// **The foreground-only statement, and the single most important sentence
    /// on the iOS Device Inbox.**
    ///
    /// Explain the short, discretionary iOS grace period and foreground catch-up.
    case inboxIOSForegroundOnly = "inbox.iosForegroundOnly"
    /// %@ — the Files-app route deliveries land under.
    case inboxIOSFolderExplain = "inbox.iosFolderExplain"
    case inboxIOSFolderAccessDenied = "inbox.iosFolderAccessDenied"
    case inboxIOSFolderUnresolvable = "inbox.iosFolderUnresolvable"
    case inboxIOSFolderNotWritable = "inbox.iosFolderNotWritable"
    case inboxIOSBlockedPermission = "inbox.iosBlockedPermission"
    case inboxIOSBlockedDirectory = "inbox.iosBlockedDirectory"
    case inboxIOSBlockedNameConflict = "inbox.iosBlockedNameConflict"
    case inboxIOSBlockedDecrypt = "inbox.iosBlockedDecrypt"
    case inboxIOSBlockedInternal = "inbox.iosBlockedInternal"
    /// The three terminal failures whose macOS wording names a Mac.
    ///
    /// `inbox.failedUnknown` is deliberately absent from this list: it says
    /// *this version*, not *this Mac*, and is already true on both platforms.
    /// The other three each name the machine — and `failedKey` also names the
    /// keychain and tells the user to unlock it, which is a macOS action with no
    /// iOS equivalent.
    case inboxIOSFailedEnrolment = "inbox.iosFailedEnrolment"
    case inboxIOSFailedKey = "inbox.iosFailedKey"
    case inboxIOSFailedIdentity = "inbox.iosFailedIdentity"
    /// No device has ever sent to this one, and this one has sent to none.
    ///
    /// A distinct sentence from `inbox.timelineEmpty`, which is about ONE
    /// device's history. This is the whole list being empty, and its remedy is
    /// different: there is nothing to open, so it names what would fill it.
    case inboxIOSConversationsEmpty = "inbox.iosConversationsEmpty"
    /// %@ — the spoken name of a conversation row, so VoiceOver hears which
    /// device a row opens rather than five identically-labelled buttons.
    case inboxIOSOpenConversation = "inbox.iosOpenConversation"
    /// This Mac has no body for an outgoing message row — the plan was staged
    /// and the process died before the body was written. Said out loud rather
    /// than rendered as an empty row.
    case inboxSentMessageMissing = "inbox.sentMessageMissing"
    case inboxMessageExpand = "inbox.messageExpand"
    case inboxMessageCollapse = "inbox.messageCollapse"

    // MARK: - what one outgoing row may claim
    //
    // `saved` is the only arrival, and it is reachable from one predicate:
    // `InboxSendActivity.isSavedOnTarget`. The other five say what this Mac
    // knows, which is never more than "it left here".

    case inboxSentStateStaged = "inbox.sentStateStaged"
    case inboxSentStateSending = "inbox.sentStateSending"
    case inboxSentStateCreated = "inbox.sentStateCreated"
    case inboxSentStateSaved = "inbox.sentStateSaved"
    case inboxSentStateStopped = "inbox.sentStateStopped"
    case inboxSentStateUnknown = "inbox.sentStateUnknown"

    // MARK: - local deletion, which is never a recall
    //
    // Every verb here names THIS MAC, and it does so in the button rather than
    // only in the explanation: the action label is read first and is the last
    // thing on screen before the deed. The bodies then say the two facts a
    // person needs — the other device keeps its copy, and files already in the
    // receive folder are not touched.

    case inboxIOSEntryDelete = "inbox.iosEntryDelete"
    case inboxIOSConversationDelete = "inbox.iosConversationDelete"
    case inboxEntryDelete = "inbox.entryDelete"
    case inboxEntryDeleteTitle = "inbox.entryDeleteTitle"
    /// %@ — the other device.
    case inboxEntryDeleteBody = "inbox.entryDeleteBody"
    /// The extra sentence for a delivery that is still running: it continues,
    /// and where the control that would actually end it is.
    ///
    /// It POINTS at that control rather than duplicating it.
    /// `DeliveryActionButton` is the only place in macOS that activates a
    /// delivery action, because it is where "which cancel applies", "does this
    /// need a credential" and "does this have to warn that the delivery may
    /// still arrive" are decided. A second copy inside a deletion dialog would
    /// be the one that forgot the warning.
    case inboxEntryDeleteRunningBody = "inbox.entryDeleteRunningBody"
    case inboxConversationDelete = "inbox.conversationDelete"
    /// %@ — how many rows the open conversation is showing.
    case inboxConversationDeleteTitle = "inbox.conversationDeleteTitle"
    /// %@ — the other device.
    case inboxConversationDeleteBody = "inbox.conversationDeleteBody"
    case inboxDeleteConfirmAction = "inbox.deleteConfirmAction"
    /// The row's own command menu, named for assistive technology.
    case inboxEntryMenu = "inbox.entryMenu"

    /// Where those messages live, said once, under the section.
    ///
    /// It names the one fact a reader of this list needs and cannot see: a
    /// message is NOT in their receive folder, so there is no file to go and
    /// look for. It deliberately states no retention — nothing deletes these on
    /// a schedule, so there is no schedule to describe.
    case inboxMessagesExplain = "inbox.messagesExplain"

    /// %@ — how many further messages this account holds beyond the ones drawn.
    ///
    /// Counted rather than dropped, for the same reason `inbox.moreFiles` is: a
    /// section that silently stopped at its display bound would under-report
    /// what this Mac is holding. A separate key from `inbox.moreFiles` so the
    /// two cannot drift into each other, and because the noun differs in
    /// languages that inflect it.
    case inboxMoreMessages = "inbox.moreMessages"

    /// macOS will not show a delivery banner.
    ///
    /// The body is the load-bearing half: it has to say that receiving and saving
    /// are unaffected, because a user who reads only the headline concludes the
    /// Device Inbox has stopped working when in fact every file is still landing
    /// in their folder.
    case inboxBannersBlocked = "inbox.bannersBlocked"
    case inboxBannersBlockedBody = "inbox.bannersBlockedBody"
    case inboxOpenNotificationSettings = "inbox.openNotificationSettings"

    /// Open at Login is how residency RESUMES after a Mac login. It is
    /// deliberately not presented as evidence that the inbox is ready now, which
    /// is a different claim and one this checkbox cannot make.
    case inboxLoginNote = "inbox.loginNote"

    // MARK: - Help, below the controls on every browseable destination
    //
    // Six answers per screen, in the order somebody needs them: what it is for,
    // the shortest path, what Relayium can see, where things end up, what goes
    // wrong, and what to do about it. `HelpTopic` holds that shape, so a screen
    // cannot quietly answer four of the six.
    //
    // It was three steps and one question, which was enough to be a caption. The
    // three it did not answer — the boundary, the destination and the dead end —
    // are the ones somebody is actually stuck on, and each screen's old question
    // is now its `boundary`, which is where readers were looking for it.
    //
    // Only `purpose` is always on screen. Everything else is behind one button,
    // so length here costs a reader nothing until they ask for it.
    //
    // `help.guideLink` is rendered only where a maintained document actually
    // exists (`HelpPresentation.topic`), so it is one label rather than five.

    case helpHeading = "help.heading"
    case helpStepsHeading = "help.stepsHeading"
    case helpBoundaryHeading = "help.boundaryHeading"
    case helpWhereHeading = "help.whereHeading"
    case helpTroubleHeading = "help.troubleHeading"
    case helpGuideLink = "help.guideLink"
    /// The expandable button's state and its action, kept apart because
    /// assistive technology reads them for different reasons: the VALUE is what
    /// it is now, the HINT is what pressing it will do.
    case helpCollapsedValue = "help.collapsedValue"
    case helpExpandedValue = "help.expandedValue"
    case helpExpandHint = "help.expandHint"
    case helpCollapseHint = "help.collapseHint"

    /// The ⓘ on a settings row, which folds one row's optional explanation out
    /// of the page and behind a press. Separate from the Help card's labels
    /// because it explains ONE row rather than the whole screen, and because
    /// VoiceOver reads a button's label and its hint for different reasons.
    case rowExplainLabel = "row.explainLabel"
    case rowExplainHint = "row.explainHint"

    case helpLanPurpose = "help.lan.purpose"
    case helpLanStep1 = "help.lan.step1"
    case helpLanStep2 = "help.lan.step2"
    case helpLanStep3 = "help.lan.step3"
    case helpLanBoundary = "help.lan.boundary"
    case helpLanWhere = "help.lan.where"
    case helpLanFailure = "help.lan.failure"
    case helpLanRecovery = "help.lan.recovery"

    case helpCrossPurpose = "help.cross.purpose"
    case helpCrossStep1 = "help.cross.step1"
    case helpCrossStep2 = "help.cross.step2"
    case helpCrossStep3 = "help.cross.step3"
    case helpCrossBoundary = "help.cross.boundary"
    case helpCrossWhere = "help.cross.where"
    case helpCrossFailure = "help.cross.failure"
    case helpCrossRecovery = "help.cross.recovery"

    case helpStoredSendPurpose = "help.storedSend.purpose"
    case helpStoredSendStep1 = "help.storedSend.step1"
    case helpStoredSendStep2 = "help.storedSend.step2"
    case helpStoredSendStep3 = "help.storedSend.step3"
    case helpStoredSendBoundary = "help.storedSend.boundary"
    case helpStoredSendWhere = "help.storedSend.where"
    case helpStoredSendFailure = "help.storedSend.failure"
    case helpStoredSendRecovery = "help.storedSend.recovery"

    case helpInboxPurpose = "help.inbox.purpose"
    case helpInboxStep1 = "help.inbox.step1"
    case helpInboxStep2 = "help.inbox.step2"
    case helpInboxStep3 = "help.inbox.step3"
    case helpInboxBoundary = "help.inbox.boundary"
    case helpInboxWhere = "help.inbox.where"
    case helpInboxFailure = "help.inbox.failure"
    case helpInboxRecovery = "help.inbox.recovery"

    case helpAccountPurpose = "help.account.purpose"
    case helpAccountStep1 = "help.account.step1"
    case helpAccountStep2 = "help.account.step2"
    case helpAccountStep3 = "help.account.step3"
    case helpAccountBoundary = "help.account.boundary"
    case helpAccountWhere = "help.account.where"
    case helpAccountFailure = "help.account.failure"
    case helpAccountRecovery = "help.account.recovery"

    // MARK: - A20-A21: iOS help (A20) and received Device Inbox files (A21)
    //
    // One contiguous block. The iOS help keys are the iOS table in
    // `HelpPresentation.topic(forIOS:)`; the `inbox.received*` keys are the
    // Open / Share / Save to Files actions on a received files row.
    case helpIOSLanPurpose = "help.ios.lan.purpose"
    case helpIOSLanStep1 = "help.ios.lan.step1"
    case helpIOSLanStep2 = "help.ios.lan.step2"
    case helpIOSLanStep3 = "help.ios.lan.step3"
    case helpIOSLanBoundary = "help.ios.lan.boundary"
    case helpIOSLanWhere = "help.ios.lan.where"
    case helpIOSLanFailure = "help.ios.lan.failure"
    case helpIOSLanRecovery = "help.ios.lan.recovery"
    case helpIOSCrossPurpose = "help.ios.cross.purpose"
    case helpIOSCrossStep1 = "help.ios.cross.step1"
    case helpIOSCrossStep2 = "help.ios.cross.step2"
    case helpIOSCrossStep3 = "help.ios.cross.step3"
    case helpIOSCrossBoundary = "help.ios.cross.boundary"
    case helpIOSCrossWhere = "help.ios.cross.where"
    case helpIOSCrossFailure = "help.ios.cross.failure"
    case helpIOSCrossRecovery = "help.ios.cross.recovery"
    case helpIOSStoredSendPurpose = "help.ios.storedSend.purpose"
    case helpIOSStoredSendStep1 = "help.ios.storedSend.step1"
    case helpIOSStoredSendStep2 = "help.ios.storedSend.step2"
    case helpIOSStoredSendStep3 = "help.ios.storedSend.step3"
    case helpIOSStoredSendBoundary = "help.ios.storedSend.boundary"
    case helpIOSStoredSendWhere = "help.ios.storedSend.where"
    case helpIOSStoredSendFailure = "help.ios.storedSend.failure"
    case helpIOSStoredSendRecovery = "help.ios.storedSend.recovery"
    case helpIOSInboxPurpose = "help.ios.inbox.purpose"
    case helpIOSInboxStep1 = "help.ios.inbox.step1"
    case helpIOSInboxStep2 = "help.ios.inbox.step2"
    case helpIOSInboxStep3 = "help.ios.inbox.step3"
    case helpIOSInboxBoundary = "help.ios.inbox.boundary"
    case helpIOSInboxWhere = "help.ios.inbox.where"
    case helpIOSInboxFailure = "help.ios.inbox.failure"
    case helpIOSInboxRecovery = "help.ios.inbox.recovery"
    case helpIOSAccountPurpose = "help.ios.account.purpose"
    case helpIOSAccountStep1 = "help.ios.account.step1"
    case helpIOSAccountStep2 = "help.ios.account.step2"
    case helpIOSAccountStep3 = "help.ios.account.step3"
    case helpIOSAccountBoundary = "help.ios.account.boundary"
    case helpIOSAccountWhere = "help.ios.account.where"
    case helpIOSAccountFailure = "help.ios.account.failure"
    case helpIOSAccountRecovery = "help.ios.account.recovery"
    case inboxReceivedOpen = "inbox.receivedOpen"
    case inboxReceivedShare = "inbox.receivedShare"
    case inboxReceivedSave = "inbox.receivedSave"
    /// %@ — the received file names.
    case inboxReceivedOpenLabel = "inbox.receivedOpenLabel"
    /// %@ — the received file names.
    case inboxReceivedShareLabel = "inbox.receivedShareLabel"
    /// %@ — the received file names.
    case inboxReceivedSaveLabel = "inbox.receivedSaveLabel"
    case inboxReceivedAllMissing = "inbox.receivedAllMissing"
    case inboxReceivedSomeMissing = "inbox.receivedSomeMissing"
    /// %@ — the Files app route to the receive folder.
    case inboxReceivedFolderNote = "inbox.receivedFolderNote"
    /// %@ — the Files app route to the receive folder.
    case inboxReceivedUnavailable = "inbox.receivedUnavailable"

    // MARK: - Sending to one of the account's own devices (iOS → Mac/CLI)
    //
    // The rules this whole section is written against:
    //
    //  1. **An upload is not a delivery.** There is exactly ONE arrival sentence
    //     here, `send.stateSaved`, and it is reachable only from central
    //     reporting that a target device authenticated, verified and atomically
    //     committed the files. `send.stateUploading` says the opposite in so
    //     many words, because a progress bar that finishes is the exact place a
    //     person concludes their file has landed.
    //  2. **A refusal keeps its name.** Every block and every create refusal has
    //     its own sentence, because the remedies are in different places — on
    //     the other device, in the account, or in a later version of this app —
    //     and an empty list or a generic failure hides which.
    //  3. **Nothing here names a file, a path, a device id or a task id.** A
    //     rejection contributes a token this protocol already defines.
    //
    // These deliberately DO name a Mac and the command line: unlike the copy in
    // `iosSendSurface`, which describes the device in the user's hand, these
    // describe the TARGET, and "set up Device Inbox on a computer somewhere"
    // would be advice nobody could follow.

    case sendDeviceHeading = "send.deviceHeading"
    case sendDeviceExplain = "send.deviceExplain"
    case sendLinkHeading = "send.linkHeading"
    case sendLinkExplain = "send.linkExplain"
    case sendChooseHow = "send.chooseHow"
    // The refresh control reuses `common.refresh`: a second word for the same
    // action in one corner of one screen is a second thing to translate and a
    // second thing to keep consistent.
    case sendDeviceChooseTarget = "send.deviceChooseTarget"
    case sendDeviceLoading = "send.deviceLoading"
    case sendDeviceNone = "send.deviceNone"
    case sendDeviceNoneHelp = "send.deviceNoneHelp"
    case sendDeviceUnreachable = "send.deviceUnreachable"
    case sendDeviceUnauthorized = "send.deviceUnauthorized"
    case sendDeviceBlockedHeading = "send.deviceBlockedHeading"
    /// A recovered delivery records the device ID and deliberately not its name.
    case sendDeviceUnknownTarget = "send.deviceUnknownTarget"
    case sendTargetOnline = "send.targetOnline"
    case sendTargetOffline = "send.targetOffline"

    // MARK: - one device at a time
    //
    // The macOS Device Inbox landing page used to carry the file picker, the
    // device list and the Send button as three sibling sections of one form,
    // directly under the receiving controls — so the screen offered "choose
    // files", "choose a folder to receive into" and "choose a device" with
    // nothing saying which belonged to which direction. These name the repair:
    // a list of the account's own devices, and a screen belonging to ONE of them
    // that the content controls live on.
    //
    // `send.contentAction` is deliberately a verb phrase rather than "Send":
    // it opens a screen, and a row whose button said Send would promise that
    // pressing it sends something.

    case sendMyDevicesHeading = "send.myDevicesHeading"
    case sendMyDevicesExplain = "send.myDevicesExplain"
    case sendDeviceRename = "send.deviceRename"
    case sendDeviceRenameFailed = "send.deviceRenameFailed"
    case sendContentAction = "send.contentAction"
    /// The way back to the device list, named by where it goes rather than by
    /// the word Back — which on a Mac names a browser control and says nothing
    /// about what is on the other side of it.
    case sendBackToDevices = "send.backToDevices"
    case sendActiveHeading = "send.activeHeading"

    // The two kinds one delivery may be, each its own group with its own Send.
    // Never both at once: a mixed manifest is refused by the codec, so offering
    // a message with an attachment could only ever produce a delivery no
    // receiver accepts. Choosing files and choosing a folder are two ACTIONS of
    // the one file kind — `NSOpenPanel` has to be told whether a file is a legal
    // choice, and a chosen folder keeps its hierarchy inside the seal.
    case sendKindMessage = "send.kindMessage"
    case sendKindFiles = "send.kindFiles"
    case sendChooseFolders = "send.chooseFolders"

    // The message composer. `%1$@ of %2$@` is measured in BYTES, because that is
    // the bound the manifest declares and the receiver re-measures — a count of
    // characters would tell the user they had spent a quarter of a limit they
    // had in fact reached.
    case sendMessageLabel = "send.messageLabel"
    case sendMessagePlaceholder = "send.messagePlaceholder"
    case sendMessageSize = "send.messageSize"
    // The same bound as what is left or what is over, in exact bytes. The size
    // line above rounds to one decimal of a KB, so at the limit and one byte
    // past it both read "64.0 KB of 64.0 KB"; these are what tell them apart.
    case sendMessageRemaining = "send.messageRemaining"
    case sendMessageOverLimit = "send.messageOverLimit"
    case sendMessageAction = "send.messageAction"

    // Truthful qualifications on a send that IS allowed, said BEFORE the file is
    // encrypted and uploaded rather than after.
    case sendCaveatNeedsApproval = "send.caveatNeedsApproval"
    case sendCaveatDirectoryNotReady = "send.caveatDirectoryNotReady"
    case sendCaveatQueuedUntilOnline = "send.caveatQueuedUntilOnline"

    // Why a device may not be sent to. One per distinct remedy.
    case sendBlockUnusableIdentifier = "send.blockUnusableIdentifier"
    case sendBlockNotEnrolled = "send.blockNotEnrolled"
    case sendBlockRevoked = "send.blockRevoked"
    case sendBlockCannotReceive = "send.blockCannotReceive"
    case sendBlockUnsupportedCapability = "send.blockUnsupportedCapability"
    case sendBlockUnsupportedKey = "send.blockUnsupportedKey"
    case sendBlockReceiveOff = "send.blockReceiveOff"

    // The three local phases…
    case sendStateStaged = "send.stateStaged"
    case sendStatePreparing = "send.statePreparing"
    case sendStateUploading = "send.stateUploading"
    case sendStateCreating = "send.stateCreating"
    // …and central's own state, which is the only authority on arrival.
    case sendStateQueued = "send.stateQueued"
    case sendStateNotified = "send.stateNotified"
    case sendStateDownloading = "send.stateDownloading"
    case sendStateVerifying = "send.stateVerifying"
    case sendStateSaved = "send.stateSaved"
    case sendStateAttention = "send.stateAttention"
    case sendStateExpired = "send.stateExpired"
    case sendStateRevoked = "send.stateRevoked"
    case sendStateFailedRetryable = "send.stateFailedRetryable"
    case sendStateFailedTerminal = "send.stateFailedTerminal"
    /// The ambiguous outcome. It has to say that nothing was deleted, because
    /// the safe behaviour — keeping everything — looks like a stuck send.
    case sendStateUnknown = "send.stateUnknown"

    // Why one attempt stopped.
    case sendErrorNotADelivery = "send.errorNotADelivery"
    case sendErrorContentKey = "send.errorContentKey"
    case sendErrorUpload = "send.errorUpload"
    case sendErrorUploadQuota = "send.errorUploadQuota"
    case sendErrorUploadDailyQuota = "send.errorUploadDailyQuota"
    case sendErrorUploadMonthlyTraffic = "send.errorUploadMonthlyTraffic"
    case sendErrorUploadRateLimited = "send.errorUploadRateLimited"
    case sendErrorTargetMissing = "send.errorTargetMissing"
    case sendErrorStaleKey = "send.errorStaleKey"
    case sendErrorSeal = "send.errorSeal"
    case sendErrorRefused = "send.errorRefused"
    case sendErrorNotAuthorized = "send.errorNotAuthorized"
    case sendErrorRecoveryWrite = "send.errorRecoveryWrite"
    case sendErrorRecoveryRead = "send.errorRecoveryRead"
    case sendErrorNoTask = "send.errorNoTask"
    case sendErrorNoLongerQueryable = "send.errorNoLongerQueryable"
    case sendErrorConflict = "send.errorConflict"
    case sendErrorAlreadyBound = "send.errorAlreadyBound"
    case sendErrorObjectUnavailable = "send.errorObjectUnavailable"
    case sendErrorQueueFull = "send.errorQueueFull"
    /// Whether the UPLOAD finished could not be confirmed. No task was ever
    /// requested, and nothing will be uploaded again on its own.
    case sendErrorUploadUnconfirmed = "send.errorUploadUnconfirmed"
    /// Terminal dispositions: nothing re-uploads these; a new send is the
    /// user's own decision.
    case sendErrorUploadNotCompleted = "send.errorUploadNotCompleted"
    case sendErrorUploadNoLongerStored = "send.errorUploadNoLongerStored"
    case sendErrorUploadOlderVersion = "send.errorUploadOlderVersion"
    /// A pre-v2 delivery whose create may have been sent: it may still arrive.
    case sendErrorUploadOlderVersionMayArrive = "send.errorUploadOlderVersionMayArrive"
    /// A recorded state this build cannot interpret. Never read as a known one.
    case sendErrorUploadUnrecognizedState = "send.errorUploadUnrecognizedState"
    /// The same, where a create may have been sent: it may still arrive.
    case sendErrorUploadUnrecognizedMayArrive = "send.errorUploadUnrecognizedMayArrive"
    case sendErrorOwnershipConflict = "send.errorOwnershipConflict"

    // Refusals of one user action, decided before a byte moves.
    case sendRefusalNoSelection = "send.refusalNoSelection"
    case sendRefusalNoTarget = "send.refusalNoTarget"
    case sendRefusalNotSignedIn = "send.refusalNotSignedIn"
    case sendRefusalStaging = "send.refusalStaging"
    case sendRefusalKeyStorage = "send.refusalKeyStorage"
    case sendRefusalAlreadySending = "send.refusalAlreadySending"
    case sendRefusalMessageEmpty = "send.refusalMessageEmpty"
    case sendRefusalMessageTooLong = "send.refusalMessageTooLong"

    case sendActionStop = "send.actionStop"
    case sendActionCancelDelivery = "send.actionCancelDelivery"
    case sendCancelRefused = "send.cancelRefused"
    /// The warning discarding an AMBIGUOUS send has to carry.
    case sendDiscardMayArrive = "send.discardMayArrive"

    case sendOutstandingHeading = "send.outstandingHeading"
    case sendOutstandingExplain = "send.outstandingExplain"

    // MARK: macOS reference shell (2026-09-16)
    case navHideSidebar = "nav.hideSidebar"
    case navShowSidebar = "nav.showSidebar"
    case navCrossNetworkShort = "nav.crossNetworkShort"
    case navLanTransferTagline = "nav.lanTransferTagline"
    case navCrossNetworkTagline = "nav.crossNetworkTagline"
    case navStoredSendTagline = "nav.storedSendTagline"
    case navStoredReceiveTagline = "nav.storedReceiveTagline"
    case navDeviceInboxTagline = "nav.deviceInboxTagline"
    case toolbarStatusReceiving = "toolbar.statusReceiving"
    case toolbarStatusJoining = "toolbar.statusJoining"
    case toolbarStatusReconnecting = "toolbar.statusReconnecting"
    case toolbarStatusPaused = "toolbar.statusPaused"
    case toolbarStatusOff = "toolbar.statusOff"
    case toolbarStatusConnecting = "toolbar.statusConnecting"
    case toolbarStatusConnected = "toolbar.statusConnected"
    case toolbarStatusEnded = "toolbar.statusEnded"
    case toolbarStatusReady = "toolbar.statusReady"
    case toolbarStatusCreatingCode = "toolbar.statusCreatingCode"
    case toolbarStatusWaiting = "toolbar.statusWaiting"
    case toolbarStatusCodeExpired = "toolbar.statusCodeExpired"
    case toolbarStatusFailed = "toolbar.statusFailed"
    case nearbyEncryptedNoAccount = "nearby.encryptedNoAccount"
    case nearbyNamesDisclaimerShort = "nearby.namesDisclaimerShort"
    case nearbyVisibleNameLabel = "nearby.visibleNameLabel"
    case nearbyAddressLabel = "nearby.addressLabel"
    case nearbyDeviceOnline = "nearby.deviceOnline"
    case nearbyDeviceNeedsUpdate = "nearby.deviceNeedsUpdate"
    case verifySecurityHeading = "verify.securityHeading"
    case verifyToggleShort = "verify.toggleShort"
    case verifyToggleDetail = "verify.toggleDetail"
    case verifyEncryptionLabel = "verify.encryptionLabel"
    case verifyEncryptionValue = "verify.encryptionValue"
    case pairingCopyCode = "pairing.copyCode"
    case pairingNewCodeShort = "pairing.newCodeShort"
    case pairingPassItOn = "pairing.passItOn"
    case pairingCodePlaceholder = "pairing.codePlaceholder"
    case workspaceJoinHeading = "workspace.joinHeading"
    case macLinkOtherTransfers = "mac.link.otherTransfers"
    case macNearbyEmptyRosterOpen = "mac.nearby.emptyRosterOpen"
    case macPairCreateHeading = "mac.pair.createHeading"
    case macPairJoinHeading = "mac.pair.joinHeading"
    case directJoinNoAccountShort = "direct.joinNoAccountShort"
    case nearbyListeningConsentShort = "nearby.listeningConsentShort"
    case nearbyAddressesPrivacyShort = "nearby.addressesPrivacyShort"
    case nearbySavedToDownloadsShort = "nearby.savedToDownloadsShort"
    case pairingShareLinkToggle = "pairing.shareLinkToggle"

    // MARK: macOS all-surface alignment (2026-09-16)
    case settingsStartupHeading = "settings.startupHeading"
    case settingsShareMenuHeading = "settings.shareMenuHeading"
    case settingsCheckingHeading = "settings.checkingHeading"
    case settingsThisVersionHeading = "settings.thisVersionHeading"
    case inboxNotificationsHeading = "inbox.notificationsHeading"
    case inboxConversationsEmpty = "inbox.conversationsEmpty"

    // MARK: macOS Device Inbox check now (2026-09-16)
    case inboxCheckNow = "inbox.checkNow"
    case inboxChecking = "inbox.checking"
    case inboxCheckNothingNew = "inbox.checkNothingNew"
    case inboxCheckDone = "inbox.checkDone"
    case inboxCheckFailed = "inbox.checkFailed"

    // MARK: - A17-A19 iOS browser sign-in, password reset request, version support (2026-09-23)
    /// Beside the iOS browser sign-in button: who it is for.
    case loginBrowserHint = "login.browserHint"
    /// The device flow is waiting for the approval in the browser sheet.
    case loginBrowserWaiting = "login.browserWaiting"
    /// The sign-in form's way to the reset-link request.
    case loginForgotPassword = "login.forgotPassword"
    /// Title of the reset-link request sheet.
    case loginResetTitle = "login.resetTitle"
    /// What the reset sheet does, and where the reset itself happens.
    case loginResetBody = "login.resetBody"
    /// The reset sheet's submit button.
    case loginResetSend = "login.resetSend"
    /// A reset-link request in flight.
    case loginResetSending = "login.resetSending"
    /// %@ — the address, as typed. Identical whether or not an account uses it: the endpoint never says, and neither may this sentence.
    case loginResetRequested = "login.resetRequested"
    /// The Account tab's version card.
    case versionTitle = "version.title"
    /// %@ — marketing version; %@ — build number.
    case versionCurrent = "version.current"
    /// How this build was installed.
    case versionChannelAppStore = "version.channelAppStore"
    /// How this build was installed.
    case versionChannelTestFlight = "version.channelTestFlight"
    /// A build no store can update.
    case versionChannelDevelopment = "version.channelDevelopment"
    /// No newer build on this installation's channel.
    case versionStateCurrent = "version.stateCurrent"
    /// %@ — the newer version this channel can install.
    case versionStateAvailable = "version.stateAvailable"
    /// %@ — the newer version this channel can install.
    case versionStateRecommended = "version.stateRecommended"
    /// %@ — the newer version this channel can install. A notice, never a lockout.
    case versionStateRequired = "version.stateRequired"
    /// The bundle's version could not be read.
    case versionStateUnknown = "version.stateUnknown"
    /// Opens the App Store product page.
    case versionUpdateAppStore = "version.updateAppStore"
    /// Opens the TestFlight app.
    case versionUpdateTestFlight = "version.updateTestFlight"
    /// TestFlight could not be opened.
    case versionTestFlightUnavailable = "version.testFlightUnavailable"
}

/// Keys whose value depends on a count.
///
/// Separate from `L10nKey` because their catalog entries are a FAMILY —
/// `selection.files.one`, `selection.files.other`, and for Arabic four more —
/// and the integrity test has to check a different thing for them: exactly the
/// categories `PluralRule` says the language can produce, no more and no fewer.
public enum PluralKey: String, CaseIterable, Sendable {
    /// %@ — how many devices the same-network roster shows right now.
    case nearbyDevicesNearby = "nearby.devicesNearby"
    /// %@ — the count.
    case selectionFiles = "selection.files"
    /// %@ — the count.
    case selectionFolders = "selection.folders"
    /// %@ — the count.
    case selectionEmptyFolders = "selection.emptyFolders"
    /// %@ — the count.
    case downloadFileCount = "download.fileCount"
    /// %@ — the count.
    case downloadSavedFiles = "download.savedFiles"
    /// %@ — the count.
    case notifyFilesReady = "notify.filesReady"
    /// %@ — the count.
    case accountFileDownloadedTimes = "account.fileDownloadedTimes"
    /// %@ — the count.
    case usageResetsInDays = "usage.resetsInDays"
    /// %@ — how many ITEMS the share sheet handed over.
    ///
    /// Deliberately not `downloadFileCount`. A provider is one thing the user
    /// shared, and a shared folder is one provider and a thousand files — so
    /// "3 files" for three providers is a number this extension has not measured
    /// and, before the walk, cannot know. The copying label counts staged files
    /// and is measured; this one counts what the sheet handed over and says so.
    case shareItemCount = "share.itemCount"
    /// %@ — how many files one Device Inbox delivery durably saved. A COUNT,
    /// never a list: this string reaches a notification banner, which macOS shows
    /// on a locked screen.
    case inboxSavedFiles = "inbox.savedFiles"
    /// %@ — how many deliveries central is holding for the user's answer.
    case inboxWaitingDeliveries = "inbox.waitingDeliveries"

    /// The catalog key for one category of this plural.
    public func key(_ category: PluralCategory) -> String {
        "\(rawValue).\(category.rawValue)"
    }
}
