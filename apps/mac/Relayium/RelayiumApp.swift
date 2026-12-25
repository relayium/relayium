import SwiftUI
import RelayiumAppKit
// For the two protocol values the pairing-code fallback carries — the room's
// deterministic `Role` and the `ICEConfig` its code was issued — which reach
// this scene as themselves rather than as anything it re-derives.
import RelayiumKit

// **This file is shared source, compiled into BOTH macOS products**, and it does
// not import Sparkle. The update mechanism is the one thing the two builds
// cannot agree on — the direct download updates itself, the App Store build is
// updated by the App Store, and shipping Sparkle in the latter is grounds for
// rejection — so it reaches this scene through the distribution seam
// (`AppUpdates`, `AppUpdatesMenuItem`), whose two implementations are each a
// member of exactly one target. See `Distribution/DirectDistribution.swift`.

/// Refuses a silent exit while work or the only text-history copy is at risk.
///
/// Deferring background `URLSession` to R3 means a transfer dies with the app.
/// That is a deliberate deferral, so this round owns its consequence rather than
/// letting a user discover it by losing an upload they watched for two minutes.
@MainActor
final class AppQuitGuard: NSObject, NSApplicationDelegate {
    /// Set by the scene once the models exist. A closure rather than references
    /// so the delegate holds no opinion about what a transfer is.
    var isTransferRunning: (() -> Bool)?
    var hasLocalText: (() -> Bool)?
    var cancelTransfers: (() -> Void)?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let risk = QuitPresentation.risk(transferRunning: isTransferRunning?() == true,
                                         hasLocalText: hasLocalText?() == true)
        guard let prompt = QuitPresentation.prompt(for: risk) else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = prompt.title
        alert.informativeText = prompt.body
        alert.addButton(withTitle: prompt.quitAction)
        alert.addButton(withTitle: prompt.stayAction)
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        cancelTransfers?()
        return .terminateNow
    }

    /// The menu bar — not the window — is what makes this Mac reachable. The room
    /// socket, an in-flight transfer and `MenuBarExtra` all outlive the window, so
    /// closing it must not end the process. Quit is still ⌘Q, still guarded by
    /// `applicationShouldTerminate` above.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Finder's **Open With**, and a drop on the Dock icon.
    ///
    /// **The `urls` are empty here, and that is not a bug to work around.**
    /// Measured on this tree: SwiftUI's own app delegate consumes an open and
    /// re-publishes each URL through the scene's `onOpenURL` — including
    /// `file://` ones — and then calls this method with nothing left in it. The
    /// probe that established it logged `onOpenURL file:///…/qa-sample.txt`
    /// followed one millisecond later by `application(_:open:) got 0 urls`. So
    /// the payload arrives at the scene, and this method's only remaining job is
    /// the one the scene cannot do.
    ///
    /// That job is showing the window. The most native case for this feature is
    /// also the one where there is nothing on screen: the app is resident in the
    /// menu bar with its window closed, the user picks Open With, and without
    /// this the files stage correctly into a window nobody can see.
    ///
    /// The array is still forwarded rather than ignored. It is empty on every
    /// macOS this tree has been run on, so that branch is not exercised today —
    /// but the failure it covers is silent, and a version of this method that
    /// dropped a non-empty array on the floor would lose the user's files with
    /// no error anywhere.
    func application(_ application: NSApplication, open urls: [URL]) {
        showTheMainWindow()
        if !urls.isEmpty { didOpenFiles?(urls) }
    }

    /// Where opened files would go if AppKit stopped emptying the array above.
    ///
    /// Wired to the same app-scoped router `onOpenURL` feeds, so the fallback is
    /// a working path rather than a comment.
    var didOpenFiles: (([URL]) -> Void)?

    /// Bring the window back when files arrive and it is closed.
    ///
    /// `SwiftUI.Window` is a single persistent window rather than a group, so
    /// closing it orders it out instead of releasing it, and it is still in
    /// `NSApp.windows` to be ordered back. That is exactly why this app's main
    /// scene is a `Window`; against a `WindowGroup` there would be nothing here
    /// to find, and re-creating one would be the second window the whole shell
    /// is designed to prevent.
    ///
    /// Which window, and why not simply the first titled one. This process owns
    /// several `NSWindow`s and three of them are titled: the shell, Sparkle's
    /// update window, and the quit-guard `NSAlert` this same class puts up. The
    /// first-titled rule would order whichever AppKit happened to list first,
    /// so an Open With during an update check could raise the updater and leave
    /// the staged files invisible — the exact bug this method exists to prevent.
    ///
    /// `canBecomeMain` is the property that separates them: only a real document
    /// window can become the app's main window. An alert is a modal panel and
    /// the `MenuBarExtra`'s status item is not a main-window candidate either,
    /// so neither can be selected here regardless of ordering. `isSheet` is
    /// excluded as well, because a sheet reports its parent's capabilities while
    /// being the wrong thing to raise on its own.
    private func showTheMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        guard let window = NSApp.windows.first(where: {
            $0.canBecomeMain && $0.styleMask.contains(.titled) && $0.sheetParent == nil
        }) else { return }
        window.makeKeyAndOrderFront(nil)
    }
}

