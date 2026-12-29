import Foundation
import CryptoKit
@preconcurrency import RelayiumKit

/// The account this Mac is receiving for, and the credential it is doing it with.
///
/// Both together, because either one changing is a different device as far as the
/// inbox is concerned: the keys, the folder grant and the policy are account-
/// scoped, and the claim/lease/report calls are bearer-scoped. A generation keyed
/// on only one of them would let a re-issued credential go on working under a
/// claim the old one took, or let a second account inherit the first's pass.
public struct InboxAccountIdentity: Equatable, Sendable {
    public let accountID: String
    /// Held privately for as long as one generation lives and dropped with it.
    /// It is never published, never logged, never part of a rendered value, and
    /// never written anywhere that outlives the process.
    public let bearer: String

    public init(accountID: String, bearer: String) {
        self.accountID = accountID
        self.bearer = bearer
    }
}

/// The user's own "check now", and what came of it.
///
/// Separate from `InboxRuntimeState` for the reason `InboxSettingsError` is: it
/// is feedback on one button press, not a description of what the inbox IS. The
/// status line still says saved, waiting, offline or ready; this only says
/// whether the check the user asked for has run.
///
/// **No case means "received".** A check that found nothing and a check that
/// found something are told apart only so the empty one can say so; what
/// actually landed is still reported by the status line, from a durable
/// receipt, and nowhere else.
public enum InboxManualCheck: Equatable, Sendable {
    /// Nothing asked, or the last answer no longer describes the current state.
    case none
    /// Requested, and not yet answered by a pass that started after the request.
    case checking
    /// A pass that started after the request completed and central held
    /// nothing for this device: no delivery, no question, no blocker.
    case nothingNew
    /// A pass that started after the request completed and found something to
    /// report. What it found is the status line's to say.
    case checked
    /// The check did not complete. The status line names why.
    case failed
}

/// A held delivery rendered without decrypting or exposing its manifest.
///
/// The task id remains the response handle, while size and expiry give multiple
/// rows stable, non-content-bearing differences a person can use when deciding.
public struct InboxAskItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let ciphertextBytes: Int64
    public let expiresAt: Int64

    public init(id: String, ciphertextBytes: Int64, expiresAt: Int64) {
        self.id = id
        self.ciphertextBytes = ciphertextBytes
        self.expiresAt = expiresAt
    }
}

/// One run of the receive loop, and the thing every asynchronous result is
/// checked against before it may touch published state.
///
/// `credential` is a one-way DIGEST, not the bearer. The controller has to be able
/// to notice that the credential changed; it does not have to be able to
/// reproduce it, and this value ends up inside an `Equatable` struct that a test
/// or a debugger will print. SHA-256, truncated: an identity comparison, not
/// authentication.
public struct InboxGeneration: Equatable, Sendable {
    public let account: InboxAccountID
    public let credential: String
    public let sequence: Int

    public static func digest(of bearer: String) -> String {
        SHA256.hash(data: Data(bearer.utf8)).prefix(8)
            .map { String(format: "%02x", $0) }.joined()  // nonlocalized: a hex digest
    }
}

/// Something the user's own action could not do. Closed, and separate from
/// `InboxRuntimeState`: a refused folder choice does not change what the inbox IS,
/// it is feedback on one button press.
public enum InboxSettingsError: String, Equatable, Sendable, CaseIterable {
    /// The chosen directory failed its create-and-remove probe, so it was not
    /// stored as a grant.
    case folderNotWritable
    /// macOS would not produce security-scoped bookmark data for it.
    case folderBookmarkFailed
    /// Receiving was switched on with no folder chosen.
    case noFolderChosen
    /// The accept/decline could not be delivered to central.
    case askResponseFailed
    /// macOS would not open its own notification settings for this app.
    ///
    /// Here for the reason the whole batch exists: the alternative is a button
    /// that does nothing when pressed, which is indistinguishable from a broken
    /// product and leaves the user with no idea where to go instead.
    case notificationSettingsUnavailable
}

/// What a folder chooser and a status line need to say about the grant.
public struct InboxFolderSummary: Equatable, Sendable {
    /// The chosen directory, when one resolved. `nil` both when none was ever
    /// chosen and when the stored grant will not resolve — the two are told apart
    /// by `isChosen`, never by this being empty.
    public let url: URL?
    /// Whether a grant is stored at all.
    public let isChosen: Bool
    /// Why it is not usable right now, when it is not.
    public let problem: InboxFolderProblem?

    public static let none = InboxFolderSummary(url: nil, isChosen: false, problem: nil)

    public init(url: URL?, isChosen: Bool, problem: InboxFolderProblem?) {
        self.url = url
        self.isChosen = isChosen
        self.problem = problem
    }

    init(state: InboxFolderState, isChosen: Bool) {
        switch state {
        case .absent:
            self.init(url: nil, isChosen: isChosen, problem: nil)
        case .usable(let url):
            self.init(url: url, isChosen: true, problem: nil)
        case .unavailable(let problem):
            self.init(url: nil, isChosen: isChosen, problem: problem)
        }
    }
}

/// Everything the controller reaches outside itself.
///
/// A struct of seams rather than concrete types, and every one of them is here
/// because the behaviour behind it decides whether a user's file is lost, written
/// twice, or reported as saved when it is not. The rule the Phase 2A review
/// recorded applies to the scheduler too: a branch with no seam is a branch whose
/// first execution is in production.
public struct InboxRuntime: Sendable {
    /// The grant and the policy. Read live rather than cached: Settings writes
    /// through the same object, so a change is visible to the next pass without
    /// a notification mechanism that could be missed.
    public var folder: InboxReceiveFolder
    /// Builds the engine for one identity. `async` and `throws` because the real
    /// one asks central which device row this credential authenticates as, and
    /// there is no honest local answer to that.
    public var makeEngine: @Sendable (InboxAccountID, String) async throws -> InboxReceiveEngine
    public var notifier: InboxNotifying?
    /// This account's message store, for READING what has been received.
    ///
    /// The controller never writes through it — committing is the receiver's job
    /// and happens under a lease — but a message that no surface can read is not
    /// a message this build may claim to present, and `inbox.text.v1` is exactly
    /// that claim. Defaulted to nothing so a harness that does not exercise
    /// messages is unchanged, and so a build that forgets to wire it shows an
    /// empty list rather than inventing one.
    public var messageStore: @Sendable (InboxAccountID) -> InboxMessageStore?
    /// This account's SENT message store, for reading and deleting what this Mac
    /// has sent as text.
    ///
    /// **A separate directory from `messageStore`, and that separation is a
    /// correctness requirement rather than tidiness.** The received store's
    /// idempotency contract is "a record is named by task id, so a replayed
    /// commit rewrites the same bytes". Outgoing bodies are named by JOB id, and
    /// central mints task ids while this Mac mints job ids — nothing makes the
    /// two disjoint. One directory would mean a replayed receive could overwrite
    /// a message the user sent, or the reverse. Two directories cost nothing:
    /// `InboxMessageStore` takes a directory and holds no other state.
    ///
    /// Defaulted to nothing so a harness that does not exercise sent history is
    /// unchanged, and so a build that forgets to wire it renders no body rather
    /// than inventing one.
    public var sentMessageStore: @Sendable (InboxAccountID) -> InboxMessageStore?
    public var conversationStore: @Sendable (InboxAccountID) -> InboxConversationStore?
    public var legacyReceipts: @Sendable (InboxAccountID) throws -> [InboxReceipt]
    public var deviceDirectory: @Sendable (String) async throws -> [InboxDeviceRow]
    public var sleeper: InboxSleeping
    /// Show these paths in Finder. A seam so a test can prove that ONLY paths
    /// from a completed receipt ever reach it.
    public var reveal: @Sendable ([URL]) -> Void
    /// Only parent directories of live received files, never a payload.
    public var showFolders: @MainActor @Sendable ([URL]) async -> Bool
    /// Ask the platform what its notification authorization currently is. The
    /// answer comes back asynchronously through
    /// `InboxController.updateNotificationPermission`, because
    /// `UNUserNotificationCenter` answers on its own queue.
    public var refreshNotificationPermission: @Sendable () -> Void
    /// Open this app's own row in the system's notification settings, returning
    /// whether the platform accepted it.
    ///
    /// **It takes nothing.** That is the security property, not an accident of
    /// convenience: a seam with no parameter is a seam no received file name,
    /// destination path or task id can be passed into, so the ban
    /// `InboxSurfaceGuardTests` places on launching received content cannot be
    /// evaded through this door. The URL it opens is a compile-time constant at
    /// the one call site that implements it.
    public var openNotificationSettings: @Sendable () -> Bool
    public var platform: String
    /// What this BUILD announces to central at enrolment.
    ///
    /// Beside `platform` because it is the same kind of fact — what this
    /// executable is — and it is a runtime value rather than a library constant
    /// for the reason `InboxProtocol.announcedCapabilities(presentingText:)`
    /// records: some tokens are claims about screens, and the only place that
    /// knows which screens ship is the app that composed this runtime. The
    /// default is the base set, so a host that says nothing claims nothing
    /// extra.
    public var capabilities: [String]
    public var appVersion: String
    public var backoff: InboxBackoff
    /// Monotonic time for presence maintenance; unaffected by wall-clock changes.
    public var uptime: @Sendable () -> TimeInterval
    /// How many completed receipts are kept for the Settings result list.
    public var resultLimit: Int

