#if DEBUG
import Foundation
import Combine
import RelayiumAppKit
import RelayiumKit

/// Deterministic Device Inbox launches for the UI suite.
///
/// **It does not exist in a Release build.** The whole file is inside `#if DEBUG`,
/// so a shipped binary contains neither the flags nor the stub transport below —
/// the same compile-time absence `UITestMode` relies on, and for a sharper
/// reason: what this substitutes is the thing that decides what gets WRITTEN to
/// a user's disk.
///
/// ## Why these fixtures drive the real receiver
///
/// The obvious shortcut would be a debug hook that sets `InboxRuntimeState`
/// directly. That would be the "half-wired fixture" this workspace has already
/// been bitten by: it would prove that a label renders, and nothing about whether
/// the product can reach the state the label names. So instead each mode
/// substitutes ONE seam — the transport — and lets the real enrolment, the real
/// key store, the real sealed box, the real Stored Wire decryptor, the real
/// destination planner, the real `linkat` commit and the real journal run. The
/// ciphertext the result fixture serves is produced by the production encryptors
/// from a key sealed to the key this device generated during the launch, so a
/// completed result on screen means a file genuinely landed on disk.
///
/// ## Isolation
///
/// Every store this touches is either in memory or under a launch-owned
/// directory that is emptied first: the key history, the folder bookmark and
/// policy, the journal directory and the receive folder itself. Isolating one
/// store is not isolating the app — the installed product's keychain items,
/// defaults and receive folder must be unreachable from an acceptance launch.
enum UITestInbox {
    // nonlocalized: test-only launch arguments, absent from Release
    static let readyArgument = "--relayium-ui-testing-inbox-ready"
    static let attentionArgument = "--relayium-ui-testing-inbox-attention"
    static let workingArgument = "--relayium-ui-testing-inbox-working"
    static let resultArgument = "--relayium-ui-testing-inbox-result"
    static let askArgument = "--relayium-ui-testing-inbox-ask"
    /// Check now, end to end, with no network.
    ///
    /// Full maintenance is stretched to an hour. Fast foreground probes remain
    /// active, but only explicit checks advance the script; each such read is
    /// held for a moment so Checking… is a state a person can see. The first
    /// check finds nothing; the second finds one delivery, built and committed
    /// through the same production path as the result fixture.
    static let checkArgument = "--relayium-ui-testing-inbox-check"

    /// Notification authorization the platform will not produce on demand.
    ///
    /// **Why these are substituted at all**, when every other fixture in this file
    /// insists on driving the real thing: `UNUserNotificationCenter` answers from
    /// the state of the MACHINE. A runner where someone once allowed Relayium
    /// reports `authorized`, one where nobody has reports `notDetermined`, and
    /// there is no API that makes it report `denied` — the only way is a human
    /// pressing Don't Allow, once, permanently, on that machine. A suite built on
    /// that would measure the runner rather than the product, which is the exact
    /// failure `UITestMode` records for the keychain.
    ///
    /// So this substitutes the ONE seam the platform owns, and everything above
    /// it stays real: the same `InboxController`, the same published permission,
    /// the same copy layer, the same SwiftUI section, the same button. The
    /// mapping from `UNAuthorizationStatus` that these stand in for is total and
    /// covered separately by `InboxNotificationPermissionTests`, so the untested
    /// gap is only the platform call itself.
    ///
    /// They are additive to a mode above rather than a mode of their own,
    /// deliberately: the claim being checked is that a Mac with banners switched
    /// off still says it is READY to receive, and that is only visible when the
    /// receiver underneath is genuinely running.
    // nonlocalized: test-only launch arguments, absent from Release
    static let notificationsDeniedArgument = "--relayium-ui-testing-inbox-notifications-denied"
    /// Denied, and repaired: the fixture reports `allowed` once the pane's own
    /// button has been pressed, standing in for the user changing the switch in
    /// System Settings and coming back.
    // nonlocalized: a test-only launch argument, absent from Release
    static let notificationsRecoverArgument = "--relayium-ui-testing-inbox-notifications-recover"