@main
struct RelayiumApp: App {
    /// Whatever this build's update mechanism is. Sparkle's updater in the
    /// direct download; an object that owns nothing in the App Store build.
    private let updates = AppUpdates()
    @NSApplicationDelegateAdaptor(AppQuitGuard.self) private var quitGuard
    /// Whether this app is frontmost. Read only to notice a return to `.active`,
    /// which is when a draft the Share extension staged in the meantime becomes
    /// collectable.
    @Environment(\.scenePhase) private var scenePhase
    // Assigned in `init` rather than defaulted inline, because the sign-out
    // coordinator built there needs a reference to it: a property's wrapped
    // value cannot be read from `init`, so the object has to exist as a local
    // first. Same shape the iOS app uses for the same reason.
    @StateObject private var session: AccountSession
    /// The link the OS handed this app, parsed and held until the shell has acted
    /// on it. App-scoped because `onOpenURL` can fire before the shell's
    /// subscription exists — a cold launch straight from a link, and on this
    /// platform also a link arriving while the unique window is closed — and
    /// `@Published` replays its current value to a late subscriber.
    @StateObject private var deepLinks = AppDeepLinkRouter()
    /// What that link then does. App-scoped for the sharper reason: a link that
    /// arrives mid-transfer is RETAINED and applied when the transfer stops, so
    /// the object holding it has to outlive both the window's view tree and, on
    /// this platform, the window itself — and it watches the models directly
    /// rather than through a view.
    @StateObject private var deepLinkRouting: AppDeepLinkCoordinator
    /// Files the OS opened with this app — Finder's Open With, a drop on the
    /// Dock icon. App-scoped for a reason the link router only half has: those
    /// files can arrive *as the launch*, before any scene exists, and they must
    /// still be staged once one does.
    @StateObject private var fileOpens = AppFileOpenRouter()
    /// Where those files go. App-scoped because the batch is retained until the
    /// pane it is addressed to is free to take it, and that pane may be
    /// mid-transfer — or its window closed — for the whole wait.
    @StateObject private var fileOpenRouting: AppFileOpenCoordinator
    // App-scoped rather than view-scoped: a transfer must survive the window's
    // view tree being rebuilt, and the quit guard has to be able to ask whether
    // one is running.
    @StateObject private var uploadModel: CloudUploadModel
    @StateObject private var downloadModel: CloudDownloadModel
    // Devices and stored files. App-scoped like the transfer models: a revoke or
    // a delete must survive the window's view tree being rebuilt, and it shares
    // the upload model's key store, so a link saved by an upload is the same one
    // this can rebuild.
    @StateObject private var accountManagement: AccountManagementModel
    // Leaving the account, from either direction, and the one object on this
    // list whose absence is a security defect rather than a lost transfer.
    // Revoking the current device kills this app's own bearer server-side, and
    // the response can arrive after the account destination has been replaced —
    // or after the window has been closed, which on this app does not end the
    // process. So the observer is app-scoped and subscribes in `init`, below.
    @StateObject private var signOut: AccountSignOutCoordinator
    /// **Whether this build is still one the product answers for.**
    ///
    /// App-scoped, and evaluated in `init` from the cached policy rather than
    /// from a request, so the very first frame is already correct: a model that
    /// started supported and turned blocking when a response came back would show
    /// a below-minimum build its whole product surface for the length of a
    /// network round trip — which is exactly the interval that matters.
    ///
    /// It reaches the network once per launch and can only ever be made stricter
    /// by what it finds there. Every failure — offline, a 500, a body that is not
    /// this schema, a document that would take the requirement below the floor
    /// compiled into this binary — leaves the state exactly as it was.
    @StateObject private var versionSupport: SupportedVersionModel
    // One preference object shared by both realtime models and the UI that
    // toggles it, so a change applies to the next session of either kind
    // without a relaunch.
    @StateObject private var verification: VerificationPreference
    // One discovery model for the whole app: it owns a single room socket, and
    // the NEARBY module's realtime models build their connections on that same
    // socket. The Direct module never touches it.
    @StateObject private var lanDiscovery: LanDiscoveryModel
    /// **The two independent transfer modules**, and the reason there are two.
    ///
    /// LAN Transfer and Cross-network Transfer used to be two screens over one
    /// set of models — one `RealtimeSessionModel`, one text model, one
    /// `LinkWorkspaceModel`, one `TransferPresence`. That made a session on
    /// either screen lock the other one entirely, made one `link/1` owner route
    /// two different rooms (so the LAN roster's churn cancelled pairing requests
    /// in flight), and made "cancel this screen" impossible to express. Each
    /// module now owns its own everything; see `TransferModule`.
    ///
    /// App-scoped, like every model it replaces, and that is what makes the
    /// owner's requirement true: navigating between the two destinations does
    /// not touch either module, so a live connection on one survives a visit to
    /// the other and is still connected on return.
    @StateObject private var transferModules: TransferModules
    // Background receive and the notifications it needs are app-scoped for the
    // same reason the transfer models are: both have to outlive the window.
    @StateObject private var nearbyReceive: NearbyReceiveModel
    // **There is no app-scoped transfer selection any more.**
    //
    // It held the one batch both real-time destinations staged before
    // connecting. They do not: Nearby and Pairing establish the session first
    // and the work is chosen inside it, so nothing writes such a store and
    // nothing reads one. Deleting it rather than leaving it injected is what
    // makes that structural — a later edit cannot reach for a shared staging
    // context that is not in the environment. `TransferStagingSection` survives
    // in source, dormant and constructed by nobody, for a future re-enable.
    @StateObject private var notifications: TransferNotificationCenter
    // Which destination is on screen. App-scoped rather than `@State` so the
    // selection survives the window's view tree being torn down and rebuilt: the
    // window is closable while the process keeps running, and reopening it from
    // the menu bar has to land where the user — or a deep link, or an incoming
    // session — last was. Built in `init` rather than defaulted inline because
    // the deep-link coordinator is constructed from this exact instance.
    @StateObject private var navigation: AppNavigationModel
    /// Whether this Mac starts Relayium at login. App-scoped because it is the
    /// settings scene's, and that scene is opened and closed independently of
    /// the main window — a view-scoped object would re-read the system on every
    /// open and lose a refusal the user has not yet read.
    @StateObject private var loginItem = LoginItemPreference(service: SystemLoginItem())
    /// The resident Device Inbox.
    ///
    /// App-scoped for the sharpest version of the reason every object above it
    /// is: this one runs with NO window at all. It claims, decrypts and commits
    /// deliveries while the user is in another app, and its own settings pane —
    /// which is where its state is rendered — may never be opened during the
    /// session in which a file arrives. A window-scoped or scene-scoped
    /// scheduler would stop the moment the window closed, which is precisely the
    /// case the whole capability exists for.
    @StateObject private var inbox: InboxController
    /// The Device Inbox's SEND half: this account's own devices as delivery
    /// targets.
    ///
    /// App-scoped for the sharpest version of the reason the receiver is. A
    /// device send outlives the screen that started it in three separate ways:
    /// SwiftUI tears an off-screen destination down mid-upload, a durable plan
    /// survives the process itself, and an account leaving has to cancel work no
    /// view is watching. Its session observation is installed in `init` for the
    /// last of those — a sign-out can land while the window is closed, which on
    /// this app is an ordinary running state.
    @StateObject private var inboxActions = InboxActions()
    @StateObject private var inboxSend: InboxSendModel
    /// Who the inbox is receiving for. Subscribed in `init` and never from a
    /// view, because a sign-out, an account switch or a session going
    /// `unavailable` must cancel the loop even while no window exists — the same
    /// reasoning, and the same shape, as `AccountSignOutCoordinator`.
    private let inboxSession: InboxSessionBridge
    /// Drafts the Share extension left in the App Group.
    ///
    /// Not a `@StateObject`: it publishes nothing and holds no state a view
    /// renders — it is asked a question on activation and answers with files.
    /// App-scoped all the same, because the answer must be given once per
    /// activation and not once per view that happens to be mounted.
    ///
    /// `makeSharedDraftStore()` is nil on an un-provisioned build, and the inbox
    /// takes that in its stride: nothing can arrive, so nothing does, and the
    /// rest of the app is unaffected.
    // UI acceptance must not adopt or retire drafts belonging to the installed
    // app. The ternary is lazy: a test launch never even opens the App Group.
    // UITestMode.isActive is always false in Release builds.
    private let sharedDrafts = SharedDraftInbox(
        store: UITestMode.isActive ? nil : AppEnvironment.makeSharedDraftStore())
    /// The app's one in-app purchase model, or `nil` in a build that does not
    /// sell — which is what the direct download's seam returns.
    ///
    /// **App-scoped, and not a `@StateObject`, for the same reason the drafts
    /// inbox above is neither: it is created once and never replaced.** What
    /// makes it app-scoped rather than owned by the account screen is the store's
    /// update stream. A renewal, a refund, an Ask-to-Buy approval and a purchase
    /// interrupted by a crash all arrive through it, at moments when no window
    /// need exist — this app's window is closable without ending the process —
    /// and each one has to reach the server and refresh the session.
    ///
    /// Assigned in `init` because both closures need the session, which is built
    /// there. It holds no bearer and no user of its own: it reads the credential
    /// at the moment of use and asks the session, not itself, what the account
    /// now holds.
    private let appleSubscription: AppleSubscriptionModel?