    public init(folder: InboxReceiveFolder,
                makeEngine: @escaping @Sendable (InboxAccountID, String) async throws
                    -> InboxReceiveEngine,
                notifier: InboxNotifying? = nil,
                messageStore: @escaping @Sendable (InboxAccountID) -> InboxMessageStore?
                    = { _ in nil },
                sentMessageStore: @escaping @Sendable (InboxAccountID) -> InboxMessageStore?
                    = { _ in nil },
                conversationStore: @escaping @Sendable (InboxAccountID) -> InboxConversationStore?
                    = { _ in nil },
                legacyReceipts: @escaping @Sendable (InboxAccountID) throws -> [InboxReceipt]
                    = { _ in [] },
                deviceDirectory: @escaping @Sendable (String) async throws -> [InboxDeviceRow]
                    = { _ in [] },
                sleeper: InboxSleeping = InboxTaskSleeper(),
                reveal: @escaping @Sendable ([URL]) -> Void = { _ in },
                showFolders: @escaping @MainActor @Sendable ([URL]) async -> Bool = { _ in false },
                refreshNotificationPermission: @escaping @Sendable () -> Void = {},
                openNotificationSettings: @escaping @Sendable () -> Bool = { false },
                platform: String,
                capabilities: [String] = InboxProtocol.capabilities,
                appVersion: String,
                backoff: InboxBackoff = InboxBackoff(),
                resultLimit: Int = 10,
                uptime: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.uptime = uptime
        self.folder = folder
        self.makeEngine = makeEngine
        self.notifier = notifier
        self.messageStore = messageStore
        self.sentMessageStore = sentMessageStore
        self.conversationStore = conversationStore
        self.legacyReceipts = legacyReceipts
        self.deviceDirectory = deviceDirectory
        self.sleeper = sleeper
        self.reveal = reveal
        self.showFolders = showFolders
        self.refreshNotificationPermission = refreshNotificationPermission
        self.openNotificationSettings = openNotificationSettings
        self.platform = platform
        self.capabilities = capabilities
        self.appVersion = appVersion
        self.backoff = backoff
        self.resultLimit = resultLimit
    }
}

/// What one pass produced, collected where the pass itself runs.
///
/// A lock-guarded box rather than main-actor hops from inside the engine's
/// callbacks. The difference is not style: a hop is a separate scheduling event,
/// so a receipt published that way can land AFTER the controller has already
/// decided what the pass meant — and the state the user sees would then be the
/// one from before their file arrived. Read synchronously once the pass returns,
/// there is exactly one ordering.
final class InboxPassRecord: @unchecked Sendable {
    private let lock = NSLock()
    private var _receipts: [InboxReceipt] = []
    private var _pending: [InboxTask] = []
    private var _sawPending = false
    private var _blocker: InboxDeviceErrorCode?
    private var _progress: InboxReceiveProgress?
    private var interruptedID: String?
    func interrupted(_ id: String) { sync { interruptedID = id } }
    var interruptedProgress: InboxReceiveProgress? {
        sync { _progress?.taskID == interruptedID ? _progress : nil }
    }

    var receipts: [InboxReceipt] { sync { _receipts } }
    var pending: [InboxTask] { sync { _pending } }
    var sawPending: Bool { sync { _sawPending } }
    var blocker: InboxDeviceErrorCode? { sync { _blocker } }
    var progress: InboxReceiveProgress? { sync { _progress } }

    func add(_ receipt: InboxReceipt) { sync { _receipts.append(receipt) } }
    func observe(pending: [InboxTask]) { sync { _pending = pending; _sawPending = true } }
    func block(_ code: InboxDeviceErrorCode) { sync { _blocker = code } }
    func observe(progress: InboxReceiveProgress) { sync { _progress = progress } }

    /// Non-`async` on purpose: taking an `NSLock` directly inside an `async`
    /// function is an error under the Swift 6 language mode.
    @discardableResult
    private func sync<T>(_ body: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body()
    }
}

/// The resident Device Inbox: one scheduler, one pass at a time, one truthful
/// state.
///
/// ## Why this is an app-scoped object and not a view's `.task`
///
/// The whole product claim is that a Mac with its window closed still receives.
/// `applicationShouldTerminateAfterLastWindowClosed` is false here and the
/// `MenuBarExtra` keeps the process up, so "no window" is an ordinary running
/// state — and a loop owned by a view is a loop that stops the moment the user
/// closes the window they started it from. It must not be owned by the Settings
/// scene either, which is opened and closed independently of everything else.
///
/// ## The generation, and why it is the security boundary
///
/// Every asynchronous result — a completed pass, a receipt, a log event — is
/// checked against the generation that started it before it may touch published
/// state. A pass held open across a sign-out and a sign-in for another account
/// WILL eventually return, and without this check it would append account A's
/// receipt to account B's result list, raise a notification under B's session and
/// set B's status from A's work. The check is the only thing standing between
/// those two accounts; removing it is what `InboxControllerTests` mutation-checks.
///
/// ## What it deliberately does not own
///
/// The crypto, the lease, the journal, the collision rules and the filesystem.
/// All of that is `InboxReceiveEngine` and the types beneath it, which were
/// accepted separately. Nothing here re-derives "saved": the only source of a
/// saved claim is `InboxReceipt`, and the only source of a receipt is a journal
/// the commit itself wrote.
@MainActor
public final class InboxController: ObservableObject {

    // MARK: - published surface

    /// The single closed state every surface renders. Never `ready` by default
    /// and never `ready` by fall-through.
    @Published public private(set) var state: InboxRuntimeState = .signedOut {
        didSet {
            // A settled answer describes the state the check left. Once the
            // loop has moved on — a delivery arrived, the network dropped, the
            // user paused — the answer is about a moment that has passed, and
            // "nothing new" beside "1 file saved" would contradict itself.
            if manualCheck != .none, manualCheck != .checking, state != manualCheckState {
                manualCheck = .none
            }
        }
    }
    /// The user's last "check now", published for the status card.
    @Published public private(set) var manualCheck: InboxManualCheck = .none
    @Published public private(set) var receiveProgress: InboxReceiveProgress?
    @Published public private(set) var interruptedDownloads: [InboxReceiveProgress] = []
    /// The user's own answer, mirrored for the settings control.
    @Published public private(set) var policy: InboxAutoAccept = .off
    @Published public private(set) var folder: InboxFolderSummary = .none
    /// Completed deliveries, newest first, bounded.
    @Published public private(set) var results: [InboxReceipt] = []
    /// Messages this account has received, newest first, read from the protected
    /// store. This is the MODEL half of what `inbox.text.v1` promises — a message
    /// is stored as a message and can be read back as one — and it is only half:
    /// the token is a claim about a surface, so a build announces it only once
    /// its own screens render this list. On macOS that is
    /// `DeviceInboxSurface.messagesSection`.
    ///
    /// It is refreshed on a generation change and when a message lands, never on
    /// a redraw, and it is cleared on sign-out — the files stay on disk for the
    /// account that received them, and nothing about another account's session
    /// may show them.
    @Published public private(set) var messages: [InboxMessage] = []
    @Published public private(set) var conversations: [InboxConversation] = []
    @Published public private(set) var conversationStoreIssue = false
    /// Every local timeline id this account has deleted, cached from the store's
    /// tombstones.
    ///
    /// Published because `InboxSendModel`'s card list is filtered through it and
    /// has to redraw when a deletion lands. It is a set of local ids and nothing
    /// else — no name, no path, no body — and it is cleared with the account.
    @Published public private(set) var deletedTimelineIDs: Set<String> = []
    @Published public private(set) var activeAccountID: String?
    /// Tasks central is holding for an answer under `ask`. No names: the manifest
    /// is not decrypted until a task is claimed. Bounded ciphertext size and
    /// expiry remain available so two questions do not render as identical rows.
    @Published public private(set) var asking: [InboxAskItem] = []
    /// The last refusal of a user action, cleared by the next one.
    @Published public private(set) var settingsError: InboxSettingsError?
    /// Whether the user paused. Sticky across passes and across the window being
    /// closed; cleared only by an explicit resume.
    @Published public private(set) var isPaused = false
    /// Whether the app is in the foreground, and therefore whether this device
    /// may claim at all.
    ///
    /// **True unless something calls `foreground(false)`, which on macOS nothing
    /// does.** A Mac keeps a `MenuBarExtra` and receives with its window closed;
    /// its resident receiver is exactly the product, and gating it on an app
    /// being frontmost would break the one thing the Device Inbox promises there.
    ///
    /// On iOS the scene may keep this gate open during a short system grant.
    /// Expiration closes it without changing the account's receive policy.
    ///
    /// Deliberately **not** `@Published` and deliberately not an
    /// `InboxRuntimeState` case. It is not rendered: a foreground-only receiver
    /// is, by definition, in the foreground whenever its own UI is on screen, so
    /// a published "we are in the background" could only ever be drawn as false.
    /// A state case would have been the visible alternative and is worse — every
    /// surface switching over `InboxRuntimeState` does so with no `default`, so a
    /// seventh case is a compile error in three macOS screens that can never
    /// reach it.
    public private(set) var isForeground = true
    private var inboxVisible = false

    /// Presentation changes only the discovery cadence, never receiving consent.
    public func setInboxVisible(_ visible: Bool) {
        guard inboxVisible != visible else { return }
        inboxVisible = visible
        runtime.sleeper.wake()
    }

    /// Whether macOS will show a banner when a delivery lands.
    ///
    /// Deliberately NOT part of `state`: a denied Mac receives, decrypts and
    /// commits exactly as before, so folding this into the runtime state would
    /// make the status line report a broken inbox that is in fact working. It is
    /// also not account-scoped — see `reset()`, which leaves it alone on purpose.
    @Published public private(set) var notificationPermission: InboxNotificationPermission
        = .unmeasured

    // MARK: - private state