    static let showsReady = ProcessInfo.processInfo.arguments.contains(readyArgument)
    static let showsAttention = ProcessInfo.processInfo.arguments.contains(attentionArgument)
    static let showsWorking = ProcessInfo.processInfo.arguments.contains(workingArgument)
    static let showsResult = ProcessInfo.processInfo.arguments.contains(resultArgument)
    static let showsAsk = ProcessInfo.processInfo.arguments.contains(askArgument)
    static let showsCheck = ProcessInfo.processInfo.arguments.contains(checkArgument)
    static let deniesNotifications = ProcessInfo.processInfo.arguments
        .contains(notificationsDeniedArgument)
    static let recoversNotifications = ProcessInfo.processInfo.arguments
        .contains(notificationsRecoverArgument)

    static var isActive: Bool {
        showsReady || showsAttention || showsWorking || showsResult || showsAsk || showsCheck
    }

    /// One private root for this app process.
    ///
    /// XCTest terminates one app and can launch the next before the old process
    /// has released every journal/file handle.  Reusing three fixed Application
    /// Support paths therefore made a best-effort `removeItem` race the previous
    /// receiver: a failed removal was ignored and the new fixture inherited a
    /// completed journal.  A process-unique root makes isolation structural and
    /// also lets the two CI class shards run without sharing fixture state.
    private static let launchRoot: URL? = {
        guard let support = try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true) else { return nil }
        let root = support
            .appendingPathComponent("uitest-inbox", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: root,
                                                    withIntermediateDirectories: true)
            return root
        } catch {
            return nil
        }
    }()

    /// The mode's own controller, or nil when this launch is not an inbox one.
    @MainActor
    static func makeController() -> InboxController? {
        guard UITestMode.isActive, isActive else { return nil }
        let folderStore = InMemoryInboxFolderStore()
        let keys = InMemoryInboxDeviceKeyStore()
        guard let root = launchDirectory("uitest-inbox-receive"),
              let journalRoot = launchDirectory("uitest-inbox-journal"),
              // The message store is the fixture's OWN, and separate from the
              // journal root for the reason the product keeps them apart: a
              // journal entry is bookkeeping about a delivery and a message is
              // the delivery. A launch that shared one directory would let the
              // journal's prune reach a message record.
              let messageRoot = launchDirectory("uitest-inbox-messages"),
              // v3 makes the authenticated sender part of the durable receive
              // commit. Keep that index launch-local too: without it every pass
              // fails before heartbeat/pending/claim and a ready fixture looks
              // like a broken receiver rather than exercising its intended state.
              let conversationRoot = launchDirectory("uitest-inbox-conversations")
        else { return nil }
        let journals = InboxJournalStore(directory: journalRoot)
        let messages = InboxMessageStore(directory: messageRoot)
        let conversations = InboxConversationStore(directory: conversationRoot)

        // The attention fixture needs a grant that RESOLVES nowhere, which a real
        // bookmark cannot be made to do on demand — the seam the Phase 2A review
        // added for exactly this reason.
        let bookmarking: InboxFolderBookmarking = showsAttention
            ? UITestUnresolvableBookmarking() : UITestPathBookmarking()
        let folder = InboxReceiveFolder(store: folderStore, bookmarking: bookmarking)

        // Written through the product's own setters, so the fixture cannot end up
        // in a state the app itself is unable to reach. The attention mode stores
        // the grant directly because its bookmarking refuses to probe.
        let account = try? InboxAccountID(UITestInbox.accountID)
        if let account {
            if showsAttention {
                folderStore.setBookmarkData(Data(root.path.utf8), account: account)
                folderStore.setReceivePolicy(.auto, account: account)
            } else {
                _ = try? folder.chooseFolder(root, account: account)
                try? folder.setReceivePolicy(showsAsk ? .ask : .auto, account: account)
            }
        }

        let box = UITestInboxControllerBox()
        let transport = UITestInboxTransport(mode: mode, isManualCheck: {
            await MainActor.run { box.controller?.manualCheck == .checking }
        })
        // nil unless a launch asked for it, so the eight launches that do not
        // mention notifications keep the production defaults: nothing reports a
        // permission, the controller stays `unmeasured`, and the pane renders no
        // banner section at all.
        let banners = (deniesNotifications || recoversNotifications)
            ? UITestBannerPermission(recovers: recoversNotifications) : nil
        // The box is populated after the runtime and controller are built.
        let controller = InboxController(runtime: InboxRuntime(
            folder: folder,
            makeEngine: { account, _ in
                InboxReceiveEngine(transport: transport, keys: keys, journals: journals,
                                   messages: messages, folder: folder, account: account)
            },
            notifier: nil,
            // The same store the engine commits into, so the fixture's surface
            // reads back what its own receiver wrote rather than an empty list
            // the product would never show.
            messageStore: { _ in messages },
            conversationStore: { _ in conversations },
            // The PRODUCTION sleeper, with the intervals scaled down. The first
            // version of this fixture used a sleeper that returned immediately,
            // which turned the loop into a tight main-actor cycle: the app stayed
            // alive but the settings window never rendered its status inside
            // twenty seconds, and four acceptance launches failed for a reason
            // that had nothing to do with the product. A real short wait keeps the
            // suite fast without starving the UI it exists to look at.
            sleeper: InboxTaskSleeper(),
            reveal: { _ in },
            showFolders: { folders in
                !folders.isEmpty && folders.allSatisfy { FileManager.default.isReadableFile(atPath: $0.path) }
            },
            // The box is captured STRONGLY and holds the controller weakly, which
            // is the direction that terminates: the controller owns the runtime,
            // the runtime owns this closure, and this closure owns the box. Held
            // the other way round the box is deallocated the moment this factory
            // returns, and every refresh silently reports to nothing.
            refreshNotificationPermission: {
                guard let banners else { return }
                let next = banners.current
                Task { @MainActor in box.controller?.updateNotificationPermission(next) }
            },
            // Returns the fixture's answer and NEVER opens System Settings. A
            // suite that launched another app would leave it on screen for every
            // test after it and would be measuring macOS, not this pane.
            openNotificationSettings: { banners?.open() ?? false },
            platform: AppEnvironment.inboxPlatform,
            appVersion: "uitest",  // nonlocalized: a build label, never displayed
            backoff: showsCheck
                ? InboxBackoff(idle: 3600, afterWork: 3600, first: 1, cap: 2, blocked: 3600)
                : InboxBackoff(idle: 1, afterWork: 1, first: 1, cap: 2, blocked: 1)))
        box.controller = controller
        box.checkObservation = controller.$manualCheck.removeDuplicates().sink { [weak transport] state in
            if state == .checking { transport?.beginManualCheck() }
        }
        return controller
    }

    /// The account the signed-in acceptance fixture holds. Matched to
    /// `UITestAccountTransport`'s `/api/me`, so the controller's own account
    /// binding is the one the rest of the app is signed in as.
    // nonlocalized: an acceptance fixture account id
    static let accountID = "acct_uitest"
    // nonlocalized: the server-authenticated sender row for every fixture task
    static let senderDeviceID = "dev_sender_uitest"

    enum Mode { case ready, attention, working, result, ask, check }

    static var mode: Mode {
        if showsAttention { return .attention }
        if showsWorking { return .working }
        if showsResult { return .result }
        if showsAsk { return .ask }
        if showsCheck { return .check }
        return .ready
    }

    /// A directory of this launch's own.
    ///
    /// Application Support, deliberately, and not `temporaryDirectory` or
    /// `cachesDirectory`: `IOSSurfaceGuardTests` refuses both anywhere in these
    /// sources, because a received file must never land somewhere the system can
    /// purge — and a journal even less so, since it is what stops a delivery
    /// being written twice.
    private static func launchDirectory(_ name: String) -> URL? {
        guard let root = launchRoot else { return nil }
        let directory = root.appendingPathComponent(name, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory,
                                                    withIntermediateDirectories: true)
            return directory
        } catch {
            return nil
        }
    }
}