    /// The stable account identity that owns subscription reconciliation. This
    /// becomes non-nil only after session restoration or sign-in has completed,
    /// and changes across sign-out/account switching, so `.task(id:)` retries
    /// StoreKit's durable queue at exactly those boundaries.
    private var subscriptionAccountID: String? {
        guard case let .ready(user, _) = session.state else { return nil }
        return user.id
    }

    /// The strings live in a Swift-package resource bundle, while SwiftUI asks
    /// the app bundle which way to lay out the scene. macOS therefore kept an
    /// Arabic package catalog in a left-to-right app even though
    /// `CFBundleLocalizations` named Arabic. Resolve the same language the copy
    /// layer uses and make that answer explicit at both scene roots.
    ///
    /// **This resolves to `.leftToRight` for everything Relayium ships today.**
    /// Arabic was the only right-to-left catalog and it is frozen, so
    /// `isRightToLeft` answers `false` for `en` and `zh` alike — and for every
    /// archived preference, which now resolves to English. The seam is kept
    /// wired rather than replaced by a constant precisely because it is derived:
    /// restoring an RTL language is a change to `AppLanguage`, not a hunt for
    /// every scene root that forgot to ask.
    private var appLayoutDirection: LayoutDirection {
        L10n.current.isRightToLeft ? .rightToLeft : .leftToRight
    }