    private let runtime: InboxRuntime
    private let ledger = InboxNotificationLedger()
    /// The live credential. Private, and dropped by `signedOut`.
    private var identity: InboxAccountIdentity?
    private var generation: InboxGeneration?
    private var sequence = 0
    private var loop: Task<Void, Never>?
    /// Identity of the cached engine, so a policy change does not pay for another
    /// `currentDevice()` round trip while a sign-out does.
    private var engineIdentity: String?
    private var engine: InboxReceiveEngine?
    /// Invalidated the instant a pass returns, so a callback that hops in late
    /// cannot overwrite the state the completed pass just established.
    private var passToken = 0
    private var deviceNames: [String: String] = [:]
    private var currentDeviceIDs: Set<String> = []
    private var deviceDirectoryLoaded = false
    /// Whether a "check now" is waiting for a pass that started after it.
    ///
    /// While this is set the loop does not sleep: it goes straight to the next
    /// pass. Every loop iteration either answers it, drops it at a gate, or
    /// fails it, so it can never keep the loop spinning.
    private var manualCheckPending = false
    /// Distinguishes one request from a later one, so a pass that started before
    /// a drop-and-re-request cannot answer the newer request.
    private var manualCheckSerial = 0
    /// The state the last answered check left, for `state`'s observer.
    private var manualCheckState: InboxRuntimeState?
    /// A generation whose loop has returned for good — a terminal failure — so
    /// a check requested under it would wait for a pass that is never coming.
    private var endedGeneration: InboxGeneration?
    private let backgroundHistory: Bool
    private var historyRevision = 0
    public init(runtime: InboxRuntime, backgroundHistory: Bool = false) {
        self.backgroundHistory = backgroundHistory
        self.runtime = runtime
    }

    // MARK: - session

    /// The one entry point for who is signed in.
    ///
    /// Idempotent for an unchanged identity, which matters because the app calls
    /// it from a session publisher that republishes for unrelated reasons — a
    /// usage refresh, a plan change — and restarting the loop on each of those
    /// would cancel a delivery in progress every time the account screen
    /// refreshed.
    public func session(_ identity: InboxAccountIdentity?) {
        guard let identity else { return signedOut() }
        guard let account = try? InboxAccountID(identity.accountID) else {
            // An account id this build will not use as a keychain item name or a
            // defaults key. Fails closed rather than proceeding under a sanitized
            // guess at who the user is.
            stopLoop()
            self.identity = nil
            generation = nil
            reset()
            state = .failed(.identity)
            return
        }
        let credential = InboxGeneration.digest(of: identity.bearer)
        if let current = generation, current.account == account,
           current.credential == credential {
            return
        }
        self.identity = identity
        start(account: account, credential: credential, bearer: identity.bearer, reset: true)
    }

    /// No account. Everything account-scoped is dropped from view state; nothing
    /// PERSISTED is touched, because the folder grant, the policy and the key
    /// history belong to the account that made them and a returning user expects
    /// them back.
    public func signedOut() {
        stopLoop()
        identity = nil
        generation = nil
        engine = nil
        engineIdentity = nil
        reset()
        state = .signedOut
    }

    /// Start a generation.
    ///
    /// `reset` separates the two callers. A different account or credential
    /// arrives with `true` and inherits nothing — not a result list, not a pause,
    /// not a notification memory. A restart under the SAME identity arrives with
    /// `false`: the user changing their policy has not undone the deliveries they
    /// already received, and has not resumed a pause they took deliberately.
    private func start(account: InboxAccountID, credential: String, bearer: String,
                       reset shouldReset: Bool) {
        // The loop being replaced, awaited by the new one before it runs.
        //
        // Cancelling is not enough on its own. A cancelled pass is still IN
        // FLIGHT: it may be mid-download, or between the `linkat` and the journal
        // write, and `InboxReceiver` is explicitly documented as the only thing
        // touching the receive directory at a time. Starting the next loop
        // immediately would put two passes into that directory at once and could
        // claim two tasks against one lease budget. So the new generation waits
        // for the old one to drain — its own generation guard makes it return
        // promptly — and until then the published state is already the new one,
        // so nothing about this is visible as a delay in the UI.
        let draining = loop
        stopLoop()
        if shouldReset { reset() }
        sequence += 1
        let generation = InboxGeneration(account: account, credential: credential,
                                         sequence: sequence)
        self.generation = generation
        activeAccountID = account.value
        // A new identity gets a new engine; a restart under the same identity
        // reuses the one already built.
        let engineKey = account.value + ":" + credential
        if engineIdentity != engineKey {
            engine = nil
            engineIdentity = engineKey
        }
        policy = runtime.folder.receivePolicy(account: account)
        refreshFolder()
        if !backgroundHistory {
            refreshConversations(importLegacy: true)
        }
        state = isPaused ? .paused : .loading
        loop = Task { [weak self] in
            await draining?.value
            if self?.backgroundHistory == true {
                await self?.loadHistory(generation)
            }
            guard !Task.isCancelled else { return }
            await self?.run(generation, bearer: bearer)
        }
    }

    /// Restart under the same identity, invalidating any pass in flight.
    ///
    /// Used by every explicit change that makes a running pass obsolete: the
    /// policy, the folder, and the user's own Try again. It bumps the generation
    /// rather than merely waking the sleeper, because the pass that is running was
    /// started under the OLD answer — a delivery claimed while the policy said
    /// `auto` must not be allowed to finish writing after the user has said Off.
    private func restart() {
        guard let generation, let identity else { return }
        start(account: generation.account, credential: generation.credential,
              bearer: identity.bearer, reset: false)
    }

    private func reset() {
        interruptedDownloads = []
        results = []
        messages = []
        conversations = []
        conversationStoreIssue = false
        deletedTimelineIDs = []
        activeAccountID = nil
        deviceNames = [:]
        currentDeviceIDs = []
        deviceDirectoryLoaded = false
        asking = []
        settingsError = nil
        dropManualCheck()
        isPaused = false
        folder = .none
        policy = .off
        ledger.reset()
        passToken += 1
        // `notificationPermission` is deliberately absent. Everything cleared
        // above belongs to ONE account — its receipts, its questions, its grant,
        // its answer. Notification authorization belongs to the app and to this
        // Mac: signing out, switching account or restarting the loop does not
        // change what macOS will do with a banner, and clearing it here would
        // blank a true warning at the exact moment a new generation starts.
    }

    private func stopLoop() {
        receiveProgress = nil
        loop?.cancel()
        loop = nil
        // A check asked of the loop being stopped is not carried into the next
        // one: whatever stopped it — a policy change, a folder change, a sign-out,
        // leaving the foreground — may also be why the check must not run.
        dropManualCheck()
        runtime.sleeper.wake()
        passToken += 1
    }

    private func isCurrent(_ generation: InboxGeneration) -> Bool {
        self.generation == generation
    }

    // MARK: - the loop

    private func run(_ generation: InboxGeneration, bearer: String) async {
        var failures = 0
        var prepared = false
        var maintainedAt: TimeInterval?
        defer {
            // Returned while still current: a terminal failure. Nothing will run
            // under this generation until the user acts or the account changes.
            if isCurrent(generation) {
                endedGeneration = generation
                dropManualCheck()
            }
        }

        while isCurrent(generation), !Task.isCancelled {
            if isPaused {
                dropManualCheck()
                publish(.paused, for: generation)
                await nap(runtime.backoff.idle, generation)
                continue
            }
            // The foreground gate, checked INSIDE the loop and not only at the
            // seam that sets it.
            //
            // `foreground(false)` stops the loop that is running, which covers
            // the ordinary case. It cannot cover the other one: an account
            // switch landing while the app is in the background calls `start`,
            // and `start` builds a new loop unconditionally — so without this the
            // new generation would begin claiming for the new account under a
            // lifecycle the old one had already been stopped for.
            //
            // No `publish` here, deliberately. There is no surface to be honest
            // to while the app is in the background, and the state `start` left
            // — `loading`, or the user's own `paused` — is already true: nothing
            // has been set up, and nothing will be until the app comes back.
            // `foreground(true)` restarts and re-publishes at that point.
            if !isForeground {
                dropManualCheck()
                await nap(runtime.backoff.idle, generation)
                continue
            }
            let policy = runtime.folder.receivePolicy(account: generation.account)
            self.policy = policy
            guard policy != .off else {
                dropManualCheck()
                // Off is announced, once, rather than simply going quiet. Central
                // keeps the last policy it was told, so a Mac that stopped
                // polling without saying so would still be offered to senders as
                // a target and would collect tasks nobody was ever going to work.
                // Best-effort and retried on the next tick: failing to reach
                // central is not a reason to spin, and the local answer is
                // already Off either way.
                if runtime.folder.stopAnnouncementPending(account: generation.account) {
                    do {
                        let engine = try await resolveEngine(generation, bearer: bearer)
                        guard isCurrent(generation) else { return }
                        try await engine.announceStopped(platform: runtime.platform,
                                                         appVersion: runtime.appVersion,
                                                         capabilities: runtime.capabilities)
                        guard isCurrent(generation) else { return }
                        runtime.folder.setStopAnnouncementPending(false,
                                                                  account: generation.account)
                    } catch {
                        // Kept pending and retried on the next tick. The local
                        // answer is already Off either way, so an unreachable
                        // central is not a reason to spin or to fail loudly.
                        guard isCurrent(generation) else { return }
                    }
                }
                publish(.disabled, for: generation)
                await nap(runtime.backoff.idle, generation)
                continue
            }
            guard runtime.folder.hasFolder(account: generation.account) else {
                // Receiving is on with no grant to receive INTO. Never `ready`,
                // and never silently `off` either: the policy the user set is
                // still their answer, and this names what is missing.
                dropManualCheck()
                refreshFolder()
                publish(.folderMissing, for: generation)
                await nap(runtime.backoff.blocked, generation)
                continue
            }

            do {
                let engine = try await resolveEngine(generation, bearer: bearer)
                guard isCurrent(generation) else { return }
                // Idle foreground ticks ask only for pending work. Heartbeat,
                // directory and disk probing keep their original cadence.
                if prepared, inboxVisible, !manualCheckPending,
                   let maintainedAt, runtime.uptime() - maintainedAt < runtime.backoff.idle {
                    let pending = try await engine.transport.pending(limit: InboxProtocol.pendingLimit)
                    guard isCurrent(generation), !Task.isCancelled else { return }
                    if isPaused || !isForeground || runtime.folder.receivePolicy(account: generation.account) == .off {
                        continue
                    }
                    if pending.isEmpty {
                        adoptPending(pending)
                        if case .asking = state { state = .ready(policy) }
                        failures = 0
                        await nap(2, generation, watch: true)
                        continue
                    }
                }
                let maintenanceStarted = runtime.uptime()
                let presenceDue = maintainedAt.map { maintenanceStarted - $0 >= runtime.backoff.idle } ?? true
                let maintainPresence = !inboxVisible || manualCheckPending || presenceDue
                if maintainPresence {
                    await refreshDeviceDirectory(bearer: bearer, generation: generation)
                }
                if !prepared {
                    _ = try await engine.prepare(platform: runtime.platform,
                                                 appVersion: runtime.appVersion,
                                                 capabilities: runtime.capabilities)
                    guard isCurrent(generation) else { return }
                    prepared = true
                }
                // Only a request made BEFORE this pass started is answered by it.
                // A click while the pass is already past its pending read is
                // answered by the next pass, which `nap` then starts at once.
                let answering = manualCheckPending ? manualCheckSerial : nil
                let (delay, foundNothing) = try await pass(engine, generation: generation,
                                                           policy: policy, announcePresence: maintainPresence)
                guard isCurrent(generation) else { return }
                if maintainPresence { maintainedAt = maintenanceStarted }
                failures = 0
                if let answering {
                    answerManualCheck(answering, foundNothing ? .nothingNew : .checked)
                }
                await nap(delay, generation, watch: foundNothing)
            } catch {
                guard isCurrent(generation) else { return }
                failures += 1
                // A failed pass invalidates the enrolment assumption too: the
                // next attempt re-announces this device rather than assuming
                // central still holds what the last successful pass established.
                prepared = false
                maintainedAt = nil
                let delay = runtime.backoff.delay(afterFailures: failures)
                let terminal = applyFailure(error, retryIn: delay)
                // Whenever the request was made, this attempt was the one serving
                // it and it did not complete. Answering here — rather than only
                // for a request that predates the pass — is also what stops a
                // failing enrolment from being retried without backoff.
                if manualCheckPending { answerManualCheck(manualCheckSerial, .failed) }
                if terminal { return }
                await nap(delay, generation)
            }
        }
    }