/// Holds the weak controller and the manual-check observation for this launch.
///
/// The seams are built as part of the runtime the controller is initialised
/// with, so they cannot capture it. Weak, so the box cannot be what keeps a
/// launch's controller alive.
@MainActor
private final class UITestInboxControllerBox {
    weak var controller: InboxController?
    var checkObservation: AnyCancellable?
}

/// The platform's answer about banners, and the user's trip to System Settings,
/// both faked — and nothing else about the pane is.
///
/// `recovers` is the difference between the two launches this file offers. Both
/// start denied. The recovering one treats a press of the pane's own button as
/// the user having gone and switched notifications back on, so the NEXT refresh
/// answers `allowed` — which is what makes "the surface updates when
/// authorization changes" a property the suite can actually observe rather than
/// one it has to take on trust. It also makes the press load-bearing: a button
/// wired to nothing never flips this, and the test fails.
///
/// The non-recovering one answers `false` from `open`, which is the platform
/// refusing to open its own settings. That branch has to be driven somewhere,
/// because the alternative to reporting it is a button that silently does
/// nothing — the defect this whole batch exists to remove.
private final class UITestBannerPermission: @unchecked Sendable {
    private let lock = NSLock()
    private let recovers: Bool
    private var opened = false

    init(recovers: Bool) { self.recovers = recovers }