    @MainActor
    init() {
        // The models need the preference and the discovery model at
        // construction (they read both through closures), and a @StateObject
        // default value cannot reference another property — so all of them are
        // built here against one shared instance of each.
        let prefs = VerificationPreference(defaults: AppEnvironment.persistentDefaults)
        let nearby = AppEnvironment.makeLanDiscoveryModel()
        // Holds the exact socket an inbound attempt is being built on, so the
        // NEARBY model's inbound builder cannot reach for a room the offer never
        // came from. Owned by the receive model; the session models only read it.
        let inboundRoom = InboundRoom()
        // The pairing code's ONE socket, and the DIRECT module's alone. The
        // direct `LinkWorkspaceModel` opens it, watches it for a `link/1` peer,
        // and — when the peer speaks the older wire — leaves it here for that
        // module's legacy connection to be built on rather than closing it and
        // making the peer's already-sent offer land on nobody.
        let pairingRoom = LinkRoomHandle()

        // ── the Nearby module ────────────────────────────────────────────────
        //
        // Same-network only, in every direction. Its models are built with no
        // code path at all, so this module cannot mint, join or watch a pairing
        // code even if a later edit asked it to.
        // **The discovery room's observer, and nothing else.**
        //
        // `NearbyReceiveModel` is what keeps this Mac reachable — it is the
        // room's observer and the publisher the menu bar and the LAN screen read
        // their listening readiness from. It used to be constructed from the two
        // legacy session models because it also ADMITTED their sessions; this
        // build composes neither, so it is built through the listener-only seam
        // and admits nothing.
        //
        // An inbound legacy offer is answered with the tagged `busy` reply a
        // genuinely busy Mac sends, inside the model, before anything is
        // published or a responder is built — so the peer learns immediately
        // rather than waiting out a stall watchdog. An inbound `link/1` is a
        // different gate on a different frame and is unaffected.
        let receive = AppEnvironment.makeListeningOnlyNearbyReceiveModel(
            discovery: nearby, inboundRoom: inboundRoom)

        // Registered on the SAME discovery model, after background receive, so
        // the shipped interceptor keeps its position in the socket's routing
        // order. Built here rather than in a view because an open link outlives
        // the window.
        #if DEBUG
        let nearbyLink = UITestMode.usesOfflineTransfer
            ? UITestMode.makeNearbyLinkWorkspaceModel(verification: prefs, nearby: nearby)
            : AppEnvironment.makeNearbyLinkWorkspaceModel(verification: prefs, nearby: nearby)
        #else
        let nearbyLink = AppEnvironment.makeNearbyLinkWorkspaceModel(
            verification: prefs, nearby: nearby)
        #endif

        // ── the Direct module ────────────────────────────────────────────────
        //
        // A pairing code and the room it names, and no roster anywhere. It is
        // NOT a room observer of the discovery model, which is what stops the
        // same-network roster's churn from cancelling a pairing request in
        // flight — see `AppEnvironment.makeDirectLinkWorkspaceModel`.
        #if DEBUG
        // **The one substitution that made a real Direct session impossible.**
        // The offline fixture's ICE client sleeps for five minutes and its
        // `connectPairingSocket` answers a socket that never opens — so an
        // acceptance launch given this model joins a code, publishes
        // `.watching`, and no frame ever reaches the hub. Both native ends
        // then wait for each other forever, which is precisely the "neither
        // side promotes" measurement that was written up as a pairing-wire
        // defect. (`watchPairingCode` now opens the room and starts its ICE
        // read together, so the socket factory runs on every watch — which is
        // why the fixture answers a silent socket rather than trapping the
        // factory in a `preconditionFailure`.)
        let directLink = UITestMode.usesOfflineTransfer
            ? UITestMode.makeDirectLinkWorkspaceModel(
                verification: prefs, pairingRoom: pairingRoom)
            : AppEnvironment.makeDirectLinkWorkspaceModel(
                verification: prefs, pairingRoom: pairingRoom)
        #else
        let directLink = AppEnvironment.makeDirectLinkWorkspaceModel(
            verification: prefs, pairingRoom: pairingRoom)
        #endif

        // Each module wires its own liveness, availability and surface-idle
        // observation from its OWN presence — see `TransferModule.init`. Two
        // presences is the whole point: neither module can be locked, released
        // or refused by the other one's session.
        // The pairing code is its own object now, one per module. The Nearby
        // module's is never minted into — that screen has no control that mints
        // — and it exists so a module has one unconditional shape.
        let nearbyCode = AppEnvironment.makePairingCodeModel()
        #if DEBUG
        // The offline acceptance mint, for the launches that ask for one. Scoped
        // per fixture and to `usesOfflineTransfer`, so a LOOPBACK run still
        // mints against the real server — see `UITestMode.makePairingCodeModel`.
        let directCode = UITestMode.makePairingCodeModel()
            ?? AppEnvironment.makePairingCodeModel()
        #else
        let directCode = AppEnvironment.makePairingCodeModel()
        #endif
        let nearbyModule = TransferModule(route: .nearby, link: nearbyLink, code: nearbyCode)
        let directModule = TransferModule(route: .pairingCode, link: directLink, code: directCode)
        let modules = TransferModules(nearby: nearbyModule, direct: directModule)
        _transferModules = StateObject(wrappedValue: modules)

        // **There is no legacy adoption path on macOS any more.**
        //
        // What stood here took a watched pairing room whose peer turned out not
        // to speak `link/1`, handed its still-open socket to a legacy file or
        // text session, and moved the surface to whichever lane that session
        // ran. Every client at or above the published `1.3.7` minimum speaks
        // `link/1`, so the only peer that path could serve is one this build no
        // longer supports — and `AppEnvironment.makeDirectLinkWorkspaceModel`
        // now configures `legacyFallback: .terminateUnsupported`, which refuses
        // the room instead of handing it anywhere. `adoptLegacyRoom` and
        // `onLegacyFallbackBatch` are therefore never set on this platform;
        // `MacSurfaceGuardTests` asserts that by name, because a callback set
        // "just in case" is a route back to a transport that is gone.
        // A code stays on screen until a peer turns up on it. The moment the
        // room resolves to `link/1` the link has already published
        // `.requesting`, so clearing the digits cannot create an all-idle
        // ownership gap — and without this the spent code would reappear under
        // the connect controls after the link ended.
        directLink.onPairingLinkActivated = { directCode.cancel() }
        // **And the mirror: a room that ended WITHOUT producing a link.**
        //
        // A peer that could not speak `link/1`, a code the hub would not
        // resolve, a socket that closed before the room opened — on every one of
        // those the digits used to stay on screen with their QR and their
        // "waiting for the other device", over a socket that was already closed.
        // The rendezvous is gone, so the code that named it goes too; whatever
        // the surface should now be saying is published separately and is not
        // cleared by this.
        directLink.onPairingRoomRetired = { directCode.cancel() }
        // One key store for the whole app: the upload model writes a key here,
        // the account model reads it back and removes it with the object. Two
        // instances would still work — they address the same keychain items —
        // but building it once keeps the shared dependency visible rather than
        // implied by two constructors happening to agree.
        let storedKeys = UITestMode.makeStoredLinkKeyStore()
            ?? AppEnvironment.makeStoredLinkKeyStore()
        let uploads = AppEnvironment.makeUploadModel(
            keyStore: storedKeys,
            pending: AppEnvironment.makePendingUploadSupport(drafts: nil,
                root: UITestMode.pendingUploadRoot(), keys: UITestMode.makePendingUploadKeyStore(), durableShares: true),
            transport: UITestMode.makeAccountTransport())
        let downloads = AppEnvironment.makeDownloadModel(
            transport: UITestMode.makeAccountTransport())
        let management = AppEnvironment.makeAccountManagementModel(
            keyStore: storedKeys, transport: UITestMode.makeAccountTransport())
        _verification = StateObject(wrappedValue: prefs)
        _lanDiscovery = StateObject(wrappedValue: nearby)
        _nearbyReceive = StateObject(wrappedValue: receive)
        _uploadModel = StateObject(wrappedValue: uploads)
        _downloadModel = StateObject(wrappedValue: downloads)
        _accountManagement = StateObject(wrappedValue: management)
        let account = AppEnvironment.makeSession(tokenStore: UITestMode.makeTokenStore(),
                                                 transport: UITestMode.makeAccountTransport())
        _session = StateObject(wrappedValue: account)
        // Ordinary Share recovery belongs to the app, including menu-bar-only
        // operation. A view task would miss sign-out while its window is closed.
        uploads.observe(account.$state)
        // Subscribed HERE, in init, and not from a `.task` on any view or scene.
        // That is the whole point: the signal is raised by a network response
        // that can land after the account destination has been replaced by
        // another one, or after the unique window has been closed —
        // `applicationShouldTerminateAfterLastWindowClosed` is false and the
        // MenuBarExtra keeps the process up, so "no window" is an ordinary
        // running state here, not a shutdown. An observer with a view's or a
        // window's lifetime is an observer that is absent for exactly the
        // interval this defect occupies.
        //
        // The session goes in as a closure rather than as an object so the
        // coordinator's tests can hold a logout open and inspect the app while
        // the revocation is in flight.
        let leaving = AccountSignOutCoordinator(management: management,
                                                logOut: { await account.logOut() })
        leaving.observe(management.$needsSignOut)
        _signOut = StateObject(wrappedValue: leaving)
        // The version policy. Its cache is the app's own defaults in a shipped
        // launch and an in-memory one under acceptance, for the same reason the
        // keychain and the staging root are isolated there: a UI-test launch must
        // not write a policy into the installed product's defaults, and must not
        // inherit one either. The source is the production document; the refresh
        // that would reach it is skipped for acceptance at the scene root, so the
        // suite runs against the embedded floor and nothing leaves the machine.
        //
        // The version this policy is evaluated against is the BUNDLE's, except
        // in an acceptance launch that names another one. `appVersionOverride`
        // is nil in Release — the whole seam is inside `#if DEBUG` — and nil in
        // any Debug launch that is not a UI test, so a shipped process reaches
        // `bundleVersion()` unconditionally. It exists because the blocking
        // state is the one this suite cannot otherwise reach: every candidate
        // that can be built and signed is, by the release guard's own rule,
        // above the published minimum.
        _versionSupport = StateObject(wrappedValue: SupportedVersionModel(
            currentVersion: UITestMode.appVersionOverride
                ?? SupportedVersionModel.bundleVersion(),
            store: UITestMode.isActive
                ? InMemorySupportedVersionPolicyStore()
                : UserDefaultsSupportedVersionPolicyStore(defaults: AppEnvironment.persistentDefaults),
            source: HTTPSupportedVersionPolicySource()))
        // The purchase model, built from the session and from nothing else this
        // scene owns. Both closures read through to the session at the moment of
        // use rather than capturing its state, which is what keeps this object
        // from becoming a second thing to invalidate on sign-out.
        //
        // The UI-test seam comes first and is absent from Release, exactly like
        // the token store, the transport and the inbox controller above:
        // acceptance has to drive a purchase surface without a store and without
        // a server, and a shipped launch never evaluates it. In the direct
        // download both arms answer nil, so no purchase model exists at all.
        appleSubscription = UITestMode.makeSubscriptionModel(
            bearer: { account.bearerToken },
            refreshAccount: { await account.refresh() })
            ?? AppDistribution.makeSubscriptionModel(
                bearer: { account.bearerToken },
                accountID: {
                    guard case let .ready(user, _) = account.state else { return nil }
                    return user.id
                },
                refreshAccount: { await account.refresh() })
        _notifications = StateObject(wrappedValue: TransferNotificationCenter(
            uploadModel: uploads,
            downloadModel: downloads,
            modules: modules,
            receiveModel: receive))
        let routing = AppNavigationModel()
        _navigation = StateObject(wrappedValue: routing)
        // Admission happens before NearbyReceive builds or publishes an
        // inbound responder. The models alone are still idle during the short
        // interval after an outbound action has claimed its surface, so waiting
        // for AppShell's activeKind task would reject navigation only after the
        // inbound attempt had already reached the shared model.
        //
        // **No `shouldAcceptSession` override, and that is the stronger answer.**
        //
        // This composition builds no legacy session model, so there is nothing
        // for an inbound legacy offer to become — the model refuses it
        // structurally, in `accept`, before ownership is even asked about. A
        // `{ _, _ in false }` override here would be a second, weaker spelling
        // of the same refusal: one that a later edit could flip back on while
        // the models it would admit into no longer exist.
        // The authoritative gate for an UNSOLICITED link, on the main actor.
        // Same arbitration as the legacy one above, through the same NEARBY
        // presence, which is what makes "a link session and a legacy session
        // cannot coexist *in this module*" true rather than merely intended.
        //
        // **Asked at ACCEPT, not on arrival (A23).** The link's consent is
        // `.prompt` by default, so an unrequested link waits behind
        // `inboundAsk` — a card on LAN Transfer, an alert over any other
        // destination — and this runs only when the user accepts. Navigation
        // therefore follows the user's own answer, never a stranger's offer.
        nearbyLink.shouldAcceptLink = { peerID in
            guard nearbyModule.presence.beginSession(
                .nearby, peerLabel: nearby.label(forPeerID: peerID))
            else { return false }
            routing.select(.nearby)
            return true
        }
        // It navigates exactly once per link, and it is the ONE place that
        // decides whether a pairing link may be applied at all.
        //
        // **The DIRECT module's code and presence, and only those.**
        // `AppRouting` sends a `realtime` link to `.pairingCode`, so the field it
        // may write into is that module's — and the ownership rule it applies is
        // that module's too. Handed the Nearby module's, it would refuse to
        // apply a pairing link because a same-network transfer was running,
        // which is precisely the cross-module interference the module split
        // removed. The link-only initializer writes the code straight into this
        // module's `PairingCodeModel`: there is no legacy model anywhere in this
        // composition for a code to be parked in.
        _deepLinkRouting = StateObject(wrappedValue: AppDeepLinkCoordinator(
            navigation: routing, download: downloads,
            pairingCode: directCode, presence: directModule.presence))
        // Built from the SAME navigation model, so an opened file and a tapped
        // link cannot disagree about where the user is. It takes nothing else:
        // staging a selection touches no transfer model, which is why this one
        // needs no busy rule of its own.
        _fileOpenRouting = StateObject(wrappedValue: AppFileOpenCoordinator(navigation: routing))

        // The Device Inbox, and the ONE place it is assembled. Everything it
        // touches — the keychain key history, the folder bookmark and policy,
        // the journal directory, the transport — comes from a single factory, so
        // an acceptance launch substitutes one thing rather than four and cannot
        // half-isolate itself onto the installed product's stores.
        // The production half moved into a factory when the notifier and the
        // controller began referring to each other. It stays on the right of `??`
        // — an autoclosure — so a UI-test launch never evaluates it, never builds
        // an `InboxNotifier` and never touches `UNUserNotificationCenter`, which
        // is the outward reach `UITestMode` documents itself as skipping. Written
        // inline, the notifier would have been constructed in every launch
        // regardless of which controller won.
        let receiving = UITestMode.makeInboxController() ?? Self.makeProductionInbox()
        _inbox = StateObject(wrappedValue: receiving)
        // Subscribed HERE, in init, for the reason recorded on the property and
        // on `InboxSessionBridge`: the state change that must stop the loop can
        // land while no window exists.
        let bridge = InboxSessionBridge(controller: receiving)
        bridge.observe(account.$state, bearer: { account.bearerToken })
        inboxSession = bridge

        // The SEND half of the Device Inbox, built from the same factory iOS
        // uses and observing the same session.
        //
        // **`drafts: nil`, and that is a refusal rather than an omission.** A
        // draft store is the authority to RETIRE a draft — to delete the only
        // copy of files another process handed this app — and macOS device sends
        // are chosen with this app's own file picker, so no delivery here can
        // ever have come from one. Passing the store would hand that authority
        // to a path that has no legitimate use for it.
        //
        // The observation is installed HERE, before any view exists, for the
        // reason `InboxSessionBridge` is: a sign-out or an account switch has to
        // cancel an account-owned delivery — and stop describing it — while the
        // unique window may be closed, which on this app is an ordinary running
        // state rather than a shutdown.
        let delivering = AppEnvironment.makeInboxSendModel(
            pending: AppEnvironment.makePendingUploadSupport(
                drafts: nil, root: UITestMode.pendingUploadRoot(),
                keys: UITestMode.makePendingUploadKeyStore()),
            transport: UITestMode.makeAccountTransport())
        delivering.observe(account.$state)

        // **The send half's three seams into the local conversation, installed
        // here because this is the one place both models exist.**
        //
        // They are closures rather than a reference in either direction: the send
        // model must not learn what a conversation index is, and the controller
        // must not learn how a delivery is staged. `weak` on the controller — the
        // scene owns both for the life of the process and a cycle here would
        // never break.
        //
        // The account travels inside every call and the controller REFUSES a
        // mismatch. The two models adopt an account from the same session a turn
        // apart, so during a switch one can still be describing the previous one,
        // and the cost of trusting that would be one account's sent history
        // written into another's index.
        delivering.onSentHistory = { [weak receiving] event, body in
            receiving?.recordSentHistory(event, messageBody: body)
        }
        // Separate from the above ON PURPOSE: a state change may never create a
        // row. If it could, an update landing after the user deleted the history
        // would write the entry back, which is the resurrection the tombstones
        // exist to prevent — reintroduced one layer above them.
        delivering.onSentStateChanged = { [weak receiving] accountId, job, state, task in
            receiving?.updateSentHistory(accountID: accountId, jobID: job,
                                         state: state, taskID: task) ?? false
        }
        // A deleted send stops being DESCRIBED. Nothing about the delivery
        // changes: it keeps running, keeps reporting, keeps its staged bytes,
        // its content key and its idempotency key.
        delivering.isSentHistoryDeleted = { [weak receiving] accountId, job in
            receiving?.isSentHistoryDeleted(accountID: accountId, jobID: job) ?? false
        }
        delivering.recoverableSentHistory = { [weak receiving] accountId in
            receiving?.recoverableSentHistory(accountID: accountId) ?? []
        }
        _inboxSend = StateObject(wrappedValue: delivering)
    }