    /// Build or reuse the engine for this generation.
    private func resolveEngine(_ generation: InboxGeneration, bearer: String) async throws
        -> InboxReceiveEngine {
        if let existing = engine { return existing }
        let built = try await runtime.makeEngine(generation.account, bearer)
        guard isCurrent(generation) else { throw CancellationError() }
        engine = built
        return built
    }

    /// One pass, with this generation's observers attached for exactly its
    /// duration. Returns how long to wait before the next one.
    private func pass(_ engine: InboxReceiveEngine, generation: InboxGeneration,
                      policy: InboxAutoAccept, announcePresence: Bool = true) async throws
        -> (delay: TimeInterval, foundNothing: Bool) {
        passToken += 1
        let token = passToken
        let record = InboxPassRecord()
        var live = engine
        guard let conversationStore = runtime.conversationStore(generation.account) else {
            throw InboxConversationStoreError.unreadable
        }
        let names = deviceNames
        live.onReceipt = { [record] receipt in
            try Self.persistConversation(receipt, store: conversationStore,
                                         senderName: names[receipt.senderDeviceID] ?? "")
            record.add(receipt)
        }
        live.allowNewWork = { [weak self] in
            guard let self else { return false }
            return self.isCurrent(generation) && self.passToken == token
                && !self.isPaused && self.isForeground
        }
        live.onPending = { [record] tasks in record.observe(pending: tasks) }
        live.log = { [weak self, record] event in
            switch event {
            case .claimed:
                // The one live indicator, and the only callback that touches
                // published state before the pass returns. Guarded on BOTH the
                // generation and the pass token, so a late hop cannot overwrite
                // the state a finished pass established.
                Task { @MainActor in
                    guard let self, self.isCurrent(generation), self.passToken == token else {
                        return
                    }
                    self.state = .working
                }
            case .abandoned(let id, let cause):
                if cause == .leaseRenewalRefused || cause == .staleClaim { record.interrupted(id) }
            case .reportFailed(let id, let state):
                if state == .failedRetryable { record.interrupted(id) }
            case .reported(let id, let reported, let code):
                if reported == .failedRetryable { record.interrupted(id) }
                if reported == .attentionRequired || reported == .failedRetryable
                    || reported == .failedTerminal {
                    record.block(code)
                }
            default:
                break
            }
        }
        live.onProgress = { [weak self] progress in
            record.observe(progress: progress)
            Task { @MainActor in
                guard let self, self.isCurrent(generation), self.passToken == token else { return }
                // Actor hops may run out of order. Always publish the latest
                // synchronous observation, including across tasks in one pass.
                self.receiveProgress = record.progress
            }
        }
        defer {
            // Invalidate queued progress hops even when pass throws. An old
            // frame must never restore progress after cancellation or failure.
            if passToken == token { passToken += 1; receiveProgress = nil }
        }
        let result = try await live.pass(announcePresence: announcePresence)
        receiveProgress = nil
        // Invalidate BEFORE reading the record, so nothing else can publish over
        // the decision about to be made.
        passToken += 1
        guard isCurrent(generation) else { return (runtime.backoff.idle, false) }
        if let progress = record.progress {
            interruptedDownloads.removeAll { $0.taskID == progress.taskID }
        }
        if let progress = record.interruptedProgress {
            interruptedDownloads.insert(progress, at: 0)
            interruptedDownloads = Array(interruptedDownloads.prefix(20))
        }
        let landed = Set(record.receipts.map(\.taskID))
        interruptedDownloads.removeAll { landed.contains($0.taskID) }
        let delay = apply(result, record: record, generation: generation, policy: policy)
        // Nothing new means exactly this: this pass READ the pending list and
        // central listed nothing for this device, and nothing is waiting on an
        // answer or a blocker. `.idle` alone is not enough — the engine also
        // returns it when pending was non-empty and the claim leased nothing — and
        // a pass that worked a delivery is not "nothing" either. Anything short of
        // an observed empty list is for the status line to describe.
        let foundNothing: Bool
        if case .idle = result, case .ready = state, record.sawPending, record.pending.isEmpty {
            foundNothing = true
        } else {
            foundNothing = false
        }
        return (delay, foundNothing)
    }

    private func apply(_ result: InboxReceiveEngine.PassResult, record: InboxPassRecord,
                       generation: InboxGeneration, policy: InboxAutoAccept) -> TimeInterval {
        adopt(record.receipts, generation: generation)
        if record.sawPending { adoptPending(record.pending) }

        switch result {
        case .worked:
            if let receipt = record.receipts.last, !receipt.isReplay {
                // A REPLAY deliberately does not reach this arm. Its files are
                // real and its row belongs in the result list, but it landed at
                // the time the journal records — possibly weeks ago — and showing
                // "1 file saved" as the CURRENT status after a relaunch would
                // date somebody's old delivery to this moment.
                ledger.attentionCleared()
                state = receipt.kind == .message ? .savedMessage
                                                 : .saved(files: receipt.fileCount)
            } else if let blocker = record.blocker {
                state = .attention(.delivery(blocker))
                announce(.attention(.delivery(blocker)))
            } else {
                // Worked something that produced neither a commit nor a reported
                // blocker: central took the task back, or the report itself
                // failed. Nothing was saved, so nothing may say so.
                state = .ready(policy)
            }
            // Deliveries arrive in batches and the sender is usually still
            // watching, so the next pass is soon rather than on the idle poll.
            return runtime.backoff.afterWork

        case .idle:
            if !asking.isEmpty {
                state = .asking(count: asking.count)
                return inboxVisible ? 2 : runtime.backoff.blocked
            }
            if let blocker = record.blocker ?? pendingBlocker(record.pending) {
                state = .attention(.delivery(blocker))
                announce(.attention(.delivery(blocker)))
                return runtime.backoff.blocked
            }
            ledger.attentionCleared()
            state = .ready(policy)
            return inboxVisible ? min(2, runtime.backoff.idle) : runtime.backoff.idle

        case .notReceiving(let folderState):
            folder = InboxFolderSummary(
                state: folderState,
                isChosen: runtime.folder.hasFolder(account: generation.account))
            switch folderState {
            case .absent:
                state = .folderMissing
            case .unavailable(let problem):
                state = .attention(.folder(problem))
                announce(.attention(.folder(problem)))
            case .usable:
                // `notReceiving` with a usable folder is a contradiction this
                // build cannot interpret. Fail closed rather than fall through to
                // a state that promises a sender their file will land.
                state = .failed(.unknown)
            }
            return runtime.backoff.blocked
        }
    }