    var current: InboxNotificationPermission {
        lock.lock(); defer { lock.unlock() }
        return recovers && opened ? .allowed : .denied
    }

    func open() -> Bool {
        lock.lock(); defer { lock.unlock() }
        opened = true
        return recovers
    }
}

/// A bookmark that is just the path. Enough for a real directory in a real
/// launch, and it never touches the sandbox's finite scope budget.
private struct UITestPathBookmarking: InboxFolderBookmarking {
    func bookmark(for url: URL) throws -> Data { Data(url.path.utf8) }
    func resolve(_ data: Data) throws -> (url: URL, isStale: Bool) {
        guard let path = String(data: data, encoding: .utf8) else {
            throw InboxFolderError.bookmarkFailed
        }
        return (URL(fileURLWithPath: path), false)
    }
    func startAccess(to url: URL) -> Bool { true }
    func stopAccess(to url: URL) {}
}

/// The grant that will not resolve: a folder deleted, renamed, or on a volume
/// that is not mounted.
private struct UITestUnresolvableBookmarking: InboxFolderBookmarking {
    func bookmark(for url: URL) throws -> Data { Data(url.path.utf8) }
    func resolve(_ data: Data) throws -> (url: URL, isStale: Bool) {
        throw InboxFolderError.bookmarkFailed
    }
    func startAccess(to url: URL) -> Bool { false }
    func stopAccess(to url: URL) {}
}

/// Central, answered in process.
///
/// It holds one delivery, and it BUILDS that delivery from the public key this
/// launch's own device registered — which is what makes the result fixture a
/// real decrypt rather than a fixture agreeing with itself.
private final class UITestInboxTransport: InboxTransport, @unchecked Sendable {
    private let lock = NSLock()
    private let mode: UITestInbox.Mode
    private var publicKey: String = ""
    private var ciphertext = Data()
    private var delivered = false
    /// Retained so the stalled stream is never finished. `working` is a state a
    /// person has to be able to LOOK at, which means the pass has to still be in
    /// it when the assertion runs.
    private var heldStream: BoundedDataStream?
    /// Only explicit Check now requests advance this fixture's script.
    private let isManualCheck: @Sendable () async -> Bool
    private var manualChecks = 0
    /// The ask fixture's answers, by task id: `true` accepted, `false` declined.
    /// An answered task is no longer held for the user, so it leaves `pending`,
    /// and it cannot be answered a second time.
    private var askAnswers: [String: Bool] = [:]

    init(mode: UITestInbox.Mode, isManualCheck: @escaping @Sendable () async -> Bool) {
        self.mode = mode
        self.isManualCheck = isManualCheck
    }

    func beginManualCheck() { sync { manualChecks += 1 } }