    /// The shipped Device Inbox: the real stores, the real transport, and the
    /// three platform seams the controller is deliberately unable to reach on its
    /// own.
    ///
    /// The notifier and the controller each need the other — the notifier
    /// measures notification authorization, the controller is what renders it —
    /// so the callback is attached after both exist. `weak` in both directions:
    /// the scene owns the controller for the life of the process, and a retain
    /// cycle here would be one that never breaks.
    @MainActor
    private static func makeProductionInbox() -> InboxController {
        let notifier = InboxNotifier()
        let receiving = AppEnvironment.makeInboxController(
            notifier: notifier,
            // The only path in the product that hands a received path to the
            // OS, and the controller refuses anything that is not in its own
            // completed-result list before it gets here.
            reveal: { urls in
                Task { @MainActor in
                    NSWorkspace.shared.activateFileViewerSelecting(urls)
                }
            },
            // Finder's selection service can block AppKit for over 30 seconds
            // before returning a false success. Open only validated containing
            // directories directly in Finder, without sending it a file to open.
            showFolders: { folders in
                let workspace = NSWorkspace.shared
                guard !folders.isEmpty,
                      let finder = workspace.urlForApplication(withBundleIdentifier: "com.apple.finder"),
                      folders.allSatisfy({ folder in
                          guard folder.isFileURL, folder.path != "/",
                                let values = try? folder.resourceValues(forKeys: [
                                    .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey
                                ]) else { return false }
                          return values.isDirectory == true && values.isPackage == false && values.isSymbolicLink == false
                      }) else { return false }
                do {
                    let app = try await workspace.open(folders, withApplicationAt: finder, configuration: .init())
                    return app.bundleIdentifier == "com.apple.finder"
                } catch { return false }
            },
            refreshNotificationPermission: { [weak notifier] in
                Task { @MainActor in notifier?.refreshPermission() }
            },
            // **The only site that opens System Settings, and the URL is built
            // here from nothing but this app's own identity.**
            //
            // The seam takes no parameter, so nothing from a delivery can reach
            // this call — which is what keeps the ban `InboxSurfaceGuardTests`
            // places on launching received content intact by construction rather
            // than merely unbroken by accident. The route refuses anything that
            // is not bundle-identifier shaped, so that stays true even if a later
            // call site passes something.
            //
            // The route is built in the package, from THIS bundle's own
            // identifier, because the pane identifier alone does not select an
            // app: it re-opens Notifications on whichever row it was last left
            // on, so the bare link would claim to open Relayium's settings and
            // hand the user Google Chrome's. `InboxNotificationSettingsRoute`
            // carries that reasoning and is what the execution tests drive.
            //
            // A build that cannot name itself yields no URL and the seam reports
            // false, which the pane renders as the "open it yourself" sentence —
            // truthful, and better than landing someone on a stranger's row.
            // `NSWorkspace` reporting false is passed back the same way, so the
            // pane can say so instead of leaving a button that does nothing.
            openNotificationSettings: {
                guard let url = InboxNotificationSettingsRoute
                    .url(forBundleIdentifier: Bundle.main.bundleIdentifier)
                else { return false }
                return NSWorkspace.shared.open(url)
            },
            // **The one place `inbox.text.v1` is claimed, and it is claimed by
            // the target that ships the screen backing it.**
            //
            // The token means "this receiver presents a text delivery AS text",
            // which a sender reads to decide whether offering a text send here
            // would be honest. It is therefore a statement about a surface, and
            // the surface is this app's: `DeviceInboxSurface.messagesSection`
            // renders each received message, newest first, with the text itself
            // and a Copy action that puts exactly those characters on the
            // pasteboard.
            //
            // It is passed HERE rather than kept in `InboxProtocol` because the
            // library renders nothing and every other build that links it would
            // inherit the claim: the iOS app, which has no Device Inbox message
            // UI, and `AppInboxReceiverHost`, which is headless. Neither may
            // announce it, and neither does — both take the base set. If this
            // app's messages section is ever removed, this argument goes with
            // it in the same edit.
            capabilities: InboxProtocol.announcedCapabilities(presentingText: true),
            appVersion: Self.appVersion)
        notifier.onPermission = { [weak receiving] permission in
            Task { @MainActor in receiving?.updateNotificationPermission(permission) }
        }
        return receiving
    }