    /// Map a thrown error onto a state. Returns whether it is terminal for this
    /// generation — that is, whether the loop should stop rather than back off.
    private func applyFailure(_ error: Error, retryIn delay: TimeInterval) -> Bool {
        let seconds = Int(delay.rounded())
        if error is CancellationError { return true }
        if error is InboxKeyStoreError {
            // A refusing or locked keychain is not something another pass fixes,
            // and retrying it forever hides it behind an "offline" that is untrue.
            return fail(.keyUnavailable)
        }
        if error is InboxEnrolment.Failure { return fail(.enrolmentRefused) }
        if let inbox = error as? InboxError {
            switch inbox {
            case .network:
                state = .offline(retryInSeconds: seconds)
                return false
            case .api(let status, _):
                if status == 401 || status == 403 { return fail(.identity) }
                if status >= 500 || status == 429 {
                    state = .offline(retryInSeconds: seconds)
                    return false
                }
                return fail(.unknown)
            case .noCurrentDevice, .invalidIdentifier:
                return fail(.identity)
            case .unsupportedByServer, .unknownProtocolValue:
                return fail(.enrolmentRefused)
            case .malformedResponse, .rangeIgnored, .stateNotDeviceReportable,
                 .savedNotAsserted,
                 // Sender-side refusals. This RECEIVER never builds a create,
                 // so reaching one here means a client bug rather than a
                 // condition another pass could clear — enumerated rather than
                 // swept under a `default:` so the next case added to
                 // `InboxError` is a compile error here, not a silent `unknown`.
                 .invalidIdempotencyKey, .invalidWrappedKey,
                 .unsupportedWrapAlgorithm, .invalidKeyGeneration:
                return fail(.unknown)
            }
        }
        if error is URLError {
            state = .offline(retryInSeconds: seconds)
            return false
        }
        // Anything at all this build cannot name. Not `ready`, and not `offline`
        // either: an unknown condition that reads as a working inbox is the exact
        // failure the closed state enum exists to prevent.
        return fail(.unknown)
    }

    private func fail(_ failure: InboxRuntimeFailure) -> Bool {
        state = .failed(failure)
        if ledger.shouldAnnounce(failure) { runtime.notifier?.deliver(.failed(failure)) }
        return true
    }

    /// Take this pass's receipts into the result list.
    ///
    /// The generation check here is a SECOND, deliberately redundant one: `pass`
    /// has already refused to call `apply` for a superseded generation, so today
    /// this can only be reached with a current one. It is kept because the cost of
    /// being wrong is one account's delivery appearing under another's session,
    /// and because a future second call site would otherwise inherit no guard at
    /// all. The consequence for evidence is recorded in
    /// `testALateCompletionForTheOldAccountCannotTouchTheNewOne`: removing either
    /// guard alone leaves the test green, so the mutation that proves the
    /// property removes BOTH.
    private func adopt(_ receipts: [InboxReceipt], generation: InboxGeneration) {
        guard isCurrent(generation), !receipts.isEmpty else { return }
        for receipt in receipts {
            results.removeAll { $0.taskID == receipt.taskID }
            results.insert(receipt, at: 0)
            if ledger.shouldAnnounce(receipt) {
                runtime.notifier?.deliver(receipt.kind == .message
                                          ? .savedMessage
                                          : .saved(files: receipt.fileCount))
            }
        }
        if !receipts.isEmpty { refreshConversations() }
        if results.count > runtime.resultLimit {
            results = Array(results.prefix(runtime.resultLimit))
        }
        // Re-read the store rather than appending the receipt's own idea of what
        // landed: the store is what the commit wrote, and a list assembled from
        // receipts would drift from it across a relaunch or a replay.
        if receipts.contains(where: { $0.kind == .message }) { refreshMessages() }
    }

    /// Re-read this account's messages from the protected store.
    ///
    /// Cheap — a small directory of small files — but still not something to do
    /// per redraw: it is called when a generation starts and when a message
    /// lands, which are the only two moments the list can change.
    public func refreshMessages() {
        guard let generation, let store = runtime.messageStore(generation.account) else {
            messages = []
            return
        }
        messages = store.all()
    }

    private func loadHistory(_ owner: InboxGeneration) async {
        guard isCurrent(owner) else { return }
        let runtime = self.runtime
        let revision = historyRevision
        do {
            let snapshot = try await Task.detached(priority: .userInitiated) {
                let account = owner.account
                let bodies = runtime.messageStore(account)?.all() ?? []
                let store = runtime.conversationStore(account)
                try store?.importLegacy(messages: bodies, receipts: runtime.legacyReceipts(account))
                return (bodies, try store?.snapshot())
            }.value
            guard isCurrent(owner), !Task.isCancelled else { return }
            if revision != historyRevision {
                // A local send or deletion completed while the snapshot loaded.
                refreshMessages()
                refreshConversations()
                return
            }
            messages = snapshot.0
            if let state = snapshot.1, let store = runtime.conversationStore(owner.account) {
                applyHistory(state, store: store, account: owner.account)
            }
        } catch {
            if isCurrent(owner) { conversationStoreIssue = true }
        }
    }

    public func refreshConversations(importLegacy: Bool = false) {
        historyRevision &+= 1
        if importLegacy { refreshMessages() }
        guard let generation, let store = runtime.conversationStore(generation.account) else {
            conversations = []
            deletedTimelineIDs = []
            return
        }
        do {
            if importLegacy {
                try store.importLegacy(messages: messages, receipts: runtime.legacyReceipts(generation.account))
            }
            applyHistory(try store.snapshot(), store: store, account: generation.account)
        } catch {
            conversations = []
            conversationStoreIssue = true
        }
    }

    public func markConversationRead(_ peerDeviceID: String, observedEntryIDs: Set<String>? = nil) {
        guard let generation, let store = runtime.conversationStore(generation.account),
              let conversation = conversations.first(where: { $0.peerDeviceID == peerDeviceID })
        else { return }
        do {
            let ids = observedEntryIDs ?? conversation.entryIDs
            guard conversation.entries.contains(where: { $0.isUnread && ids.contains($0.id) }) else { return }
            try store.markRead(peerDeviceID: peerDeviceID, observedEntryIDs: ids, at: Date())
            refreshConversations()
        } catch { conversationStoreIssue = true }
    }

    // MARK: - local history deletion

    /// Delete ONE timeline row from this Mac.
    ///
    /// **Not a recall.** It reaches no central endpoint, no `PendingUploadPlan`,
    /// no content key, no idempotency key and no staged byte, and it cannot stop
    /// a delivery — a send already running goes on running and reporting, and
    /// every later status update it produces is swallowed by the tombstone this
    /// writes. What it removes is this Mac's history row and the Relayium-owned
    /// message body behind it. A received file already in the user's folder and
    /// an outgoing source file are not reachable from here at all.
    /// The peer is passed so the store can REFUSE an id that does not belong to
    /// the conversation the row was on. See `InboxConversationStore.delete`.
    public func deleteTimelineEntry(_ id: String, peerDeviceID: String) {
        deleteTimelineEntries([id], peerDeviceID: peerDeviceID)
    }

    /// Delete exactly the rows the open conversation showed.
    ///
    /// The caller passes the ids it OBSERVED as well as the peer, for the same
    /// reason `markConversationRead` does: a delivery committed between the
    /// screen being drawn and the user confirming has no tombstone, so it lands
    /// as a new unread entry instead of disappearing into a permanent
    /// peer-wide ban the user never asked for. The peer is then the store's
    /// check that every id in that snapshot really is this conversation's.
    public func deleteConversation(peerDeviceID: String, observedEntryIDs: Set<String>) {
        deleteTimelineEntries(observedEntryIDs, peerDeviceID: peerDeviceID)
    }

    #if os(macOS)
    func finishedLocalDeletion(_ ids: Set<String>, observed: InboxConversation?) -> Bool {
        guard let generation, let observed, ids.isSubset(of: deletedTimelineIDs),
              let store = runtime.conversationStore(generation.account),
              let cleanup = try? store.pendingPlaintextCleanup() else { return false }
        return observed.entries.filter { ids.contains($0.id) }.allSatisfy { entry in
            if let id = entry.messageID, cleanup.receivedMessageIDs.contains(id) { return false }
            if let id = entry.sentMessageID, cleanup.sentMessageIDs.contains(id) { return false }
            return true
        }
    }
    #endif

    private func deleteTimelineEntries(_ ids: Set<String>, peerDeviceID: String) {
        guard let generation, let store = runtime.conversationStore(generation.account),
              !ids.isEmpty else { return }
        do {
            // One locked read-modify-write. The tombstones are durable before
            // this returns; the unlinks below are the caller's half and are
            // retried by `applyHistory` if this process dies first.
            let cleanup = try store.delete(entryIDs: ids, peerDeviceID: peerDeviceID)
            // Read back rather than assumed: the store refuses an id belonging
            // to another peer, so unioning the REQUESTED set here would hide a
            // live send card for a job that was never actually deleted.
            deletedTimelineIDs = (try? store.deletedIDs()) ?? deletedTimelineIDs
            unlink(cleanup, store: store, account: generation.account)
            refreshConversations()
        } catch { conversationStoreIssue = true }
    }

    private func applyHistory(_ snapshot: InboxConversationStore.Snapshot,
                              store: InboxConversationStore, account: InboxAccountID) {
        if !snapshot.cleanup.isEmpty { unlink(snapshot.cleanup, store: store, account: account) }
        conversations = snapshot.conversations
        deletedTimelineIDs = snapshot.deleted
        conversationStoreIssue = false
    }

    /// Remove the protected bodies a deletion made this Mac responsible for, and
    /// record that they are gone.
    ///
    /// Only ids that actually unlinked are cleared, so a removal that failed
    /// stays owed and is retried on the next refresh rather than being marked
    /// done because the caller tried once.
    private func unlink(_ cleanup: InboxTimelineCleanup, store: InboxConversationStore,
                        account: InboxAccountID) {
        var received: [String] = []
        var sent: [String] = []
        if let messages = runtime.messageStore(account) {
            for id in cleanup.receivedMessageIDs where (try? messages.remove(id)) != nil {
                received.append(id)
            }
        }
        if let sentMessages = runtime.sentMessageStore(account) {
            for id in cleanup.sentMessageIDs where (try? sentMessages.remove(id)) != nil {
                sent.append(id)
            }
        }
        try? store.clearPlaintextCleanup(
            InboxTimelineCleanup(receivedMessageIDs: received, sentMessageIDs: sent))
        if !received.isEmpty { refreshMessages() }
    }