    // nonlocalized: acceptance fixture identifiers, never displayed
    private static let deviceID = "dev_this"
    private static let taskID = "task_uitest"
    /// **Three distinctly named files, and not one.**
    ///
    /// The result surface used to describe a delivery as a count, so one file
    /// was enough to drive it. It names what arrived now, and the property worth
    /// checking is that two rows of a list can be told apart — which a fixture
    /// delivering one file called `brief.txt` cannot show. These go through the
    /// production manifest, encryptor, decryptor and commit exactly as one file
    /// did, so the names on screen are names that were genuinely written to
    /// disk.
    // nonlocalized: acceptance fixture file names
    private static let fileNames = ["brief.txt", "notes.md", "diagram.svg"]

    @discardableResult
    private func sync<T>(_ body: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body()
    }

    /// Whether central holds the fixture delivery. For the check fixture, only
    /// from the SECOND check on, so the first one is genuinely empty.
    private var offersDelivery: Bool {
        switch mode {
        case .working, .result: return true
        case .check:            return sync { manualChecks } >= 2
        case .ready, .attention, .ask: return false
        }
    }

    func currentDevice() async throws -> InboxDeviceRow {
        InboxDeviceRow(id: Self.deviceID, isCurrent: true)
    }

    func enrol(_ request: InboxEnrolRequest) async throws -> InboxEnrolResult {
        InboxEnrolResult(inbox: InboxView(presence: .online, autoAccept: request.autoAccept,
                                          receiveDirReady: request.receiveDirReady,
                                          canReceive: true, key: registeredKey()),
                         protocolVersion: InboxProtocol.versions[0],
                         receiveCapability: InboxCapability.receiveV3,
                         keyAlgorithm: InboxProtocol.keyAlgorithm)
    }

    private func registeredKey() -> InboxKey? {
        let encoded = sync { publicKey }
        guard !encoded.isEmpty else { return nil }
        // nonlocalized: an acceptance fixture key id
        return InboxKey(id: "key_uitest", algorithm: InboxProtocol.keyAlgorithm,
                        publicKey: encoded, generation: 1, createdAt: 0,
                        supersededAt: 0, revokedAt: 0)
    }

    func registerKey(algorithm: String, publicKey key: String,
                     previousKeyID: String?) async throws -> InboxKey {
        sync { publicKey = key }
        // nonlocalized: an acceptance fixture key id
        return InboxKey(id: "key_uitest", algorithm: algorithm, publicKey: key,
                        generation: 1, createdAt: 0, supersededAt: 0, revokedAt: 0)
    }

    func listKeys() async throws -> [InboxKey] { registeredKey().map { [$0] } ?? [] }

    @discardableResult
    func heartbeat(receiveDirReady: Bool) async throws -> InboxHeartbeatResult {
        InboxHeartbeatResult(presence: .online)
    }

    func goOffline() async throws {}

    /// The two deliveries the ask fixture holds for an answer. Different sizes,
    /// so the rows can be told apart without a name.
    // nonlocalized: acceptance fixture identifiers, never displayed
    private static let askTasks = [
        InboxTask(id: "task_ask_one", sourceDeviceID: UITestInbox.senderDeviceID,
                  state: .attentionRequired,
                  ciphertextBytes: 1_024, expiresAt: 4_102_444_800),
        InboxTask(id: "task_ask_two", sourceDeviceID: UITestInbox.senderDeviceID,
                  state: .attentionRequired,
                  ciphertextBytes: 8_192, expiresAt: 4_102_444_800)
    ]

    func pending(limit: Int) async throws -> [InboxTask] {
        if mode == .ask {
            // Only the tasks still waiting for an answer. An accepted task would
            // be queued for a claim on central; this fixture holds no payload for
            // it, so it is not offered again rather than pretending to deliver.
            let answered = sync { askAnswers }
            return Self.askTasks.filter { answered[$0.id] == nil }
        }
        if mode == .check, await isManualCheck() {
            // Foreground pending probes remain real, but cannot consume a
            // scripted manual answer. Hold explicit checks so Checking is visible.
            try await Task.sleep(nanoseconds: 1_500_000_000)
        }
        guard offersDelivery, !sync({ delivered }) else { return [] }
        return [InboxTask(id: Self.taskID, sourceDeviceID: UITestInbox.senderDeviceID,
                          state: .queued)]
    }