    /// What this build reports when it enrols. Read from the bundle rather than
    /// hard-coded, so a version bump cannot leave the device list claiming the
    /// previous release.
    // nonlocalized: an em dash placeholder for a missing bundle value
    private static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }

    var body: some Scene {
        // A UNIQUE `Window`, never a `WindowGroup`. Identified so the menu bar
        // can reopen it: closing the last window does not quit the app (the
        // MenuBarExtra and `applicationShouldTerminateAfterLastWindowClosed`
        // keep it running), so without an id there is no way back to the UI
        // short of quitting and relaunching.
        //
        // Uniqueness is what makes "one live session, one Cancel button" true.
        // `openWindow(id:)` against a `Window` orders the existing window
        // forward; against a `WindowGroup` it creates another one, and two
        // windows render the same app-scoped models twice — two Cancel buttons
        // for one transfer, however app-scoped the state is. A `Window` scene
        // also contributes no File ▸ New Window item and no ⌘N.
        Window("Relayium", id: "main") {
            VStack(spacing: 0) {
                if AppEnvironment.isEngineeringCandidate {
                    EngineeringCandidateBanner()
                }
                AppShellView()
            }
                // A nearby device asking to connect while another destination
                // is showing (A23). LAN Transfer draws the same question in
                // place; see `InboundLinkAskPrompt`.
                .modifier(InboundLinkAskAlert(link: transferModules.nearby.link,
                                              navigation: navigation))
                .environmentObject(navigation)
                // BOTH modules, as one container. SwiftUI's environment is keyed
                // by type, so two `TransferModule`s could not both live in it —
                // and two wrapper types differing only by name would be a
                // distinction nothing enforces. The shell reads `modules.nearby`
                // and `modules.direct` by name and hands each destination
                // exactly one, which is what keeps a screen unable to reach the
                // other module's session at all.
                .environmentObject(transferModules)
                .environmentObject(session)
                .environmentObject(deepLinks)
                .environmentObject(deepLinkRouting)
                .environmentObject(fileOpens)
                .environmentObject(fileOpenRouting)
                .environmentObject(uploadModel)
                .environmentObject(downloadModel)
                .environmentObject(accountManagement)
                .environmentObject(signOut)
                .environmentObject(verification)
                .environmentObject(lanDiscovery)
                .environmentObject(nearbyReceive)
                // The receiver and the login-item preference reach the main
                // window because the Device Inbox is a destination in it now,
                // not only a settings tab. It is the SAME app-scoped controller
                // the settings scene and the menu bar render — a second one
                // would be a second scheduler claiming against one account, and
                // `InboxSurfaceGuardTests` counts these injections for exactly
                // that reason.
                .environmentObject(inbox)
                // The main window alone confirms transfers, including menu requests.
                .environmentObject(inboxActions)
                .environmentObject(inboxSend)
                .environmentObject(loginItem)
                // An environment VALUE, because the honest type is optional: the
                // direct build has no purchase model, and `@EnvironmentObject`
                // can only express that by crashing whoever asks.
                .environment(\.appleSubscription, appleSubscription)
                .task { await session.restore() }
                .task {
                    // The store's update stream, drained for as long as the
                    // process runs. Started here rather than by the account
                    // screen because a renewal, a refund or a purchase
                    // interrupted by a crash arrives whether or not anybody is
                    // looking — and this app keeps running with its window
                    // closed. Idempotent, and a no-op in a build with no model.
                    appleSubscription?.startObservingUpdates()
                }
                .task(id: subscriptionAccountID) {
                    guard subscriptionAccountID != nil else { return }
                    await appleSubscription?.reconcileUnfinishedTransactions()
                }
                // A32 M4: a different account must not inherit what the previous
                // one chose — a Share-extension draft included. Keyed on the same
                // ready identity; the coordinator ignores `nil` and the first
                // identity it sees, so a launch restoring its own session keeps a
                // draft adopted before the keychain answered. Drafts stay adopted
                // in `SharedDraftInbox` for this session, so the next account is
                // not offered them again; they retire next launch as before.
                .task(id: subscriptionAccountID) {
                    if fileOpenRouting.accountDidChange(to: subscriptionAccountID) {
                        uploadModel.forgetSelectionForAccountChange()
                    }
                }
                // Files the Share extension staged while this app was closed or
                // in the background.
                //
                // A Share extension may not open its containing app, so nothing
                // pushes them here — the user opens Relayium and they are
                // waiting. `scenePhase` rather than a one-shot `.task`, because
                // the ordinary case is sharing from Finder while Relayium is
                // already running, and that never re-runs a `.task`.
                //
                // They are handed to the SAME router an Open With uses, so a
                // shared draft and an opened file take one path into the send
                // flow instead of two that can disagree.
                .onChange(of: scenePhase) { phase in
                    guard phase == .active else { return }
                    fileOpens.open(sharedDrafts.collect())
                }
                .task {
                    // Also on first appearance: `scenePhase` does not deliver a
                    // change for the state the scene starts in, so a draft
                    // staged before a cold launch would otherwise wait for the
                    // user to switch away and back.
                    fileOpens.open(sharedDrafts.collect())
                }
                .task {
                    // A link the UI suite launched this process with, handed to
                    // the SAME router `onOpenURL` feeds. It is the only way that
                    // suite can reach Open a link, which has no sidebar row —
                    // and routing it through the real entry point is the point:
                    // the parser, the coordinator and the shell arm are all
                    // production. `launchDeepLink` is nil in Release.
                    guard let link = UITestMode.launchDeepLink else { return }
                    _ = deepLinks.open(link)
                }
                .task {
                    // Both idempotent, and both app-scoped rather than
                    // window-scoped: residency is what makes this Mac reachable,
                    // and it outlives every window (MenuBarExtra keeps the
                    // process up). A second window must not reopen the room
                    // socket, and must never override an explicit pause.
                    // Notification registration reaches Apple's servers and
                    // nothing about a local acceptance run needs it, so it stays
                    // on the shipped-launch side of the gate unconditionally.
                    if !UITestMode.isActive { notifications.start() }
                    // Residency joins a room on the origin THIS launch resolved,
                    // and that is what decides whether skipping it is a privacy
                    // requirement or merely a habit. Against production the hub
                    // groups the room by the public address it observes, so a
                    // resident acceptance run puts a shared CI runner into
                    // strangers' device lists — which is why this has always
                    // been skipped. Against a loopback origin the room is a
                    // server on this machine, its roster can only hold this
                    // machine's own processes, and residency is the exact thing
                    // a peer-to-peer acceptance run needs to have running.
                    //
                    // `allowsResidency` is a stored `false` in Release, where
                    // `isActive` is a stored `false` too — so a shipped launch
                    // takes the unconditional path either way.
                    guard !UITestMode.isActive || UITestMode.allowsResidency else { return }
                    lanDiscovery.startResident()
                }
                .task {
                    // Wired here rather than at init: the delegate is created by
                    // the adaptor before the StateObjects exist.
                    // BOTH modules, on all three. Quit is the one action in the
                    // app that genuinely means every module: a guard that asked
                    // only one of them would let ⌘Q kill a live transfer on the
                    // other without ever mentioning it, and that is the exact
                    // silent loss this guard exists to prevent. It is also the
                    // ONLY path allowed to reach `TransferModules.cancelEverything`
                    // — a per-module Cancel must never come through here.
                    quitGuard.isTransferRunning = {
                        uploadModel.isBusy || downloadModel.isBusy
                            || transferModules.isBusy
                    }
                    quitGuard.hasLocalText = { transferModules.hasLocalText }
                    quitGuard.cancelTransfers = {
                        uploadModel.cancel()
                        downloadModel.cancel()
                        transferModules.cancelEverything()
                    }
                    // The fallback path, for the day AppKit stops emptying
                    // `application(_:open:)`. Wired here for the same reason as
                    // the two above: the adaptor builds the delegate before the
                    // StateObjects exist.
                    quitGuard.didOpenFiles = { fileOpens.open($0) }
                }
                // BOTH kinds of hand-off arrive here — a Universal Link and, as
                // this tree measured, every file the OS opens with this app.
                // SwiftUI republishes an AppKit open through this modifier and
                // then calls the delegate with an emptied array, so this is the
                // only place a `file://` URL actually exists.
                //
                // The two are disjoint by construction: `parseAppDeepLink`
                // requires `https` and `relayium.com`, and `droppedFileURL`
                // requires `isFileURL`. Trying the link first is therefore not a
                // precedence rule to reason about — it is two total predicates
                // over one value, and a URL that satisfies neither (a `mailto:`,
                // an https link to somewhere else) is refused by both and does
                // nothing, which is the intended answer.
                //
                // Before this split, an opened file reached `deepLinks.open`,
                // failed to parse, and was discarded in silence.
                .onOpenURL { url in
                    guard !deepLinks.open(url) else { return }
                    fileOpens.open([url])
                }
                // **Outside everything above, and that is the point.** Below the
                // minimum supported version the shell is not in the tree at all,
                // so none of the tasks attached to it run: no residency, no
                // notification registration, no shared-draft collection. A build
                // the product refuses to answer for does not quietly go on being
                // reachable behind an update button.
                //
                // Neither action is decided here. `startUpdate` is the seam's —
                // Sparkle in this build, the App Store in the other — so no
                // policy document can name where an update comes from.
                .appVersionGate(versionSupport,
                                update: updates.startUpdate,
                                quit: { NSApplication.shared.terminate(nil) })
                // This scene root's ONE derived direction, and it moved out here
                // rather than being duplicated: the gate draws the blocking
                // screen INSTEAD of the shell, so a direction applied inside
                // would leave that screen — the only thing on the window — laid
                // out left to right in Arabic. Applied outermost, it reaches
                // both arms, and the count `MacSurfaceGuardTests` holds every
                // scene root to is unchanged.
                .environment(\.layoutDirection, appLayoutDirection)
                .task {
                    // Once per presentation of this window — a cold launch, and
                    // again when the window is reopened from the menu bar, which
                    // on this app is an ordinary thing to do after days of
                    // running. Re-reading then is the point rather than a cost:
                    // it is the only moment a long-lived process notices a
                    // requirement that moved.
                    //
                    // Skipped for acceptance for the same reason residency is:
                    // it reaches production, and nothing about a UI-test run
                    // needs it. A skipped refresh leaves the embedded floor in
                    // force, which cannot block this build.
                    guard !UITestMode.isActive,
                          !AppEnvironment.isEngineeringCandidate else { return }
                    await versionSupport.refresh()
                }
        }
        // The scene's OWN style is a transparent title bar with no drawn title,
        // the chrome `WindowChrome` draws against, so SwiftUI's window styling
        // agrees with it instead of being left at the default. On macOS 15 an
        // opaque title bar covered the detail toolbar's title, status and
        // sidebar toggle although `WindowChrome` had made it transparent.
        // The traffic lights stay; `navigationTitle` still names the window.
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1040, height: 700)
        .commands {
            CommandGroup(after: .appInfo) {
                // Sparkle's "Check for Updates…" in the direct build; nothing at
                // all in the App Store build, where an `EmptyView` contributes
                // no menu item.
                AppUpdatesMenuItem(updates: updates)
            }
        }

        // ⌘, — and the reason the app menu gains a Settings item at all. A
        // `Settings` scene is the only way to get the standard placement and
        // shortcut; a window opened from a custom menu item would be neither.
        //
        // It carries the resolved layout direction like the other two scene
        // roots, for the reason recorded on `appLayoutDirection`: the catalogs
        // live in a package bundle, so SwiftUI does not mirror an Arabic UI on
        // its own.
        // Two panes now: the login item and the verification default, and
        // updates. The Device Inbox tab left with this batch — it is a
        // destination in the main window and a menu-bar route, and a settings
        // copy of it was a second complete screen for one capability. So this
        // scene injects exactly what its two panes read: nothing about the
        // account, the navigation model or the receiver.
        Settings {
            SettingsView(updates: updates)
                .environment(\.layoutDirection, appLayoutDirection)
                .environmentObject(loginItem)
                .environmentObject(verification)
        }

        // Residency. This is the surface the persistent room socket reports
        // through: with the window closed it is the only place the user can see
        // whether this Mac is actually able to receive, and the only way back to
        // the app.
        MenuBarExtra("Relayium", systemImage: "paperplane") {
            // The menu bar is a live control surface, not a status readout: it
            // can resume nearby receiving and the Device Inbox, both of which
            // make this Mac reachable. A blocked build that kept it would be one
            // the product refuses to run and a user could put back into service
            // from a menu — so it offers the same two actions the window does.
            // Grouped so this scene root keeps ONE derived direction across both
            // arms, for the reason on the window above.
            Group {
                if versionSupport.isBlocked {
                    MenuBarVersionBlock(update: updates.startUpdate)
                } else {
                    MenuBarView()
                        .environmentObject(inboxActions)
                        .environmentObject(inboxSend)
                        .environmentObject(session)
                        .environmentObject(nearbyReceive)
                        .environmentObject(lanDiscovery)
                        .environmentObject(inbox)
                        // The Device Inbox item opens the main window on its
                        // destination, so the menu bar has to be able to select
                        // one. It renders none of them.
                        .environmentObject(navigation)
                }
            }
            .environment(\.layoutDirection, appLayoutDirection)
        }
    }
}