    // MARK: - the sender's durable history

    /// Persist one outgoing delivery the moment a durable plan owns its bytes.
    ///
    /// **The account is passed rather than implied, and it is checked.**
    /// `InboxSendModel` is app-scoped and knows its account as a plain string;
    /// this controller's stores are scoped to an `InboxAccountID`. They come from
    /// the same session one turn apart, and the consequence of trusting that is
    /// one account's sent history landing in another account's index — so the
    /// merge refuses unless the two agree.
    ///
    /// The message body, when there is one, is committed to the protected
    /// SENT-message store: a separate directory from received messages, keyed by
    /// job id. Sharing one directory would let a replayed receive whose task id
    /// equalled some job id overwrite a message the user was sent.
    /// `messageBody` is asked for the text ONLY once this method has established
    /// that a body is both wanted and missing, which is what keeps a recovered
    /// plan's staged plaintext unread on the ordinary path.
    @discardableResult
    public func recordSentHistory(_ event: InboxSentHistoryEvent,
                                  messageBody: () -> String? = { nil }) -> Bool {
        guard let generation, generation.account.value == event.accountID,
              let store = runtime.conversationStore(generation.account) else { return false }
        let entry = InboxTimelineEntry.sent(
            jobID: event.jobID, peerDeviceID: event.peerDeviceID,
            peerNameSnapshot: deviceNames[event.peerDeviceID] ?? "",
            kind: event.kind, at: event.at, byteCount: event.byteCount,
            files: event.files, state: event.state, taskID: event.taskID)
        do {
            let isNew = try store.recordSent(entry)
            // **Two crash windows, one condition.** A send can be interrupted
            // between the durable plan and the history row (`isNew` is true on
            // the next launch) or between the history row and the body (`isNew`
            // is false and the body is simply absent). Writing whenever the body
            // is MISSING covers both, and covers neither more than once.
            //
            // `isDeleted` is the gate rather than `isNew`, because a job the
            // user deleted has no row to be new: `recordSent` refuses it against
            // the tombstone and returns false, and without this check the very
            // next recovery pass would write the plaintext back for an entry
            // nothing on screen could ever delete again.
            if event.kind == .message, !store.isDeleted(entry.id),
               let sentMessages = runtime.sentMessageStore(generation.account),
               // Flattened deliberately: `try? load` is a DOUBLE optional, and
               // `== nil` on it would be true only when the read threw — so an
               // unflattened test would skip the write for every message that is
               // genuinely absent, which is every case this branch exists for.
               ((try? sentMessages.load(event.jobID)) ?? nil) == nil,
               let text = messageBody() {
                try sentMessages.commit(id: event.jobID, text: text, receivedAt: event.at)
            }
            refreshConversations()
            return isNew
        } catch {
            conversationStoreIssue = true
            return false
        }
    }

    /// Record what is now known about one outgoing delivery. Never moves it.
    public func updateSentHistory(accountID: String, jobID: String,
                                  state: InboxTimelineEntry.SentState,
                                  taskID: String? = nil) -> Bool {
        guard let generation, generation.account.value == accountID,
              let store = runtime.conversationStore(generation.account) else { return false }
        do {
            try store.updateSent(jobID: jobID, state: state, taskID: taskID)
            refreshConversations()
            return true
        } catch {
            conversationStoreIssue = true
            return false
        }
    }

    /// Whether this Mac's user has deleted this outgoing job's history.
    ///
    /// Read from a cached set rather than from disk: `InboxSendModel.publish()`
    /// asks it once per row on every state change, and a file read per row per
    /// progress tick would put the index in the upload's hot path. The set is
    /// refreshed by every `refreshConversations` and by every deletion, both of
    /// which are the only things that can change the answer.
    public func isSentHistoryDeleted(accountID: String, jobID: String) -> Bool {
        guard let generation, generation.account.value == accountID else { return false }
        return deletedTimelineIDs.contains(InboxTimelineEntry.sentID(jobID: jobID))
    }

    /// Migration input for sender builds that predate durable task tracking.
    /// Only nonterminal created rows with a real task id can be reconciled.
    public func recoverableSentHistory(accountID: String) -> [InboxTimelineEntry] {
        guard let generation, generation.account.value == accountID else { return [] }
        return conversations.flatMap(\.entries).filter {
            $0.direction == .sent && $0.sentState == .created && $0.sentTaskID != nil
                && !deletedTimelineIDs.contains($0.id)
        }
    }

    /// Snapshot the account once. Body reads, ordering and matching run on
    /// a cancellable worker. Only publish batches to the initiating session.
    public func searchHistory(_ rows: [InboxTimelineEntry], term: String, mode: InboxBrowseMode,
                              kind: InboxFileKind, account: String?,
                              order: InboxHistoryOrder = .newest, day: Date? = nil,
                              overviewNames: [String: String]? = nil,
                              receive: @escaping @MainActor @Sendable ([InboxHistoryHit]) -> Void) async {
        guard let generation, generation.account.value == account else { return }
        let runtime = self.runtime
        let publish: @MainActor @Sendable ([InboxHistoryHit]) -> Void = { [weak self] hits in
            guard !Task.isCancelled, self?.isCurrent(generation) == true else { return }
            receive(hits)
        }
        let worker = Task.detached(priority: .userInitiated) {
            let received = runtime.messageStore(generation.account)
            let sent = runtime.sentMessageStore(generation.account)
            #if os(macOS)
            let access = overviewNames == nil ? runtime.folder.openForReading(account: generation.account) : nil
            #endif
            let deviceMatches = Set(overviewNames?.compactMap { id, name in
                name.localizedCaseInsensitiveContains(term) ? id : nil
            } ?? [])
            var batch = [InboxHistoryHit]()
            let interval = day.flatMap { Calendar.current.dateInterval(of: .day, for: $0) }
            let candidates = rows.filter { row in
                guard let interval else { return true }
                return row.at >= interval.start && row.at < interval.end
            }
            guard !Task.isCancelled else { return }
            let ordered = candidates.sorted {
                if $0.at == $1.at { return $0.id > $1.id }
                return order == .oldest ? $0.at < $1.at : $0.at > $1.at
            }
            let sortedByFile = order == .size || order == .name
            for (i, entry) in ordered.enumerated() {
                guard !Task.isCancelled else { return }
                let matchesDevice = deviceMatches.contains(entry.peerDeviceID)
                var hits = InboxHistoryHit.matches(entry, term: term, mode: mode, kind: kind) {
                    if entry.direction == .received, let id = entry.messageID {
                        return try? received?.load(id)?.text
                    }
                    if entry.direction == .sent, let id = entry.sentMessageID {
                        return try? sent?.load(id)?.text
                    }
                    return nil
                }
                if overviewNames != nil {
                    // One result per entry. Avoid opening or statting files while
                    // the user types, even if a batch has many matching names.
                    if let first = hits.first {
                        hits = [first]
                    } else if matchesDevice {
                        let preview = entry.sentFiles.first?.name ?? entry.files.first?.displayName ?? ""
                        hits = [InboxHistoryHit(entry: entry, file: nil, snippet: preview)]
                    }
                }
                for var hit in hits {
                    guard !Task.isCancelled else { return }
                    if overviewNames == nil, let index = hit.file {
                        if entry.direction == .sent { hit.fileSize = entry.sentFiles[index].size }
                        #if os(macOS)
                        if entry.direction == .received, let access {
                            hit.fileSize = InboxLocalFiles(entry, index: index, access: access)?.files.first?.byteCount
                        }
                        #endif
                    }
                    batch.append(hit)
                }
                if !sortedByFile && !batch.isEmpty && (batch.count >= 40 || i % 128 == 0) {
                    await publish(batch)
                    batch.removeAll(keepingCapacity: true)
                }
            }
            guard !Task.isCancelled else { return }
            if order == .size {
                batch.sort { ($0.fileSize ?? -1) > ($1.fileSize ?? -1) }
            } else if order == .name {
                batch.sort { $0.snippet.localizedStandardCompare($1.snippet) == .orderedAscending }
            }
            if !batch.isEmpty { await publish(batch) }
        }
        await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
    }

    /// One received body, read from protected storage.
    public func message(for entry: InboxTimelineEntry) -> InboxMessage? {
        guard let generation, entry.direction == .received,
              let id = entry.messageID else { return nil }
        return try? runtime.messageStore(generation.account)?.load(id)
    }

    /// One body this Mac SENT, read from the separate protected store.
    public func sentMessage(for entry: InboxTimelineEntry) -> InboxMessage? {
        guard let generation, entry.direction == .sent,
              let id = entry.sentMessageID else { return nil }
        return try? runtime.sentMessageStore(generation.account)?.load(id)
    }

    #if os(macOS)
    public struct DeviceStorage: Sendable, Identifiable {
        public let id: String
        public var messages: Int64 = 0
        public var received: Int64 = 0
        public var unavailable = 0
    }

    public func storageUsage(only scope: InboxHistorySelection? = nil) async -> [DeviceStorage] {
        guard let generation else { return [] }
        let runtime = self.runtime
        let rows = conversations.filter { scope == nil || scope?.peer == $0.id }
        let worker = Task.detached(priority: .utility) { () -> [DeviceStorage] in
            let received = runtime.messageStore(generation.account)
            let sent = runtime.sentMessageStore(generation.account)
            let access = runtime.folder.openForReading(account: generation.account)
            var result = [DeviceStorage]()
            for peer in rows {
                var usage = DeviceStorage(id: peer.id)
                var counted = Set<URL>()
                for entry in peer.entries {
                    guard !Task.isCancelled else { return [] }
                    if let scope, !scope.ids.contains(entry.id) { continue }
                    if entry.kind == .message {
                        let store = entry.direction == .received ? received : sent
                        guard let id = entry.messageID ?? entry.sentMessageID,
                              let url = try? store?.path(id),
                              let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
                        else { usage.unavailable += 1; continue }
                        usage.messages += Int64(size)
                    }
                    for index in entry.files.indices {
                        guard !Task.isCancelled else { return [] }
                        guard let access, let file = InboxLocalFiles(entry, index: index, access: access)?.files.first,
                              let bytes = file.byteCount else { usage.unavailable += 1; continue }
                        if counted.insert(file.url).inserted { usage.received += bytes }
                    }
                }
                result.append(usage)
            }
            return result.sorted { $0.messages + $0.received > $1.messages + $1.received }
        }
        let data = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        return isCurrent(generation) && !Task.isCancelled ? data : []
    }