    func claim(max: Int) async throws -> (deliveries: [InboxDelivery], leaseSeconds: Int) {
        guard offersDelivery, !sync({ delivered }) else {
            return (deliveries: [], leaseSeconds: 300)
        }
        guard let encoded = sync({ publicKey.isEmpty ? nil : publicKey }),
              let recipient = try? InboxKeyMaterial.decode(encoded,
                                                          expecting: InboxProtocol.publicKeyBytes)
        else { return (deliveries: [], leaseSeconds: 300) }

        // Built with the PRODUCTION encryptors from a fresh content key, sealed
        // to the key this device just published. Nothing here reproduces the
        // decryptor's own arithmetic, so a drift in the frame format, the
        // manifest serialization or the sealed box fails the fixture loudly
        // instead of quietly agreeing with itself.
        // Different sizes as well as different names, so a row that rendered the
        // right name beside the wrong size would still fail.
        let files = Self.fileNames.enumerated().map { index, _ in
            [UInt8](repeating: 0x52, count: 2_048 * (index + 1))
        }
        let contentKey = generateStoreKey()
        guard let manifest = try? InboxManifest.files(zip(Self.fileNames, files).map {
            (name: $0, size: $1.count)
        }),
              let encodedManifest = try? InboxManifest.encode(manifest),
              let sealed = sodium.box.seal(message: contentKey, recipientPublicKey: recipient)
        else { return (deliveries: [], leaseSeconds: 300) }
        let encManifest = seal(key: contentKey, seq: 0, plaintext: encodedManifest)
        let body = Data(encryptChunks(key: contentKey, files: files))
        sync { ciphertext = body }

        let task = InboxTask(id: Self.taskID, sourceDeviceID: UITestInbox.senderDeviceID,
                             storedFileID: "obj_uitest",  // nonlocalized: fixture id
                             state: .downloading, ciphertextBytes: Int64(body.count),
                             targetKeyID: "key_uitest")  // nonlocalized: fixture id
        let delivery = InboxDelivery(task: task,
                                     encManifest: Data(encManifest).base64EncodedString(),
                                     wrappedKey: InboxKeyMaterial.encode(sealed),
                                     claimToken: "claim_uitest")  // nonlocalized: fixture token
        return (deliveries: [delivery], leaseSeconds: 300)
    }

    func blob(taskID: String, claimToken: String, offset: Int64) async throws -> InboxBlobStream {
        let body = sync { ciphertext }
        if mode == .working {
            // Opened, never finished. The pass stays inside the download, which
            // is what makes `working` a state the suite can look at rather than
            // one it has to catch.
            let stream = BoundedDataStream()
            sync { heldStream = stream }
            return InboxBlobStream(status: 200, isPartial: false, chunks: stream)
        }
        let stream = BoundedDataStream()
        stream.yield(body)
        stream.finish()
        return InboxBlobStream(status: 200, isPartial: false, chunks: stream)
    }

    @discardableResult
    func report(taskID: String, claimToken: String, state: InboxTaskState,
                errorCode: InboxDeviceErrorCode, committed: Bool) async throws -> InboxTask {
        if state == .saved { sync { delivered = true } }
        return InboxTask(id: taskID, state: state, errorCode: .device(errorCode))
    }

    @discardableResult
    func accept(taskID: String, accept: Bool) async throws -> InboxTask {
        guard mode == .ask else {
            return InboxTask(id: taskID, state: accept ? .queued : .failedTerminal)
        }
        // Central's own rule: only a task still held for an answer can be
        // answered, once. Anything else is the same refusal it sends.
        let recorded = sync { () -> Bool in
            guard Self.askTasks.contains(where: { $0.id == taskID }),
                  askAnswers[taskID] == nil else { return false }
            askAnswers[taskID] = accept
            return true
        }
        // nonlocalized: central's wire error token
        guard recorded else { throw InboxError.api(status: 409, code: "invalid_transition") }
        return accept
            ? InboxTask(id: taskID, state: .queued)
            : InboxTask(id: taskID, state: .failedTerminal, errorCode: .device(.userDeclined))
    }

    func clearInbox() async throws {}
}
#endif