    /// A conversation can span years, multiple folders and deleted files.
    /// Find one accessible delivery off the UI thread, then recheck the grant
    /// and the live record before handing the selection to Finder.
    public func reveal(_ conversation: InboxConversation) async -> Bool {
        guard let generation,
              let live = conversations.first(where: { $0.id == conversation.id }),
              let access = runtime.folder.openForReading(account: generation.account) else { return false }
        let scan = Task.detached(priority: .userInitiated) { () -> (InboxTimelineEntry, Int)? in
            for entry in live.entries where entry.direction == .received && entry.kind == .files {
                for index in entry.files.indices {
                    if Task.isCancelled { return nil }
                    if InboxLocalFiles(entry, index: index, access: access) != nil {
                        return (entry, index)
                    }
                }
            }
            return nil
        }
        let candidate = await withTaskCancellationHandler { await scan.value } onCancel: { scan.cancel() }
        guard !Task.isCancelled, isCurrent(generation), let (entry, index) = candidate,
              let files = localFiles(entry, index: index, account: generation.account.value) else { return false }
        return await reveal(files)
    }

    public func localFiles(_ entry: InboxTimelineEntry, index: Int?, account: String?) -> InboxLocalFiles? {
        guard let generation, let account, generation.account.value == account,
              let live = InboxReceivedFileScope.current(accountID: activeAccountID,
                  conversations: conversations, deletedTimelineIDs: deletedTimelineIDs,
                  peerDeviceID: entry.peerDeviceID, entryID: entry.id),
              live.accountID == account, live.entry.files == entry.files,
              let access = runtime.folder.openForReading(account: generation.account) else { return nil }
        return InboxLocalFiles(live.entry, index: index, access: access)
    }

    public func reveal(_ selection: InboxLocalFiles) async -> Bool {
        // Hold the grant through the asynchronous Launch Services response.
        defer { withExtendedLifetime(selection) {} }
        var seen = Set<URL>()
        let folders = selection.urls.map { $0.deletingLastPathComponent() }.filter { seen.insert($0).inserted }
        guard !folders.isEmpty else { return false }
        return await runtime.showFolders(folders)
    }
    #endif

    public func isRemoved(_ peerDeviceID: String) -> Bool {
        deviceDirectoryLoaded
            && peerDeviceID != InboxConversationStore.legacySenderID
            && !currentDeviceIDs.contains(peerDeviceID)
    }

    public func displayName(for conversation: InboxConversation) -> String {
        let fallback = conversation.peerNameSnapshot.isEmpty
            ? String(conversation.peerDeviceID.prefix(8))
                                                               : conversation.peerNameSnapshot
        let base = deviceNames[conversation.peerDeviceID] ?? fallback
        let duplicates = conversations.filter {
            let otherFallback = $0.peerNameSnapshot.isEmpty
                ? String($0.peerDeviceID.prefix(8)) : $0.peerNameSnapshot
            return (deviceNames[$0.peerDeviceID] ?? otherFallback) == base
        }
        return duplicates.count > 1
            ? base + " · " + String(conversation.peerDeviceID.suffix(6)) : base
    }

    nonisolated private static func persistConversation(_ receipt: InboxReceipt,
                                            store: InboxConversationStore,
                                            senderName: String) throws {
        _ = try store.record(.received(taskID: receipt.taskID,
            peerDeviceID: receipt.senderDeviceID,
            peerNameSnapshot: senderName,
            kind: receipt.kind == .message ? .message : .files,
            at: receipt.savedAt,
            messageID: receipt.kind == .message ? receipt.taskID : nil,
            files: receipt.urls.map(InboxTimelineEntry.FileReference.init),
            byteCount: receipt.byteCount))
    }

    private func refreshDeviceDirectory(bearer: String, generation: InboxGeneration) async {
        guard let rows = try? await runtime.deviceDirectory(bearer), isCurrent(generation) else { return }
        currentDeviceIDs = Set(rows.map(\.id))
        deviceNames = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.name) })
        deviceDirectoryLoaded = true
    }

    private func adoptPending(_ tasks: [InboxTask]) {
        // A task central holds with NO error code is one waiting for the user's
        // answer under `ask`. A task holding an error code is a blocker, and the
        // two must not be merged: answering the second would be this machine
        // clearing a problem it has not fixed.
        asking = tasks
            .filter { $0.state == .attentionRequired && $0.errorCode.isNone }
            .map { InboxAskItem(id: $0.id, ciphertextBytes: $0.ciphertextBytes,
                                expiresAt: $0.expiresAt) }
    }

    private func pendingBlocker(_ tasks: [InboxTask]) -> InboxDeviceErrorCode? {
        for task in tasks where task.state == .attentionRequired {
            if case .device(let code) = task.errorCode, code != .none { return code }
        }
        return nil
    }

    private func announce(_ notification: InboxNotification) {
        guard case .attention(let attention) = notification,
              ledger.shouldAnnounce(attention) else { return }
        runtime.notifier?.deliver(notification)
    }

    private func publish(_ next: InboxRuntimeState, for generation: InboxGeneration) {
        guard isCurrent(generation) else { return }
        state = next
    }

    private func nap(_ seconds: TimeInterval, _ generation: InboxGeneration, watch: Bool = false) async {
        guard isCurrent(generation) else { return }
        // A check is outstanding, so the next pass is now rather than after the
        // interval. Read on the main actor, where `checkNow` sets it.
        if manualCheckPending { return }
        // A pause that landed while the pass ran woke nothing — nothing was
        // sleeping — and the finished pass then published its own state over
        // `paused`. Go straight back to the gate, which re-publishes `paused` and
        // sleeps there, instead of showing Ready for a whole interval.
        if isPaused, state != .paused { return }
        // The mark is read here, on the main actor and after the check above, so a
        // `checkNow` (or any other wake) that lands in the hop into the sleeper is
        // not lost; a wake from before this point is not replayed.
        let mark = runtime.sleeper.wakeMark()
        guard watch, isForeground, !isPaused,
              let client = engine?.transport as? InboxClient, client.pendingWaitSeconds > 0 else {
            await runtime.sleeper.sleep(seconds, unlessWokenSince: mark)
            return
        }
        let deadline = min(inboxVisible ? 5 : 12, client.pendingWaitSeconds)
        let sleeper = runtime.sleeper
        let listener = Task {
            let ready = await client.waitForPending(seconds: deadline)
            if !ready, !Task.isCancelled {
                // Ignore immediate empty pages from downgraded or busy servers.
                try? await Task.sleep(nanoseconds: UInt64(min(30, max(1, seconds)) * 1e9))
            }
            if !Task.isCancelled { sleeper.wake() }
        }
        defer { listener.cancel() }
        await sleeper.sleep(TimeInterval(deadline + 2), unlessWokenSince: mark)
    }

    private func answerManualCheck(_ serial: Int, _ outcome: InboxManualCheck) {
        guard manualCheckPending, manualCheckSerial == serial else { return }
        manualCheckPending = false
        manualCheckState = state
        manualCheck = outcome
    }

    /// Withdraw an outstanding or answered check without claiming any result.
    private func dropManualCheck() {
        manualCheckPending = false
        manualCheckState = nil
        manualCheck = .none
    }

    // MARK: - the user's own controls

    /// Choose a receive folder. Does NOT turn receiving on: that stays the
    /// separate decision `InboxReceiveFolder` refuses to merge, and a folder
    /// chosen while the policy is Off leaves the policy Off.
    public func chooseFolder(_ url: URL) {
        guard let generation else { return }
        settingsError = nil
        do {
            try runtime.folder.chooseFolder(url, account: generation.account)
        } catch InboxFolderError.notWritable {
            settingsError = .folderNotWritable
            return
        } catch {
            settingsError = .folderBookmarkFailed
            return
        }
        refreshFolder()
        restart()
    }

    /// Forget the grant AND the policy together, for the reason `forget` records.
    public func removeFolder() {
        guard let generation else { return }
        settingsError = nil
        // Removing the grant also switches receiving off, so central has to be
        // told for the same reason an explicit Off does.
        if policy != .off {
            runtime.folder.setStopAnnouncementPending(true, account: generation.account)
        }
        runtime.folder.forget(account: generation.account)
        policy = .off
        refreshFolder()
        restart()
    }

    /// Off, Ask every time, or Automatically. Refused for the two non-`off`
    /// answers without a folder, and the refusal is reported rather than silently
    /// choosing one.
    public func setPolicy(_ next: InboxAutoAccept) {
        guard let generation else { return }
        settingsError = nil
        do {
            try runtime.folder.setReceivePolicy(next, account: generation.account)
        } catch {
            settingsError = .noFolderChosen
            return
        }
        // Only a CHANGE to Off is news for central.
        if next == .off, policy != .off {
            runtime.folder.setStopAnnouncementPending(true, account: generation.account)
        } else if next != .off {
            // A newer non-off announcement supersedes an unsent stop transition.
            runtime.folder.setStopAnnouncementPending(false, account: generation.account)
        }
        policy = next
        restart()
    }

    /// Stop claiming, without changing the user's stored answer. Sticky: it
    /// survives the window closing and every pass in between, and only `resume`
    /// clears it.
    public func pause() {
        guard generation != nil, !isPaused else { return }
        dropManualCheck()
        isPaused = true
        state = .paused
        runtime.sleeper.wake()
    }

    public func resume() {
        guard generation != nil, isPaused else { return }
        isPaused = false
        state = .loading
        runtime.sleeper.wake()
    }

    /// The app entered or left the foreground.
    ///
    /// **`.inactive` is not background, and no caller may treat it as one.** An
    /// app switcher swipe, Control Centre, a call banner and a system alert all
    /// produce `.inactive` while the app is still running and still visible;
    /// stopping a delivery for any of them would cancel a transfer the user can
    /// see, several times a session. `AppLifecyclePhase` already draws that line
    /// and `RelayiumApp.lifecycle(_:)` is the one place iOS maps a `ScenePhase`
    /// through it.
    ///
    /// ## Why leaving stops the loop rather than pausing it
    ///
    /// `pause()` is the USER's answer and is sticky: it survives launches, it is
    /// cleared only by an explicit resume, and it renders as *Paused*. Reusing it
    /// for the app lifecycle would tell somebody who never touched the control
    /// that they had paused their inbox, and — worse — a `resume()` on the way
    /// back would silently clear a pause they DID set. So the two are separate,
    /// and the ordering in `run` is `isPaused` first: a user who paused stays
    /// paused across a trip to the home screen.
    ///
    /// ## Why coming back restarts instead of merely waking
    ///
    /// `restart()` bumps the generation, which is what makes the return honest.
    /// The pass that was in flight when the user left was cancelled mid-way — it
    /// may have been between a download and a journal write — and `restart` is
    /// the path every other invalidating change already takes, so recovery here
    /// is the same recovery a policy change gets rather than a second one. It
    /// also re-publishes the state synchronously, so the first frame after
    /// returning says *Setting up…* rather than a `ready` left over from before.
    ///
    /// Idempotent, and a no-op with no account: `session(_:)` is what starts a
    /// generation, and a lifecycle event may not manufacture one.
    public func foreground(_ active: Bool) {
        guard isForeground != active else { return }
        isForeground = active
        guard generation != nil else { return }
        if active {
            restart()
        } else {
            stopLoop()
        }
    }

    /// Try again now. The control that makes a bounded backoff bearable: without
    /// it, a user who has just fixed their folder waits out whatever interval the
    /// last failure earned.
    public func retryNow() {
        guard generation != nil else { return }
        settingsError = nil
        refreshFolder()
        restart()
    }

    /// Whether "check now" can do anything at all right now.
    ///
    /// Every gate the loop itself applies, read from the same facts: an account,
    /// the foreground, no pause, a policy that is not Off, a chosen folder, and a
    /// loop that has not stopped for good. A surface renders the control only
    /// where this holds, so the button is never one that does nothing.
    public var canCheckNow: Bool {
        guard let generation, identity != nil, isForeground, !isPaused,
              endedGeneration != generation else { return false }
        if case .failed = state { return false }
        return runtime.folder.receivePolicy(account: generation.account) != .off
            && runtime.folder.hasFolder(account: generation.account)
    }

    /// Check with central now instead of waiting for the next scheduled pass.
    ///
    /// **Not `retryNow()`.** That restarts the generation, which cancels a
    /// delivery in flight. This only wakes the loop that is already running, so a
    /// transfer mid-download is never interrupted by a person asking whether
    /// anything else has arrived.
    ///
    /// What it can and cannot do, and the copy says the same: it asks central
    /// for deliveries that have FINISHED uploading. A sender's upload still in
    /// progress is not a task yet and no check can fetch it, and nothing here
    /// makes bytes move faster. It answers nothing on the user's behalf — under
    /// Ask, held deliveries still need their own Receive or Decline.
    ///
    /// Coalescing: while a check is outstanding, further calls change nothing. At
    /// most one extra pass per request, run serially by the one loop, so repeated
    /// clicks cannot start passes in parallel or add polling beyond what the user
    /// asked for.
    @discardableResult
    public func checkNow() -> Bool {
        guard canCheckNow else { return false }
        if manualCheckPending { return true }
        manualCheckSerial += 1
        manualCheckPending = true
        manualCheckState = nil
        manualCheck = .checking
        runtime.sleeper.wake()
        return true
    }

    /// Answer a task central is holding under `ask`.
    ///
    /// Only ever from this method, which only ever runs from a control the user
    /// pressed. Nothing in the engine or the loop can answer for them —
    /// `requeueRecovered` explicitly refuses to touch a held task.
    public func respond(toAsk taskID: String, accept: Bool) {
        guard let generation, let engine,
              let question = asking.first(where: { $0.id == taskID }) else {
            return
        }
        settingsError = nil
        asking.removeAll { $0.id == taskID }
        state = asking.isEmpty ? .loading : .asking(count: asking.count)
        let sleeper = runtime.sleeper
        Task { @MainActor [weak self] in
            do {
                try await engine.respond(toAsk: taskID, accept: accept)
            } catch {
                guard let self, self.isCurrent(generation) else { return }
                self.settingsError = .askResponseFailed
                // Put it back: the question is still open, and a device that
                // silently dropped it would leave the sender waiting forever on
                // an answer this Mac believes it gave.
                if !self.asking.contains(where: { $0.id == taskID }) {
                    self.asking.append(question)
                }
                self.state = .asking(count: self.asking.count)
                return
            }
            guard let self, self.isCurrent(generation) else { return }
            sleeper.wake()
        }
    }

    /// Show a completed delivery in Finder.
    ///
    /// Refuses anything that is not in this generation's own result list. That is
    /// the whole guard: a URL cannot reach the Finder unless it came from a
    /// journal the commit wrote, was adopted under the current generation, and is
    /// still known. An arbitrary path handed to this method does nothing.
    public func reveal(_ receipt: InboxReceipt) {
        guard let known = results.first(where: { $0.taskID == receipt.taskID }),
              !known.urls.isEmpty else { return }
        runtime.reveal(known.urls)
    }

    /// Show the folder every delivery lands in.
    ///
    /// **The section's one Finder action, replacing a button per row.** Recently
    /// received used to carry an identical *Show in Finder* on every row, each
    /// selecting the files of that one delivery — a column of identical controls
    /// beside a column of identical "1 file saved" summaries. The rows name their
    /// own files now, and the single question they leave is "where did all this
    /// land", which is one place and not one place per row.
    ///
    /// It goes through the SAME `runtime.reveal` seam as `reveal(_:)`, so this
    /// adds no second path from the app to the Finder. What it hands over is the
    /// user's own chosen folder — not a received path, and nothing derived from a
    /// delivery — so there is no list membership to check: the guard `reveal(_:)`
    /// needs exists because a receipt's URLs come from a journal, and this URL
    /// comes from the folder grant the user gave in a system panel.
    ///
    /// Nothing happens without a folder, which is the honest answer rather than a
    /// Finder window on somebody's home directory.
    public func revealReceiveFolder() {
        guard let url = folder.url else { return }
        runtime.reveal([url])
    }

    /// The newest completed delivery, for the menu bar's single Reveal item.
    public var latestResult: InboxReceipt? { results.first }

    // MARK: - notification authorization

    /// Ask the platform again.
    ///
    /// Called when the Device Inbox pane appears and every time the app becomes
    /// active, which is the pair that covers the journey this exists for: the
    /// user reads the warning, presses the button, changes the switch in System
    /// Settings, and comes back. macOS publishes no change notification for
    /// notification authorization, so re-asking at those two moments is the whole
    /// mechanism — there is no event to subscribe to.
    ///
    /// Safe to call on every activation, unlike `refreshFolder`: that one costs a
    /// real create-and-remove probe inside the user's own folder, while this is an
    /// asynchronous read that writes nothing anywhere.
    public func refreshNotificationPermission() {
        runtime.refreshNotificationPermission()
    }

    /// The platform's answer, from whatever asked for it.
    ///
    /// Not guarded by a generation. This is an app-and-Mac fact rather than an
    /// account-scoped one, so an answer that arrives across a sign-out is still
    /// the correct answer — the generation guards exist to stop ONE account's
    /// work being shown under another's, and this belongs to neither.
    public func updateNotificationPermission(_ next: InboxNotificationPermission) {
        guard notificationPermission != next else { return }
        notificationPermission = next
        // A refusal saying System Settings could not be opened describes a problem
        // the user no longer has, and its section is about to disappear anyway.
        // Leaving it standing would be the stale-message version of exactly the
        // untruth this state was added to remove. Only that one refusal is
        // cleared: an unrelated message the user has not read yet is not this
        // measurement's to discard.
        if !next.needsAttention, settingsError == .notificationSettingsUnavailable {
            settingsError = nil
        }
    }

    /// Take the user to this app's notification settings.
    ///
    /// Reports the refusal rather than swallowing it. A button that does nothing
    /// when pressed is exactly the defect this batch was opened for, and "System
    /// Settings would not open" is a sentence a person can act on, while silence
    /// is not.
    public func openNotificationSettings() {
        settingsError = runtime.openNotificationSettings()
            ? nil : .notificationSettingsUnavailable
    }

    /// Re-measure the grant. Costs a real create-and-remove probe, so it is
    /// called on an explicit action or when a surface appears — never per redraw.
    public func refreshFolder() {
        guard let generation else {
            folder = .none
            return
        }
        let isChosen = runtime.folder.hasFolder(account: generation.account)
        folder = InboxFolderSummary(state: runtime.folder.inspect(account: generation.account),
                                    isChosen: isChosen)
    }

    /// For surfaces that must not read the loop's transient states to decide
    /// whether an account is present at all.
    public var isSignedIn: Bool { generation != nil }
}
