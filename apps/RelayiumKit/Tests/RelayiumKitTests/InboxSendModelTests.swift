import Combine
import XCTest
@testable import RelayiumAppKit
@testable import RelayiumKit
@testable import RelayiumShareKit

/// The main app's half of a device send: which devices may be offered, when a
/// selection becomes a durable delivery, what the user is told while it runs,
/// and which recovery a stopped one may offer.
///
/// `InboxSendCoordinatorTests` owns the wire and the durable state machine. What
/// is asserted HERE is the layer above it, and every test is about one of three
/// properties, because those are the three ways this screen could lie:
///
///  1. **An upload is not a delivery.** No local phase may be rendered as an
///     arrival, and the only thing that can produce `saved` is central saying a
///     target device committed the files.
///  2. **The account owns its work.** A delivery started under one account may
///     not run, be described, or retire anything under another — and leaving an
///     account must not DESTROY its plans, because the idempotency key inside
///     one is the only thing able to converge an ambiguous create.
///  3. **A draft is retired only after a durable, account-bound job owns its
///     bytes.** Early is data loss; late is the same files offered as a second
///     send forever.
@MainActor
final class InboxSendModelTests: XCTestCase {
    private var root: URL!
    private var store: PendingUploadStore!
    private var keys: InMemoryStoredLinkKeyStore!
    private var drafts: SharedDraftStore!
    private var sender: FakeInboxSenderTransport!
    private var transport: StubTransport!

    private let deviceID = "DEVICE0123456789"
    private let otherDeviceID = "DEVICE9876543210"
    private let currentDeviceID = "DEVICEcurrent999"
    private let keyID = "KEY0123456789abcd"
    private let taskID = "TASK0123456789ab"

    private var devicePublicKey = ""

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("p3a-model-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = PendingUploadStore(root: root.appendingPathComponent("PendingUploads")).protectedDeviceStore()
        keys = InMemoryStoredLinkKeyStore()
        drafts = SharedDraftStore(root: root.appendingPathComponent("SharedDrafts"))
        sender = FakeInboxSenderTransport()
        transport = StubTransport()
        transport.finalizeResult = UploadResult(id: "STORED0123456789", expiresAt: 4242)
        devicePublicKey = InboxKeyMaterial.encode(try InboxKeyMaterial.generateKeyPair().publicKey)
        sender.deviceRows = [row(), currentRow()]
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - fixtures

    private func row(id: String? = nil, name: String = "Studio", kind: String = "mac",
                     autoAccept: InboxAutoAccept = .auto, revoked: Bool = false,
                     canReceive: Bool = true, presence: InboxPresence = .online,
                     receiveDirReady: Bool = true, registeredAt: Int64 = 10,
                     capability: String = InboxCapability.receiveV3,
                     presentsText: Bool = true,
                     isCurrent: Bool = false) -> InboxDeviceRow {
        let key = InboxKey(id: keyID, algorithm: InboxProtocol.keyAlgorithm,
                           publicKey: devicePublicKey, generation: 4, createdAt: 10)
        return InboxDeviceRow(id: id ?? deviceID, name: name, kind: kind, isCurrent: isCurrent,
                              inbox: InboxView(presence: presence, lastHeartbeatAt: 10,
                                               presenceExpiresAt: 100,
                                               heartbeatIntervalSeconds: 30, protocolVersion: 3,
                                               capabilities: InboxProtocol
                                                   .announcedCapabilities(presentingText: presentsText),
                                               receiveCapability: capability,
                                               autoAccept: autoAccept,
                                               receiveDirReady: receiveDirReady,
                                               revoked: revoked, canReceive: canReceive,
                                               registeredAt: registeredAt, key: key))
    }

    /// This very device, which the picker must never offer.
    private func currentRow() -> InboxDeviceRow {
        row(id: currentDeviceID, name: "This iPhone", kind: "app", isCurrent: true)
    }

    /// A row with no Device Inbox at all — a browser, or a build predating P1A.
    private func bareRow(id: String) -> InboxDeviceRow {
        InboxDeviceRow(id: id, name: "Browser", kind: "app", isCurrent: false, inbox: nil)
    }

    private func task(id: String? = nil, state: InboxTaskState = .queued,
                      idempotencyKey: String) -> InboxTask {
        InboxTask(id: id ?? taskID, targetDeviceID: deviceID, idempotencyKey: idempotencyKey,
                  storedFileID: "STORED0123456789", state: state, ciphertextBytes: 64,
                  targetKeyID: keyID, targetKeyGeneration: 4, expiresAt: 86_500)
    }

    /// Sleeps not at all, so a poll loop runs at the speed of the test.
    private final class NoSleep: InboxSleeping, @unchecked Sendable {
        func sleep(_ seconds: TimeInterval) async {}
        func wake() {}
    }

    /// When set, the model is built from THIS support — the production shape,
    /// a SHARED store whose protected sibling the model must derive.
    private var supportOverride: PendingUploadSupport?

    private func makeModel(pendingKeys: StoredLinkKeyStore? = nil) -> InboxSendModel {
        InboxSendModel(
            pending: supportOverride
                ?? PendingUploadSupport(store: store, keys: pendingKeys ?? keys, drafts: drafts),
            uploader: CloudUploader(transport: transport),
            makeSender: { [sender] _ in sender! },
            sleeper: NoSleep(),
            pollSeconds: 0)
    }

    private func ready(_ id: String = "acct-1") -> SessionState {
        .ready(user: NativeUser(id: id, email: "\(id)@b.co", displayName: id,
                                hasPassword: true, emailVerified: true,
                                linkedMethods: ["password"], onlyOwnNodes: false,
                                planId: "pro", subscriptionStatus: "active",
                                subscriptionEnd: 0, hasBilling: true,
                                scheduledPlanId: "", scheduledCycle: "",
                                billingCycle: "monthly"),
               usage: UsageResponse(period: "202608", resetsAt: 0,
                                    traffic: Meter(used: 0, cap: 0),
                                    storage: Meter(used: 0, cap: 0),
                                    plan: PlanInfo(id: "pro", name: "Pro", storageBytes: 0,
                                                   trafficBytes: 0, retentionSecs: 86_400,
                                                   priceMonthly: 0, priceYearly: 0, isTop: false,
                                                   subscriptionStatus: "active", subscriptionEnd: 0,
                                                   billingCycle: "monthly", scheduledPlanId: "",
                                                   scheduledPlanName: "", scheduledCycle: "")))
    }

    private func selection(_ name: String = "a.txt") throws -> [SelectedFile] {
        let url = root.appendingPathComponent("origin-\(UUID().uuidString).txt")
        try Data("hello device inbox".utf8).write(to: url)
        return [SelectedFile(url: url, relativePath: name, byteCount: 18)]
    }

    private func waitUntil(_ what: String = "", timeout: Int = 600,
                           _ condition: @MainActor () -> Bool,
                           file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<timeout {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("timed out waiting for \(what)", file: file, line: line)
    }

    /// A model already signed in with its device list read.
    private func signedIn(_ id: String = "acct-1",
                          pendingKeys: StoredLinkKeyStore? = nil)
        async -> (InboxSendModel, CurrentValueSubject<SessionState, Never>) {
        let session = CurrentValueSubject<SessionState, Never>(ready(id))
        let model = makeModel(pendingKeys: pendingKeys)
        model.observe(session)
        model.refreshTargets(token: "bearer-\(id)")
        await waitUntil("the device list") { model.directory == .loaded }
        return (model, session)
    }

    private final class PausedSaves: StoredLinkKeyStore, @unchecked Sendable {
        private let lock = NSLock()
        private var pending = [CheckedContinuation<Void, Never>]()
        var count: Int { lock.withLock { pending.count } }
        func save(id: String, keyB64url: String) async throws {
            await withCheckedContinuation { waiter in lock.withLock { pending.append(waiter) } }
            throw CancellationError()
        }
        func release() { lock.withLock { pending.isEmpty ? nil : pending.removeFirst() }?.resume() }
        func key(for id: String) async throws -> String? { nil }
        func remove(id: String) async throws {}
    }

    func testBackgroundTimeStillAppliesToAHiddenSend() async throws {
        let held = PausedSaves()
        let (model, session) = await signedIn(pendingKeys: held)
        model.isSentHistoryDeleted = { _, _ in true }
        model.selectTarget(deviceID)
        model.send(files: try selection(), sourceDraftId: nil, token: "one")
        await waitUntil("paused save") { held.count == 1 }
        XCTAssertTrue(model.items.isEmpty)
        XCTAssertTrue(model.hasRunningDelivery)
        session.send(ready("acct-2"))
        XCTAssertFalse(model.hasRunningDelivery)
        held.release()
        await waitUntil("old plan removed") { self.store.deviceSendPlans(for: "acct-1").isEmpty }
    }

    func testCancelledPreparationCannotClearNewAccountSlot() async throws {
        let held = PausedSaves()
        let (model, session) = await signedIn(pendingKeys: held)
        model.selectTarget(deviceID)
        model.send(files: try selection(), sourceDraftId: nil, token: "one")
        await waitUntil("first paused save") { held.count == 1 }
        session.send(ready("acct-2"))
        model.refreshTargets(token: "two")
        await waitUntil("second list") { model.directory == .loaded }
        model.selectTarget(deviceID)
        model.sendText("hello", token: "two")
        await waitUntil("second paused save") { held.count == 2 }
        held.release()
        await waitUntil("old plan removed") { self.store.deviceSendPlans(for: "acct-1").isEmpty }
        XCTAssertEqual(model.items.first?.activity, .preparing)
        model.sendText("another", token: "two")
        XCTAssertEqual(model.refusal, .alreadySending)
        held.release()
        await waitUntil("second save released") { model.items.isEmpty }
    }

    // MARK: - the target list

    /// Every device that may be OFFERED, blocked ones included — and never this
    /// one.
    ///
    /// Blocked rows staying is the whole point of a truthful list: a device whose
    /// owner turned receiving off is the device the user is looking for, and
    /// dropping it turns a two-second fix into "Relayium cannot see my Mac".
    func testTheListKeepsBlockedDevicesAndExcludesThisOne() async throws {
        sender.deviceRows = [row(), currentRow(),
                             row(id: otherDeviceID, name: "Desk", autoAccept: .off),
                             bareRow(id: "DEVICEbrowser999")]
        let (model, _) = await signedIn()

        XCTAssertEqual(model.candidates.map(\.id),
                       [deviceID, otherDeviceID, "DEVICEbrowser999"],
                       "the current device must not be offered as a target")
        XCTAssertEqual(model.candidates.map(\.isSendable), [true, false, false])
        XCTAssertEqual(model.candidates.first { $0.id == otherDeviceID }?.availability.block,
                       .receiveOff)
        XCTAssertEqual(model.candidates.first { $0.id == "DEVICEbrowser999" }?.availability.block,
                       .notEnrolled)
        XCTAssertEqual(model.devices.map(\.id),
                       [deviceID, currentDeviceID, otherDeviceID, "DEVICEbrowser999"],
                       "management must retain the current and non-receiving rows")
    }

    func testRenameUsesTheStableRowIDAndRefreshesTheDirectory() async throws {
        let (model, _) = await signedIn()
        model.renameDevice(id: deviceID, name: "  Renamed Studio  ", token: "bearer")

        await waitUntil("the renamed directory") {
            model.devices.first(where: { $0.id == self.deviceID })?.name == "Renamed Studio"
        }
        XCTAssertTrue(sender.calls.contains(.rename(device: deviceID, name: "Renamed Studio")))
        XCTAssertNil(model.renameFailureDeviceID)
        XCTAssertFalse(model.renamingDeviceIDs.contains(deviceID))
    }

    func testRejectedRenameLeavesTheLastTrustworthyNameInPlace() async throws {
        let (model, _) = await signedIn()
        sender.renameError = InboxError.api(status: 400, code: "invalid_name")
        model.renameDevice(id: deviceID, name: "Rejected", token: "bearer")

        await waitUntil("the rename refusal") { model.renameFailureDeviceID == self.deviceID }
        XCTAssertEqual(model.devices.first(where: { $0.id == deviceID })?.name, "Studio")
    }

    /// A rejected credential and an unreachable server are different facts with
    /// different remedies, so they never collapse into an empty list.
    func testARejectedCredentialAndAnUnreachableServerStaySeparate() async throws {
        let session = CurrentValueSubject<SessionState, Never>(ready())
        let model = makeModel()
        model.observe(session)

        sender.devicesError = InboxError.api(status: 401, code: "")
        model.refreshTargets(token: "bearer")
        await waitUntil("the unauthorized answer") { model.directory != .loading }
        XCTAssertEqual(model.directory, .unavailable(.notAuthorized))

        sender.devicesError = InboxError.network
        model.refreshTargets(token: "bearer")
        await waitUntil("the unreachable answer") { model.directory != .loading }
        XCTAssertEqual(model.directory, .unavailable(.unreachable))

        // An empty bearer never leaves this device, and it is reported as the
        // account problem it is rather than as a network failure.
        model.refreshTargets(token: "")
        XCTAssertEqual(model.directory, .unavailable(.notAuthorized))
        XCTAssertEqual(model.candidates, [], "no list may be claimed from a refused read")
    }

    /// A blocked device can never become the selection, and one that becomes
    /// blocked stops being it.
    ///
    /// A selection the Send button then refuses is a dead end the user has to
    /// discover by pressing it.
    func testABlockedDeviceCanNeitherBeChosenNorRemainChosen() async throws {
        let (model, _) = await signedIn()
        model.selectTarget(deviceID)
        XCTAssertEqual(model.selectedTargetID, deviceID)

        // Receiving is switched off over there, and the list is re-read.
        sender.deviceRows = [row(autoAccept: .off), currentRow()]
        model.refreshTargets(token: "bearer")
        await waitUntil("the second read") { model.candidates.first?.isSendable == false }
        XCTAssertNil(model.selectedTargetID,
                     "a device that stopped being sendable must stop being the target")

        model.selectTarget(deviceID)
        XCTAssertNil(model.selectedTargetID, "a blocked row must not become the selection")
    }

    #if os(macOS)
    func testSerialForwardUsesTheConfirmedDeviceAndNeverStagesForAnOldLibrary() async throws {
        let (model, session) = await signedIn()
        model.focusPeer("old-conversation", entryID: "previous")
        let revision = model.focusRevision
        let library = model.library
        let text = model.composition(for: deviceID)
        text.message = "preserve this"
        sender.createOutcomes = ["a", "b"].map {
            .success(InboxTaskCreation(task: task(idempotencyKey: $0), created: true))
        }
        sender.taskResults = ["a", "b"].map { .success(task(state: .saved, idempotencyKey: $0)) }
        let first = await model.forwardOne(.message("one"), to: deviceID, token: "bearer", in: library)
        XCTAssertEqual(first, .submitted)
        XCTAssertEqual(sender.creates.count, 1)
        // StubTransport models one upload ID and one remote byte buffer.
        // A second session starts at zero, independent of the previous job.
        transport.committed.removeAll()
        let second = await model.forwardOne(.files(try selection()), to: deviceID, token: "bearer", in: library)
        XCTAssertEqual(second, .submitted)
        XCTAssertEqual(sender.creates.count, 2)
        XCTAssertEqual(text.message, "preserve this")
        XCTAssertEqual(model.focusRevision, revision)
        XCTAssertEqual(model.focusedPeerID, "old-conversation")
        let removed = await model.forwardOne(.message("x"), to: "removed", token: "bearer", in: library)
        XCTAssertEqual(removed, .refused)
        session.send(ready("acct-2"))
        let stale = await model.forwardOne(.message("x"), to: deviceID, token: "bearer", in: library)
        XCTAssertEqual(stale, .refused)
        XCTAssertEqual(sender.creates.count, 2)
    }
    #endif

    func testForwardUsesOnlyTheConfirmedRecipientWithoutStealingConversationFocus() async throws {
        let (model, _) = await signedIn()
        model.focusPeer("history", entryID: "old")
        let revision = model.focusRevision
        sender.createOutcomes = [.success(InboxTaskCreation(task: task(idempotencyKey: "recorded"), created: true))]
        sender.taskResults = [.success(task(state: .saved, idempotencyKey: "recorded"))]
        model.sendText("hello", token: "bearer", forwardingTo: deviceID, onStaged: {})
        await waitUntil("forwarded") { model.items.first?.activity.isSavedOnTarget == true }
        XCTAssertEqual(model.items.first?.targetDeviceID, deviceID)
        XCTAssertEqual(model.focusedPeerID, "history")
        XCTAssertEqual(model.focusedEntryID, "old")
        XCTAssertEqual(model.focusRevision, revision)
        XCTAssertEqual(sender.creates.count, 1)
    }

    func testForwardRefusesAStaleDestinationWithoutFallingBackToTheOpenConversation() async throws {
        sender.deviceRows = [row(), row(id: "filesOnly", presentsText: false), currentRow()]
        let (model, _) = await signedIn()
        model.focusPeer(deviceID)
        model.sendText("hello", token: "bearer", forwardingTo: "filesOnly", onStaged: {})
        XCTAssertEqual(model.refusal, .textUnsupported)
        model.send(files: try selection(), sourceDraftId: nil, token: "bearer", forwardingTo: "removed")
        XCTAssertEqual(model.refusal, .noTargetChosen)
        XCTAssertEqual(model.selectedTargetID, deviceID)
        XCTAssertTrue(model.items.isEmpty)
        XCTAssertTrue(transport.purposes.isEmpty)
    }

    func testPasteFilesAreBoundToThePeerAndTheProviderLifetimeEndsOnClear() throws {
        let composer = InboxComposerModel(enforcesReadyAccount: false)
        composer.stage(for: deviceID)
        weak var provider: NSObject?
        do {
            let source = NSObject()
            provider = source
            composer.chooseFiles(.success(try selection().map(\.url)), retaining: source)
        }
        let revision = composer.selectionRevision
        XCTAssertNotNil(provider)
        XCTAssertNotNil(composer.batch(for: deviceID))
        XCTAssertNil(composer.batch(for: "another"))
        composer.stage(for: "another")
        XCTAssertTrue(composer.files.isEmpty)
        XCTAssertNil(provider)
        XCTAssertNotEqual(revision, composer.selectionRevision)
    }

    // MARK: - one send, all the way to a task

    /// The happy path, and the four claims it is allowed to make in order.
    func testASendBecomesADurableJobAndThenExactlyOneTrackedTask() async throws {
        let (model, _) = await signedIn()
        model.selectTarget(deviceID)
        var committed: [(String, String?)] = []
        model.onSelectionCommitted = { committed.append(($0, $1)) }

        // Scripted BEFORE the send, because the send is faster than this test:
        // the fake answers an unscripted create with a network error, which the
        // coordinator correctly treats as ambiguous and retries.
        sender.createOutcomes = [
            .success(InboxTaskCreation(task: task(idempotencyKey: "recorded"), created: true)),
        ]
        sender.taskResults = [.success(task(state: .saved, idempotencyKey: "recorded"))]

        model.send(files: try selection(), sourceDraftId: nil, token: "bearer")
        await waitUntil("the arrival") { model.items.first?.activity.isSavedOnTarget == true }

        XCTAssertEqual(transport.purposes, [.deviceTask],
                       "the ciphertext must be uploaded under the delivery purpose")
        XCTAssertEqual(sender.creates.count, 1, "exactly one delivery per send")
        let sent = try XCTUnwrap(sender.createdIdempotencyKeys.first)
        XCTAssertTrue(InboxIdempotencyKey.isValid(sent),
                      "the create must carry a key central will accept")

        // The commit was announced once, the moment the plan and its content key
        // became durable — before the upload, let alone before any task existed.
        XCTAssertEqual(committed.count, 1)
        XCTAssertEqual(committed.first?.0, "acct-1")
        XCTAssertNil(committed.first?.1)

        XCTAssertEqual(model.items.count, 1)
        XCTAssertEqual(model.items.first?.taskID, taskID)
        XCTAssertFalse(model.items.first?.isRecoverable ?? true,
                       "a delivered job's plan is released, so Retry may not be offered")
        XCTAssertEqual(InboxSendActions.offered(for: try XCTUnwrap(model.items.first)), [.dismiss])
        XCTAssertEqual(store.deviceSendPlans(for: "acct-1"), [],
                       "the staged plaintext must not outlive a delivered send")
    }

    /// What the durable plan actually says, read while it is still on disk.
    ///
    /// Driven through the one definitive refusal that releases NOTHING — a
    /// rejected credential — so every field is inspectable after the attempt
    /// has finished, and the "unauthorized keeps everything" rule is asserted at
    /// this layer rather than assumed from the coordinator's.
    func testTheDurablePlanIsADeviceTaskCarryingTheExactRequestIdentity() async throws {
        let (model, _) = await signedIn()
        model.selectTarget(deviceID)
        sender.createOutcomes = [.failure(InboxError.api(status: 401, code: ""))]

        model.send(files: try selection(), sourceDraftId: nil, token: "bearer")
        await waitUntil("the rejected credential") {
            model.items.first?.activity == .stopped(.notAuthorized)
        }

        let minted = try XCTUnwrap(store.deviceSendPlans(for: "acct-1").first)
        XCTAssertEqual(minted.effectivePurpose, .deviceTask,
                       "a delivery must never be staged as a public share")
        XCTAssertEqual(minted.ttl, UploadPurpose.deviceTaskTTLSeconds,
                       "the PRD fixes a delivery's TTL at 24 hours")
        XCTAssertFalse(minted.burnAfterRead, "a delivery may never burn after read")
        XCTAssertEqual(minted.targetDeviceId, deviceID)
        XCTAssertEqual(minted.targetKeyId, keyID)
        XCTAssertEqual(minted.targetKeyGeneration, 4)
        XCTAssertEqual(minted.createIdempotencyKey, sender.createdIdempotencyKeys.first,
                       "the key on the wire is the one persisted before any network work")
        XCTAssertNotNil(minted.targetWrappedKey,
                        "the randomized sealed box must be durable before the create")
        XCTAssertNil(minted.deviceTaskId, "no task was created")
        let key = try await keys.key(for: minted.jobId)
        XCTAssertNotNil(key)
        XCTAssertEqual(InboxSendActions.offered(for: try XCTUnwrap(model.items.first)),
                       [.retry, .discard])
    }

    /// **An upload is not a delivery.** No local phase may reach `saved`.
    func testNoLocalPhaseIsEverRenderedAsAnArrival() {
        let local: [InboxSendActivity] = [
            .staged, .preparing, .uploading(sent: 10, total: 10), .creating, .unknown,
            .stopped(.uploadFailed), .stopped(.unknownOutcome),
        ]
        for activity in local {
            XCTAssertFalse(activity.isSavedOnTarget, "\(activity) claims an arrival")
        }
        for state in InboxTaskState.allCases {
            XCTAssertEqual(InboxSendActivity.tracking(state).isSavedOnTarget, state == .saved,
                           "only central's own saved may be an arrival")
        }
    }

    func testALostContentKeyOffersDiscardButNeverAnImpossibleRetry() {
        let item = InboxSendItem(
            id: "job", fileCount: 1, byteCount: 18,
            targetDeviceID: "target", targetName: "Mac",
            activity: .stopped(.contentKeyMissing), taskID: nil,
            savedAt: 0, expiresAt: 0, isRecoverable: true)

        XCTAssertEqual(InboxSendActions.offered(for: item), [.discard],
                       "a missing content key cannot be reconstructed by retrying")
    }

    // MARK: - the draft, and when it may be retired

    /// The draft is retired only once the durable job owns its bytes.
    func testTheDraftIsRetiredExactlyWhenTheJobBecomesDurable() async throws {
        let plan = try stageDraft()
        let session = CurrentValueSubject<SessionState, Never>(ready())
        let upload = makeUploadModel()
        let selectionModel = makeSelectionModel(upload: upload, session: session)
        await upload.recoveryTask?.value
        selectionModel.refreshSharedDrafts()
        await waitUntil("the waiting draft") { !selectionModel.sharedDrafts.isEmpty }
        selectionModel.useSharedDraft(plan.id)
        XCTAssertEqual(selectionModel.adoptedDraft?.id, plan.id)

        let (model, _) = await signedIn()
        model.selectTarget(deviceID)
        model.onSelectionCommitted = { [weak selectionModel] account, draft in
            selectionModel?.deviceSendCommitted(accountId: account, sourceDraftId: draft)
        }

        XCTAssertEqual(drafts.drafts().map(\.id), [plan.id],
                       "adoption alone must never remove the user's only copy")

        model.send(files: selectionModel.selectedFiles, sourceDraftId: plan.id, token: "bearer")
        // Preparing the plan is the durable-ownership boundary, but the model
        // publishes it and invokes the selection callback immediately after the
        // write. Waiting for the write alone races those two synchronous steps
        // under a loaded runner and then tests an intermediate state the API
        // never promises to expose as completion.
        await waitUntil("the durable ownership handoff") {
            !self.store.deviceSendPlans(for: "acct-1").isEmpty
                && self.drafts.drafts().isEmpty
                && selectionModel.adoptedDraft == nil
                && upload.state == .idle
        }

        let minted = try XCTUnwrap(store.deviceSendPlans(for: "acct-1").first)
        XCTAssertEqual(minted.sourceDraftId, plan.id,
                       "the durable job must record where its bytes came from")
        XCTAssertEqual(drafts.drafts(), [],
                       "the draft is retired once, and only once a durable job owns it")
        XCTAssertNil(selectionModel.adoptedDraft)
        XCTAssertEqual(upload.state, .idle,
                       "the selection describes bytes a durable job has taken over")
    }

    /// **Adversarial: nothing is retired before durable ownership.**
    ///
    /// The content key cannot be filed, so no target could ever open what was
    /// staged. The job is destroyed — and the draft, which in exactly this
    /// failure is the user's only other copy, is not.
    func testAKeyStorageFailureRetiresNoDraftAndLeavesNoJob() async throws {
        let plan = try stageDraft()
        let session = CurrentValueSubject<SessionState, Never>(ready())
        let upload = makeUploadModel()
        let selectionModel = makeSelectionModel(upload: upload, session: session)
        await upload.recoveryTask?.value
        selectionModel.refreshSharedDrafts()
        await waitUntil("the waiting draft") { !selectionModel.sharedDrafts.isEmpty }
        selectionModel.useSharedDraft(plan.id)

        let (model, _) = await signedIn(pendingKeys: UnsavableKeyStore())
        model.selectTarget(deviceID)
        var committed = 0
        model.onSelectionCommitted = { _, _ in committed += 1 }

        model.send(files: selectionModel.selectedFiles, sourceDraftId: plan.id, token: "bearer")
        await waitUntil("the refusal") { model.refusal != nil }

        XCTAssertEqual(model.refusal, .keyStorageFailed)
        XCTAssertEqual(committed, 0, "nothing may be announced as durable")
        XCTAssertEqual(drafts.drafts().map(\.id), [plan.id],
                       "the user's only other copy must survive a failed send")
        XCTAssertEqual(store.deviceSendPlans(for: "acct-1"), [],
                       "a job whose key could not be filed must not be left pretending")
        XCTAssertEqual(sender.creates, [], "nothing may leave this device")
        XCTAssertEqual(model.items, [], "and the placeholder card goes with it")
    }

    /// **Adversarial: a failed cleanup is reported, and does not resurrect the
    /// draft as a second send.**
    ///
    /// `SharedDraftStore.retire` writes its tombstone before it removes bytes,
    /// so a removal that fails leaves a copy taking up space rather than a draft
    /// that comes back around. What the user is owed is being told.
    func testAFailedDraftRemovalIsReportedAndNeverOffersTheFilesAgain() async throws {
        let plan = try stageDraft()
        let session = CurrentValueSubject<SessionState, Never>(ready())
        let upload = makeUploadModel()
        let selectionModel = makeSelectionModel(upload: upload, session: session)
        await upload.recoveryTask?.value
        selectionModel.refreshSharedDrafts()
        await waitUntil("the waiting draft") { !selectionModel.sharedDrafts.isEmpty }
        selectionModel.useSharedDraft(plan.id)

        // The physical removal fails and the logical one does not, which is the
        // exact split `SharedDraftStore.retire` is built around: the draft's own
        // directory is made unwritable, so `removeItem` cannot delete what is
        // inside it, while the tombstone beside it is still written.
        let draftDirectory = drafts.draftURL(id: plan.id)
        try FileManager.default.setAttributes([.posixPermissions: 0o555],
                                              ofItemAtPath: draftDirectory.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755],
                                                   ofItemAtPath: draftDirectory.path)
        }

        selectionModel.deviceSendCommitted(accountId: "acct-1", sourceDraftId: plan.id)

        XCTAssertEqual(selectionModel.selectionError, L10n.t(.uploadCleanupFailed),
                       "a cleanup this device could not finish must be said out loud")
        XCTAssertNil(selectionModel.adoptedDraft,
                     "the durable job owns those bytes whether or not the copy could be removed")
        await waitUntil("the re-read inbox") { selectionModel.sharedDrafts.isEmpty }
        XCTAssertEqual(selectionModel.sharedDrafts, [],
                       "a draft a durable job has taken over may never be offered again")
    }

    func testDeviceDraftDoesNotConsumeAnotherSelectionOrCrossAnAccount() async throws {
        let first = try stageDraft(named: "first.txt")
        let second = try stageDraft(named: "second.txt")
        let session = CurrentValueSubject<SessionState, Never>(ready("acct-1"))
        let upload = makeUploadModel()
        let selection = makeSelectionModel(upload: upload, session: session)
        await upload.recoveryTask?.value
        selection.refreshSharedDrafts()
        await waitUntil("two drafts") { selection.sharedDrafts.count == 2 }
        let summary = try XCTUnwrap(selection.sharedDrafts.first { $0.id == first.id })
        XCTAssertNil(selection.deviceFiles(for: summary, accountID: "other"))
        XCTAssertEqual(selection.deviceFiles(for: summary, accountID: "acct-1")?.count, 1)
        selection.preparingSharedDraft(first.id)
        XCTAssertNil(selection.deviceFiles(for: summary, accountID: "acct-1"))
        selection.useSharedDraft(second.id)
        selection.deviceSendCommitted(accountId: "acct-1", sourceDraftId: nil)
        XCTAssertEqual(selection.adoptedDraft?.id, second.id)
        selection.deviceSendCommitted(accountId: "acct-1", sourceDraftId: first.id)
        selection.preparingSharedDraft(nil)
        XCTAssertEqual(selection.adoptedDraft?.id, second.id)
        XCTAssertEqual(selection.selectedFiles.count, 1)
        XCTAssertNil(selection.deviceFiles(for: summary, accountID: "acct-1"))
        XCTAssertEqual(drafts.drafts().map(\.id), [second.id])
    }

    /// A report from an account that has since left retires nothing.
    func testACommitReportForAnotherAccountRetiresNothing() async throws {
        let plan = try stageDraft()
        let session = CurrentValueSubject<SessionState, Never>(ready("acct-1"))
        let upload = makeUploadModel()
        let selectionModel = makeSelectionModel(upload: upload, session: session)
        await upload.recoveryTask?.value
        selectionModel.refreshSharedDrafts()
        await waitUntil("the waiting draft") { !selectionModel.sharedDrafts.isEmpty }

        selectionModel.deviceSendCommitted(accountId: "acct-2", sourceDraftId: plan.id)

        XCTAssertEqual(drafts.drafts().map(\.id), [plan.id],
                       "a job belonging to another account may not delete this one's files")
        XCTAssertNil(selectionModel.selectionError)
    }

    // MARK: - adversarial: the account leaves

    /// **Adversarial: an account switch during a send.**
    ///
    /// The work stops and the screen stops describing it SYNCHRONOUSLY — a
    /// delivery on screen for one runloop turn is a delivery the next account
    /// can see. And nothing durable is destroyed: the plan carries the
    /// idempotency key that is the only thing able to converge an ambiguous
    /// create, and it stays on disk scoped to the account that made it.
    func testAnAccountSwitchStopsAndHidesTheWorkWithoutDestroyingIt() async throws {
        let (model, session) = await signedIn("acct-1")
        model.selectTarget(deviceID)
        model.send(files: try selection(), sourceDraftId: nil, token: "bearer-1")
        await waitUntil("a durable plan") { model.items.first?.isRecoverable == true }
        let minted = try XCTUnwrap(store.deviceSendPlans(for: "acct-1").first)

        session.send(ready("acct-2"))

        // Synchronously, with no await in between.
        XCTAssertEqual(model.items, [], "the previous account's delivery is still on screen")
        XCTAssertEqual(model.candidates, [])
        XCTAssertNil(model.selectedTargetID)
        XCTAssertEqual(model.directory, .idle)

        XCTAssertEqual(store.deviceSendPlans(for: "acct-1").map(\.jobId), [minted.jobId],
                       "leaving an account must not destroy the key that converges its retry")
        XCTAssertEqual(store.deviceSendPlans(for: "acct-2"), [],
                       "and the next account may not see it")
        let key = try await keys.key(for: minted.jobId)
        XCTAssertNotNil(key, "the content key belongs to the plan, not to the session")
    }

    /// A sign-out is the same rule, and the outstanding list empties with it.
    func testASignOutStopsDescribingTheAccountsDeliveries() async throws {
        // Hold the coordinator on the protected-store read. This is the exact
        // suspension at which the hosted runner exposed the race: sign-out
        // cancels the owner, then the read returns and the old task must not use
        // its old bearer for even one device or create request.
        let pendingKeys = SuspendingReadKeyStore()
        let (model, session) = await signedIn("acct-1", pendingKeys: pendingKeys)
        model.selectTarget(deviceID)
        model.send(files: try selection(), sourceDraftId: nil, token: "bearer-1")
        await waitUntil("the suspended protected-store read") {
            model.items.first?.isRecoverable == true && pendingKeys.readStarted
        }

        session.send(.loggedOut)
        XCTAssertEqual(model.items, [])
        XCTAssertEqual(model.candidates, [])
        XCTAssertEqual(store.deviceSendPlans(for: "acct-1").count, 1,
                       "signing out is not a reason to delete the user's staged files")

        let afterSignOut = sender.calls.count
        pendingKeys.releaseRead()
        await waitUntil("the cancelled read returning") { pendingKeys.readReturned }
        // Let the cancelled continuation reach the coordinator and the model's
        // cancellation handler. No network fake has a suspension of its own, so
        // any stale request would be recorded before this yield completes.
        await Task.yield()

        // Signing back in OFFERS the plan again, from disk, with no network.
        session.send(ready("acct-1"))
        await waitUntil("the recovered offer") { !model.items.isEmpty }
        XCTAssertEqual(model.items.count, 1)
        XCTAssertTrue(model.items.first?.isRecoverable ?? false)
        XCTAssertEqual(model.items.first?.activity, .staged,
                       "a recovered plan has delivered nothing and must not claim to have")
        // A recovered card offers Send, which is a first send of files chosen in
        // a session the user does not remember. It must say which files.
        XCTAssertEqual(model.items.first?.files, [FileMeta(name: "a.txt", size: 18)],
                       "a recovered delivery must name what it holds before offering Send")
        XCTAssertNil(model.items.first?.targetName,
                     "a recovered plan records the device id, and a name is central's to change")
        XCTAssertEqual(sender.calls.count, afterSignOut,
                       "a cancelled old-account task or recovery touched the network")
    }

    // MARK: - adversarial: relaunch, ambiguity, staleness, cancellation

    /// **Adversarial: an ambiguous create, then a relaunch.**
    ///
    /// The first attempt's answer is lost, so nothing is released and the card
    /// says so. A second model over the same store — which is what a relaunch
    /// IS — recovers the plan, retries under the SAME idempotency key, and
    /// converges on one task instead of queueing a second delivery.
    func testAnAmbiguousCreateSurvivesRelaunchAndConvergesOnOneTask() async throws {
        let (first, _) = await signedIn()
        first.selectTarget(deviceID)
        sender.createOutcomes = [.failure(InboxError.network)]
        sender.tasksError = InboxError.network

        first.send(files: try selection(), sourceDraftId: nil, token: "bearer")
        await waitUntil("the ambiguous outcome") {
            if case .stopped(.unknownOutcome) = first.items.first?.activity { return true }
            return false
        }
        let held = try XCTUnwrap(store.deviceSendPlans(for: "acct-1").first)
        let idempotency = try XCTUnwrap(held.createIdempotencyKey)
        XCTAssertNotNil(held.targetWrappedKey,
                        "the randomized sealed box must be durable before any create")
        let item = try XCTUnwrap(first.items.first)
        XCTAssertEqual(InboxSendActions.offered(for: item), [.retry, .discard])
        XCTAssertTrue(InboxSendActions.warnsDeliveryMayStillArrive(.discard, for: item),
                      "discarding an unknown outcome has to warn that it may still arrive")

        // The relaunch: a brand-new model over the same durable state.
        let second = makeModel()
        let session = CurrentValueSubject<SessionState, Never>(ready())
        second.observe(session)
        await waitUntil("the recovered plan") { !second.items.isEmpty }
        XCTAssertEqual(second.items.first?.id, held.jobId)
        XCTAssertEqual(second.items.first?.activity, .staged)

        sender.tasksError = nil
        sender.createOutcomes = [
            .success(InboxTaskCreation(task: task(idempotencyKey: idempotency), created: true)),
        ]
        sender.taskResults = [.success(task(state: .queued, idempotencyKey: idempotency))]
        second.act(.retry, on: held.jobId, token: "bearer")
        await waitUntil("the converged task") { second.items.first?.taskID != nil }

        // Four creates: the first attempt spends its whole ambiguous budget
        // before asking central what exists, and the retry adds one. What
        // matters is not how many, but that every one of them is the SAME
        // request — a fresh key or a fresh box would be a second delivery of
        // bytes the user asked to send once.
        XCTAssertEqual(sender.createdIdempotencyKeys.count,
                       InboxSendCoordinator.ambiguousCreateAttempts + 1)
        XCTAssertEqual(Set(sender.createdIdempotencyKeys), [idempotency],
                       "a retry must carry the key the first attempt minted")
        XCTAssertEqual(Set(sender.createdWrappedKeys).count, 1,
                       "and the exact randomized box, or central sees a different request")
        XCTAssertEqual(transport.initCount, 1,
                       "the ciphertext is already up; a retry must not send it again")
        XCTAssertEqual(second.items.first?.taskID, taskID)
    }

    /// **Adversarial: the target stops being a legal destination.**
    ///
    /// The picker's own list can be minutes old, so the authority is central,
    /// asked before a byte of ciphertext moves. The refusal keeps its own name
    /// all the way to the card, no encrypted upload is spent on it, and — the
    /// part that costs the user their files if it is wrong — the staged copy
    /// survives, so the remedy the sentence names ("switch it on there first")
    /// leads to a Retry that has something to retry.
    func testATargetThatTurnedReceivingOffIsRefusedByNameWithoutSpendingAnUpload() async throws {
        let (model, _) = await signedIn()
        model.selectTarget(deviceID)
        // Receiving is switched off over there between the list and the tap.
        sender.deviceRows = [row(autoAccept: .off), currentRow()]

        model.send(files: try selection(), sourceDraftId: nil, token: "bearer")
        await waitUntil("the named refusal") {
            model.items.first?.activity == .stopped(.targetUnavailable(.receiveOff))
        }

        XCTAssertEqual(transport.initCount, 0,
                       "eligibility is checked first, so a refusal costs no encrypted transfer")
        XCTAssertEqual(sender.creates, [])
        let held = try XCTUnwrap(store.deviceSendPlans(for: "acct-1").first)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.jobURL(for: held.jobId).path),
                      "a retryable refusal must not delete the user's staged files")
        let key = try await keys.key(for: held.jobId)
        XCTAssertNotNil(key)
        XCTAssertEqual(InboxSendActions.offered(for: try XCTUnwrap(model.items.first)),
                       [.retry, .discard])
        XCTAssertEqual(InboxSendPresentation.status(for: .stopped(.targetUnavailable(.receiveOff))),
                       L10n.t(.sendBlockReceiveOff))
    }

    /// **Adversarial: the refusal lands after the draft has already been
    /// retired — and the user's files still exist.**
    ///
    /// This is the composition of two safe-looking steps that used to lose data.
    /// The Share Extension's copy is retired the moment the durable job owns the
    /// bytes, which is correct; the job was then purged by a definitive
    /// pre-upload refusal, which is also defensible on its own. Together they
    /// deleted the last copy Relayium held, under a message inviting a retry.
    func testARefusedTargetLeavesTheFilesTheRetiredDraftHandedOver() async throws {
        let draft = try stageDraft()
        let session = CurrentValueSubject<SessionState, Never>(ready())
        let upload = makeUploadModel()
        let selectionModel = makeSelectionModel(upload: upload, session: session)
        await upload.recoveryTask?.value
        selectionModel.refreshSharedDrafts()
        await waitUntil("the waiting draft") { !selectionModel.sharedDrafts.isEmpty }
        selectionModel.useSharedDraft(draft.id)

        let (model, _) = await signedIn()
        model.selectTarget(deviceID)
        model.onSelectionCommitted = { [weak selectionModel] account, source in
            selectionModel?.deviceSendCommitted(accountId: account, sourceDraftId: source)
        }
        // The device leaves the account between the list and the tap.
        sender.deviceRows = [currentRow()]

        model.send(files: selectionModel.selectedFiles, sourceDraftId: draft.id, token: "bearer")
        await waitUntil("the definitive refusal") {
            model.items.first?.activity == .stopped(.targetMissing)
        }

        XCTAssertEqual(drafts.drafts(), [],
                       "the draft was correctly retired when the durable job took over")
        let held = try XCTUnwrap(store.deviceSendPlans(for: "acct-1").first,
                                 "the retired draft's bytes must still exist somewhere")
        XCTAssertEqual(held.sourceDraftId, draft.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.jobURL(for: held.jobId).path))
        XCTAssertEqual(InboxSendActions.offered(for: try XCTUnwrap(model.items.first)),
                       [.retry, .discard],
                       "and the user must be able to send them somewhere else")
    }

    /// A device this build cannot drive keeps its own name all the way to the UI.
    func testAnUnsupportedTargetKeepsItsOwnReason() async throws {
        sender.deviceRows = [row(capability: "receive/9"), currentRow()]
        let (model, _) = await signedIn()
        let candidate = try XCTUnwrap(model.candidates.first)
        XCTAssertEqual(candidate.availability.block, .unsupportedCapability)
        XCTAssertEqual(InboxSendPresentation.text(for: InboxTargetBlock.unsupportedCapability),
                       L10n.t(.sendBlockUnsupportedCapability))
        XCTAssertNotEqual(InboxSendPresentation.text(for: InboxTargetBlock.unsupportedCapability),
                          InboxSendPresentation.text(for: InboxTargetBlock.cannotReceive),
                          "two remedies in two places may not share one sentence")
    }

    /// **Adversarial: the user stops an attempt.**
    ///
    /// Everything durable survives — the plan, the staged bytes, the content key
    /// and the idempotency key — so the honest state is the one a recovered plan
    /// is in, and both recoveries stay available.
    func testStoppingAnAttemptKeepsEverythingDurableAndOffersBothRecoveries() async throws {
        let (model, _) = await signedIn()
        model.selectTarget(deviceID)
        sender.createOutcomes = [.failure(InboxError.network)]
        sender.tasksError = InboxError.network
        model.send(files: try selection(), sourceDraftId: nil, token: "bearer")
        await waitUntil("a durable plan") { model.items.first?.isRecoverable == true }
        let job = try XCTUnwrap(model.items.first?.id)

        await waitUntil("the attempt to stop running") {
            !(model.items.first?.activity.isRunning ?? true)
        }
        model.act(.stopAttempt, on: job, token: "bearer")

        let held = try XCTUnwrap(store.deviceSendPlans(for: "acct-1").first)
        XCTAssertEqual(held.jobId, job)
        XCTAssertNotNil(held.createIdempotencyKey)
        let retained = try await keys.key(for: job)
        XCTAssertNotNil(retained)
        XCTAssertEqual(InboxSendActions.offered(for: try XCTUnwrap(model.items.first)),
                       [.retry, .discard])
    }

    /// **Adversarial: central refuses a cancel.**
    ///
    /// A refused cancel means a live delivery, so the card stays and the refusal
    /// is reported on it. Removing it would leave the user with a file arriving
    /// that nothing here can name or stop.
    func testARefusedCancelKeepsTheCardAndSaysWhy() async throws {
        let (model, _) = await signedIn()
        model.selectTarget(deviceID)
        sender.createOutcomes = [
            .success(InboxTaskCreation(task: task(idempotencyKey: "recorded"), created: true)),
        ]
        sender.taskResults = [.success(task(state: .queued, idempotencyKey: "recorded"))]
        model.send(files: try selection(), sourceDraftId: nil, token: "bearer")
        await waitUntil("the tracked task") { model.items.first?.taskID != nil }
        let job = try XCTUnwrap(model.items.first?.id)

        sender.cancelError = InboxError.api(status: 409, code: InboxRejection.staleClaim.rawValue)
        model.act(.cancelDelivery, on: job, token: "bearer")
        await waitUntil("the refusal") { model.actionError != nil }

        XCTAssertEqual(model.actionError, .cancelRefused(itemID: job))
        XCTAssertEqual(model.items.map(\.id), [job],
                       "a delivery central would not cancel must stay on screen")
        XCTAssertEqual(InboxSendPresentation.text(for: .cancelRefused(itemID: job)),
                       L10n.t(.sendCancelRefused))
    }

    /// A cancel central accepts removes the card, and only then.
    func testAnAcceptedCancelRemovesTheDelivery() async throws {
        let (model, _) = await signedIn()
        let history = HistoryRecorder()
        history.install(on: model)
        model.selectTarget(deviceID)
        sender.createOutcomes = [
            .success(InboxTaskCreation(task: task(idempotencyKey: "recorded"), created: true)),
        ]
        sender.taskResults = [.success(task(state: .queued, idempotencyKey: "recorded"))]
        model.send(files: try selection(), sourceDraftId: nil, token: "bearer")
        await waitUntil("the tracked task") { model.items.first?.taskID != nil }
        let job = try XCTUnwrap(model.items.first?.id)

        model.act(.cancelDelivery, on: job, token: "bearer")
        await waitUntil("the removal") { model.items.isEmpty }
        XCTAssertEqual(history.states.last?.state, .stopped)
        XCTAssertNil(model.actionError)
        XCTAssertEqual(sender.calls.filter { if case .cancel = $0 { return true }; return false }
                        .count, 1)
    }

    /// Once create succeeds the upload plan is intentionally gone, but the task
    /// is not: a new process must restore the same card and cancellation handle
    /// from the small tracking record, without retaining staged bytes or a key.
    func testACreatedDeliverySurvivesRelaunchAndCanStillBeCancelled() async throws {
        let (first, session) = await signedIn()
        first.selectTarget(deviceID)
        sender.createOutcomes = [
            .success(InboxTaskCreation(task: task(idempotencyKey: "tracked"), created: true)),
        ]
        sender.taskResults = [.success(task(state: .queued, idempotencyKey: "tracked"))]
        first.send(files: try selection("reports/q3.txt"), sourceDraftId: nil, token: "bearer")
        await waitUntil("the created task") { first.items.first?.taskID == self.taskID }
        let job = try XCTUnwrap(first.items.first?.id)
        XCTAssertTrue(store.deviceSendPlans(for: "acct-1").isEmpty,
                      "a successful create kept the upload material")
        let retainedKey = try await keys.key(for: job)
        XCTAssertNil(retainedKey, "a successful create kept the content key")

        session.send(.loggedOut)
        let second = makeModel()
        let secondSession = CurrentValueSubject<SessionState, Never>(ready())
        second.observe(secondSession)
        XCTAssertEqual(second.items.first?.id, job)
        XCTAssertEqual(second.items.first?.taskID, taskID)
        XCTAssertEqual(second.items.first?.files.map(\.name), ["reports/q3.txt"])
        XCTAssertEqual(InboxSendActions.offered(for: try XCTUnwrap(second.items.first)),
                       [.cancelDelivery])

        second.act(.cancelDelivery, on: job, token: "bearer")
        await waitUntil("the recovered task cancellation") { second.items.isEmpty }
        XCTAssertTrue(sender.calls.contains(.cancel(device: deviceID, task: taskID)))

        let tracking = InboxDeliveryTrackingStore(root: store.deviceTrackingRoot)
        XCTAssertTrue(tracking.records(for: "acct-1").isEmpty,
                      "accepted cancellation kept a stale tracking record")
    }

    /// Account scoping is enforced on disk as well as in memory. A second
    /// account cannot see or cancel the first account's recovered task.
    func testARecoveredDeliveryNeverCrossesAnAccountSwitch() async throws {
        let tracking = InboxDeliveryTrackingStore(root: store.deviceTrackingRoot)
        let plan = try store.prepare(files: try selection(), accountId: "acct-1",
                                     burnAfterRead: false,
                                     ttl: UploadPurpose.deviceTaskTTLSeconds,
                                     target: PendingUploadTarget(deviceId: deviceID, keyId: keyID,
                                                                 keyGeneration: 4))
        try tracking.record(task(state: .queued, idempotencyKey: "tracked"), for: plan,
                            targetDeviceID: deviceID)
        _ = store.purge((try? store.markRetired(plan)) ?? plan)

        let session = CurrentValueSubject<SessionState, Never>(ready("acct-2"))
        let model = makeModel()
        model.observe(session)
        XCTAssertTrue(model.items.isEmpty)
        let before = sender.calls.count
        model.act(.cancelDelivery, on: plan.jobId, token: "bearer-acct-2")
        XCTAssertEqual(sender.calls.count, before)

        session.send(ready("acct-1"))
        XCTAssertEqual(model.items.map(\.id), [plan.jobId])
    }

    /// Builds predating the tracker already wrote the task id into history.
    /// That row is a one-time migration source, then the dedicated record owns
    /// runtime recovery; terminal or task-less rows are never guessed into it.
    func testALegacyCreatedHistoryRowMigratesIntoDedicatedTracking() async throws {
        let job = "LEGACYJOB012345"
        let created = InboxTimelineEntry.sent(
            jobID: job, peerDeviceID: deviceID, peerNameSnapshot: "Studio",
            kind: .files, at: Date(timeIntervalSince1970: 123), byteCount: 18,
            files: [.init(name: "report.txt", size: 18)], state: .created, taskID: taskID)
        let terminal = InboxTimelineEntry.sent(
            jobID: "TERMINALJOB123", peerDeviceID: deviceID, peerNameSnapshot: "Studio",
            kind: .files, at: Date(), byteCount: 1,
            files: [.init(name: "done.txt", size: 1)], state: .saved, taskID: "TASKterminal123")
        let model = makeModel()
        model.recoverableSentHistory = { account in account == "acct-1" ? [created, terminal] : [] }
        model.observe(CurrentValueSubject<SessionState, Never>(ready()))

        XCTAssertEqual(model.items.map(\.id), [job])
        XCTAssertEqual(model.items.first?.taskID, taskID)
        XCTAssertEqual(model.items.first?.activity, .tracking(.queued))
        let tracking = InboxDeliveryTrackingStore(root: store.deviceTrackingRoot)
        XCTAssertEqual(tracking.records(for: "acct-1").map(\.jobID), [job])
    }

    /// A 404 after relaunch is absence of an answer, not evidence of delivery or
    /// cancellation. The card and history say unknown while runtime tracking is
    /// retired because there is no longer a task endpoint to poll.
    func testARecoveredTasks404NeverClaimsSavedOrCancelled() async throws {
        let tracking = InboxDeliveryTrackingStore(root: store.deviceTrackingRoot)
        let plan = try store.prepare(files: try selection(), accountId: "acct-1",
                                     burnAfterRead: false,
                                     ttl: UploadPurpose.deviceTaskTTLSeconds,
                                     target: PendingUploadTarget(deviceId: deviceID, keyId: keyID,
                                                                 keyGeneration: 4))
        try tracking.record(task(state: .queued, idempotencyKey: "tracked"), for: plan,
                            targetDeviceID: deviceID)
        _ = store.purge((try? store.markRetired(plan)) ?? plan)
        sender.taskResults = [.failure(InboxError.api(status: 404, code: "task_not_found"))]

        let model = makeModel()
        let history = HistoryRecorder()
        history.install(on: model)
        model.observe(CurrentValueSubject<SessionState, Never>(ready()))
        model.refreshTargets(token: "bearer")
        await waitUntil("the no-longer-queryable result") {
            model.items.first?.activity == .stopped(.noLongerQueryable)
        }

        XCTAssertEqual(history.states.last?.state, .stopped)
        XCTAssertFalse(history.states.contains { $0.state == .saved })
        XCTAssertTrue(tracking.records(for: "acct-1").isEmpty)
        XCTAssertEqual(InboxSendPresentation.status(for: try XCTUnwrap(model.items.first).activity),
                       L10n.t(.sendErrorNoLongerQueryable))
    }

    /// Actions that spend a credential refuse an empty one rather than issuing a
    /// request with no bearer.
    func testAnEmptyCredentialRefusesEveryActionThatWouldSpendOne() async throws {
        let (model, _) = await signedIn()
        model.selectTarget(deviceID)
        model.send(files: try selection(), sourceDraftId: nil, token: "bearer")
        await waitUntil("a durable plan") { model.items.first?.isRecoverable == true }
        await waitUntil("the attempt to settle") {
            !(model.items.first?.activity.isRunning ?? true)
        }
        let job = try XCTUnwrap(model.items.first?.id)
        let before = sender.calls.count

        for action in [InboxSendAction.retry, .discard] {
            model.act(action, on: job, token: "")
            XCTAssertEqual(model.refusal, .notSignedIn, "\(action) accepted an empty credential")
        }
        XCTAssertEqual(sender.calls.count, before, "no request may leave with an empty bearer")

        model.send(files: try selection(), sourceDraftId: nil, token: "")
        XCTAssertEqual(model.refusal, .notSignedIn)
    }

    /// Nothing is selected, or no device is: two different refusals, because the
    /// remedies are two different controls.
    func testTheTwoPreconditionsForASendKeepTheirOwnRefusals() async throws {
        let (model, _) = await signedIn()
        model.send(files: try selection(), sourceDraftId: nil, token: "bearer")
        XCTAssertEqual(model.refusal, .noTargetChosen)

        model.selectTarget(deviceID)
        model.send(files: [], sourceDraftId: nil, token: "bearer")
        XCTAssertEqual(model.refusal, .noSelection)
        XCTAssertEqual(store.deviceSendPlans(for: "acct-1"), [])
    }

    // MARK: - sending a message

    /// A message goes through the same durable machinery a file does, and comes
    /// out the other end as a delivery whose sealed manifest says `text`.
    func testAMessageBecomesATextDeliveryOnTheSameDurablePath() async throws {
        let (model, _) = await signedIn()
        model.selectTarget(deviceID)
        sender.createOutcomes = [
            .success(InboxTaskCreation(task: task(idempotencyKey: "recorded"), created: true)),
        ]
        sender.taskResults = [.success(task(state: .saved, idempotencyKey: "recorded"))]

        model.sendText("meet me at 6", token: "bearer")
        await waitUntil("the arrival") { model.items.first?.activity.isSavedOnTarget == true }

        XCTAssertEqual(transport.purposes, [.deviceTask])
        XCTAssertEqual(sender.creates.count, 1, "exactly one delivery per message")
        XCTAssertTrue(InboxIdempotencyKey.isValid(try XCTUnwrap(sender.createdIdempotencyKeys.first)))
        // The card describes a message by its size and nothing else: the staged
        // slot label is internal and must never be rendered as a file name.
        XCTAssertEqual(model.items.first?.files, [])
        XCTAssertEqual(model.items.first?.byteCount, Array("meet me at 6".utf8).count)
    }

    /// The plan the retry would rebuild from says `text`, so no later attempt
    /// can seal a file manifest over a message.
    func testTheDurablePlanRecordsTheMessageKind() async throws {
        let (model, _) = await signedIn()
        model.selectTarget(deviceID)
        sender.createOutcomes = [.failure(InboxError.api(status: 401, code: ""))]

        model.sendText("still here", token: "bearer")
        await waitUntil("the rejected credential") {
            model.items.first?.activity == .stopped(.notAuthorized)
        }

        let minted = try XCTUnwrap(store.deviceSendPlans(for: "acct-1").first)
        XCTAssertEqual(minted.effectiveDeliveryKind, .text)
        XCTAssertEqual(minted.effectivePurpose, .deviceTask)
        XCTAssertEqual(try InboxSendManifest.manifest(for: minted).kind, .text)
    }

    /// A device that does not announce `inbox.text.v1` is refused BEFORE
    /// anything is staged: it has not promised a surface that shows a message,
    /// so the delivery would either be refused after the upload or be stored
    /// where nobody sees it.
    func testAMessageIsRefusedForADeviceThatWouldNotPresentIt() async throws {
        sender.deviceRows = [row(presentsText: false), currentRow()]
        let (model, _) = await signedIn()
        model.selectTarget(deviceID)

        model.sendText("hello", token: "bearer")

        XCTAssertEqual(model.refusal, .textUnsupported)
        XCTAssertEqual(store.deviceSendPlans(for: "acct-1"), [])
        XCTAssertTrue(transport.purposes.isEmpty)
    }

    /// And the same device still takes FILES. Requiring the text token of a file
    /// send would refuse every receiver that has no message surface.
    func testTheSameDeviceStillTakesFilesWithoutTheTextCapability() async throws {
        sender.deviceRows = [row(presentsText: false), currentRow()]
        let (model, _) = await signedIn()
        model.selectTarget(deviceID)
        sender.createOutcomes = [
            .success(InboxTaskCreation(task: task(idempotencyKey: "recorded"), created: true)),
        ]

        model.send(files: try selection(), sourceDraftId: nil, token: "bearer")
        await waitUntil("the tracked task") { model.items.first?.taskID != nil }

        XCTAssertNil(model.refusal)
        XCTAssertEqual(transport.purposes, [.deviceTask])
    }

    // MARK: - a message whose staging fails after `sendText` returned (A22)

    /// **Adversarial: the words survive a staging failure the composer never
    /// saw coming.** `sendText` accepts synchronously and the composer clears
    /// its field on acceptance; the key-storage refusal lands afterwards. The
    /// text must come back — to the composer for the same device, once, and
    /// only into an empty field.
    func testAMessageWhoseStagingFailsLaterIsHandedBackToItsOwnComposer() async throws {
        let (model, _) = await signedIn(pendingKeys: UnsavableKeyStore())
        model.selectTarget(deviceID)

        model.sendText("meet me at 6", token: "bearer")
        XCTAssertNil(model.refusal, "accepted synchronously, so the composer clears its field")
        await waitUntil("the late refusal") { model.refusal != nil }

        XCTAssertEqual(model.refusal, .keyStorageFailed)
        XCTAssertNotNil(model.returnedMessageToken, "nothing tells the composer to look")
        XCTAssertNil(model.takeReturnedMessage(for: otherDeviceID, composerText: ""),
                     "another device's composer was handed this device's message")
        XCTAssertNil(model.takeReturnedMessage(for: deviceID, composerText: "new words"),
                     "the returned message overwrote text the user had started typing")
        XCTAssertEqual(model.takeReturnedMessage(for: deviceID, composerText: "  \n"),
                       "meet me at 6")
        XCTAssertNil(model.returnedMessageToken)
        XCTAssertNil(model.takeReturnedMessage(for: deviceID, composerText: ""),
                     "the same message was handed back twice")
        XCTAssertEqual(store.deviceSendPlans(for: "acct-1"), [])
    }

    #if os(macOS)
    func testFailedStagingPreservesTheOriginalLocalDraftAcrossRestart() async throws {
        let (model, _) = await signedIn(pendingKeys: UnsavableKeyStore())
        model.selectTarget(deviceID)
        let value = model.composition(for: deviceID)
        value.message = "still here"
        value.flush()
        let edit = value.edit
        model.sendText(value.message, token: "bearer") { value.committedText(edit: edit) }
        await waitUntil("staging failure") { model.refusal == .keyStorageFailed }
        XCTAssertNil(model.returnedMessageToken)
        XCTAssertEqual(value.message, "still here")
        let (reopened, _) = await signedIn()
        XCTAssertEqual(reopened.composition(for: deviceID).message, "still here")
    }

    func testOnlyTheSubmittedDeviceIsClearedWhenThePlanIsDurable() async throws {
        let (model, _) = await signedIn()
        model.selectTarget(deviceID)
        sender.createOutcomes = [.failure(InboxError.network)]
        let value = model.composition(for: deviceID)
        value.message = "sending"
        value.flush()
        let edit = value.edit
        model.sendText(value.message, token: "bearer") {
            XCTAssertEqual(self.store.deviceSendPlans(for: "acct-1").count, 1)
            value.committedText(edit: edit)
        }
        model.focusPeer(otherDeviceID)
        let other = model.composition(for: otherDeviceID)
        other.message = "keep"
        other.flush()
        await waitUntil("durable plan") { model.items.first?.isRecoverable == true }
        XCTAssertTrue(value.message.isEmpty)
        XCTAssertEqual(other.message, "keep")
        let (reopened, _) = await signedIn()
        XCTAssertTrue(reopened.composition(for: deviceID).message.isEmpty)
        XCTAssertEqual(reopened.composition(for: otherDeviceID).message, "keep")
    }
    #endif

    /// **Adversarial: a returned message never crosses an account.** The words
    /// were written under one account; the next account's composer — even for
    /// a device with the same id — must not be handed them.
    func testAReturnedMessageIsDroppedWhenTheAccountChanges() async throws {
        let (model, session) = await signedIn(pendingKeys: UnsavableKeyStore())
        model.selectTarget(deviceID)
        model.sendText("for acct-1 only", token: "bearer")
        await waitUntil("the late refusal") { model.refusal != nil }
        XCTAssertNotNil(model.returnedMessageToken)

        session.send(ready("acct-2"))

        XCTAssertNil(model.returnedMessageToken)
        XCTAssertNil(model.takeReturnedMessage(for: deviceID, composerText: ""),
                     "one account's unsent message reached another account's composer")
    }

    /// A message that staged successfully is not handed back: the durable plan
    /// owns it, and a second copy in the composer would invite a double send.
    func testAMessageThatStagedIsNotHandedBack() async throws {
        let (model, _) = await signedIn()
        model.selectTarget(deviceID)
        sender.createOutcomes = [
            .success(InboxTaskCreation(task: task(idempotencyKey: "recorded"), created: true)),
        ]
        model.sendText("delivered", token: "bearer")
        await waitUntil("the tracked task") { model.items.first?.taskID != nil }
        XCTAssertNil(model.returnedMessageToken)
        XCTAssertNil(model.takeReturnedMessage(for: deviceID, composerText: ""))
    }

    /// Both message bounds, measured in UTF-8 bytes, refused before staging.
    func testAMessageOutsideItsBoundsIsRefusedWithItsOwnReason() async throws {
        let (model, _) = await signedIn()
        model.selectTarget(deviceID)

        model.sendText("", token: "bearer")
        XCTAssertEqual(model.refusal, .messageEmpty)

        model.sendText(String(repeating: "a", count: InboxManifest.maxTextBytes + 1),
                       token: "bearer")
        XCTAssertEqual(model.refusal, .messageTooLong)

        // One emoji is four UTF-8 bytes, so a per-character bound would let a
        // message past a check the seal then refuses.
        model.sendText(String(repeating: "🙂", count: InboxManifest.maxTextBytes / 4 + 1),
                       token: "bearer")
        XCTAssertEqual(model.refusal, .messageTooLong)

        XCTAssertEqual(store.deviceSendPlans(for: "acct-1"), [])
        XCTAssertTrue(transport.purposes.isEmpty)
    }

    /// The preconditions a message shares with a file send keep their own
    /// refusals, and the message-specific ones do not shadow them.
    func testAMessageKeepsTheSharedPreconditions() async throws {
        let (model, _) = await signedIn()
        model.sendText("hello", token: "bearer")
        XCTAssertEqual(model.refusal, .noTargetChosen)

        model.selectTarget(deviceID)
        model.sendText("hello", token: "")
        XCTAssertEqual(model.refusal, .notSignedIn)
    }

    /// Each new refusal renders a sentence, and none of them renders the raw
    /// enum name at the user.
    func testTheMessageRefusalsAllRenderCopy() {
        for refusal in [InboxSendRefusal.messageEmpty, .messageTooLong, .textUnsupported] {
            let text = InboxSendPresentation.text(for: refusal)
            XCTAssertFalse(text.isEmpty)
            XCTAssertFalse(text.contains("refusal"), "a raw key reached the user: \(text)")
        }
        XCTAssertNotEqual(InboxSendPresentation.text(for: InboxSendRefusal.messageEmpty),
                          InboxSendPresentation.text(for: InboxSendRefusal.messageTooLong))
    }

    /// **The picker knows which devices could be sent a message, and it is the
    /// same verdict `sendText` applies.**
    ///
    /// A per-device send screen has to decide whether to offer a message
    /// composer at all, and the device rows that answer that are private to this
    /// model — a seal must use the target's CURRENT key, so no surface holds a
    /// row. Without this on the candidate, a composer could only offer text to
    /// every device and discover the refusal after the user had written the
    /// message.
    ///
    /// It is deliberately not folded into `isSendable`: a receiver without the
    /// token is a perfectly good FILE target.
    func testTheCandidateSaysWhetherOfferingAMessageWouldBeHonest() async throws {
        sender.deviceRows = [row(), currentRow(),
                             row(id: otherDeviceID, name: "Desk", presentsText: false),
                             row(id: "DEVICEblocked999", autoAccept: .off),
                             bareRow(id: "DEVICEbrowser999")]
        let (model, _) = await signedIn()

        func candidate(_ id: String) throws -> InboxSendCandidate {
            try XCTUnwrap(model.candidates.first { $0.id == id })
        }
        XCTAssertTrue(try candidate(deviceID).canReceiveText)
        XCTAssertFalse(try candidate(otherDeviceID).canReceiveText,
                       "a device that never announced inbox.text.v1 must not be offered text")
        // Still a file target: the capability gates the composer, not the row.
        XCTAssertTrue(try candidate(otherDeviceID).isSendable)
        // A device that cannot be sent to at all cannot be sent a message
        // either — the capability is asked after the general verdict, so a
        // revoked device reads as revoked rather than as "cannot present text".
        XCTAssertFalse(try candidate("DEVICEblocked999").canReceiveText)
        XCTAssertFalse(try candidate("DEVICEbrowser999").canReceiveText)

        // And the candidate's answer is the one the send path enforces.
        model.selectTarget(otherDeviceID)
        model.sendText("hello", token: "bearer")
        XCTAssertEqual(model.refusal, .textUnsupported)
    }

    /// **The chosen device is the navigation state, so every way it can go stale
    /// returns the screen to the list.**
    ///
    /// macOS renders the composer only while `selectedCandidate` is non-nil. A
    /// view holding its own copy of "which device am I on" would keep a composer
    /// pointed at a device that had been revoked, switched off, removed from the
    /// account or left behind by a sign-out — and the next send would be aimed
    /// at whatever row had moved into that place.
    func testTheChosenDeviceDescribesItselfAndGoesWhenItStopsBeingLegal() async throws {
        sender.deviceRows = [row(), currentRow()]
        let (model, session) = await signedIn()

        XCTAssertNil(model.selectedCandidate, "nothing is chosen until the user chooses")
        model.selectTarget(deviceID)
        XCTAssertEqual(model.selectedCandidate?.id, deviceID)
        XCTAssertEqual(model.selectedCandidate?.name, "Studio",
                       "the screen's header would name the wrong device")

        // Receiving is switched off over there, and the list is re-read — which
        // is what the send screen does when it opens.
        sender.deviceRows = [row(autoAccept: .off), currentRow()]
        model.refreshTargets(token: "bearer")
        await waitUntil("the second read") { model.candidates.first?.isSendable == false }
        XCTAssertNil(model.selectedCandidate,
                     "a revoked device leaves a composer still pointed at it")

        // The same for a device that has left the account entirely.
        sender.deviceRows = [row(), currentRow()]
        model.refreshTargets(token: "bearer")
        await waitUntil("the third read") { model.candidates.first?.isSendable == true }
        model.selectTarget(deviceID)
        XCTAssertEqual(model.selectedCandidate?.id, deviceID)
        sender.deviceRows = [currentRow()]
        model.refreshTargets(token: "bearer")
        await waitUntil("the emptied list") { model.candidates.isEmpty }
        XCTAssertNil(model.selectedCandidate)

        // And an account leaving takes it synchronously, before a redraw could
        // show the next account a screen headed with the last one's device.
        sender.deviceRows = [row(), currentRow()]
        model.refreshTargets(token: "bearer")
        await waitUntil("the fourth read") { !model.candidates.isEmpty }
        model.selectTarget(deviceID)
        session.send(.loggedOut)
        XCTAssertNil(model.selectedCandidate)
        XCTAssertNil(model.selectedTargetID)
    }

    // MARK: - helpers that need the shared-draft half

    private func stageDraft(named: String = "shared.txt") throws -> SharedDraftPlan {
        let source = root.appendingPathComponent("source-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("shared".utf8).write(to: source.appendingPathComponent(named))
        let writer = try drafts.beginDraft()
        try writer.adopt(source.appendingPathComponent(named), suggestedName: named)
        return try writer.publish()
    }

    private func makeUploadModel() -> CloudUploadModel {
        let model = CloudUploadModel(
            uploader: CloudUploader(transport: StubTransport()),
            keyStore: InMemoryStoredLinkKeyStore(),
            origin: "https://relayium.com",
            pending: PendingUploadSupport(store: store, keys: keys, drafts: drafts))
        model.accountId = "acct-1"
        return model
    }

    private func makeSelectionModel(upload: CloudUploadModel,
                                    session: CurrentValueSubject<SessionState, Never>)
        -> SendSelectionModel {
        let model = SendSelectionModel(
            upload: upload,
            photos: PhotoStagingArea(root: root.appendingPathComponent("photos")),
            inbox: root.appendingPathComponent("inbox"),
            drafts: drafts,
            fetchConfig: { ServerConfig(maxFileSize: 0) })
        model.observe(session)
        return model
    }

    /// A pending-key store that cannot save. The failure this exists for is the
    /// one where the draft MUST survive: without a key, nothing could ever open
    /// what was staged.
    private final class UnsavableKeyStore: StoredLinkKeyStore, @unchecked Sendable {
        func save(id: String, keyB64url: String) async throws { throw KeychainError.status(-25308) }
        func key(for id: String) async throws -> String? { nil }
        func remove(id: String) async throws {}
    }

    /// Saves normally, then suspends the first read until the test releases it.
    /// It deliberately ignores task cancellation while suspended: the system
    /// keychain API may return after its caller was cancelled, so the
    /// coordinator — not a friendly test double — owns the post-await check.
    private final class SuspendingReadKeyStore: StoredLinkKeyStore, @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: String] = [:]
        private var waiter: CheckedContinuation<Void, Never>?
        private var released = false
        private var _readStarted = false
        private var _readReturned = false

        var readStarted: Bool { sync { _readStarted } }
        var readReturned: Bool { sync { _readReturned } }

        func save(id: String, keyB64url: String) async throws {
            sync { values[id] = keyB64url }
        }

        func key(for id: String) async throws -> String? {
            let value = sync { () -> String? in
                _readStarted = true
                return values[id]
            }
            await withCheckedContinuation { continuation in
                let resumeNow = sync { () -> Bool in
                    if released { return true }
                    waiter = continuation
                    return false
                }
                if resumeNow { continuation.resume() }
            }
            sync { _readReturned = true }
            return value
        }

        func remove(id: String) async throws { sync { values.removeValue(forKey: id) } }

        func releaseRead() {
            let continuation = sync { () -> CheckedContinuation<Void, Never>? in
                released = true
                defer { waiter = nil }
                return waiter
            }
            continuation?.resume()
        }

        @discardableResult
        private func sync<T>(_ body: () -> T) -> T {
            lock.lock(); defer { lock.unlock() }
            return body()
        }
    }

    // MARK: - the local conversation's outgoing half

    /// Everything the three history seams reported, in order, with the bodies
    /// they were asked for resolved at the moment they were announced.
    private final class HistoryRecorder {
        var events: [(event: InboxSentHistoryEvent, body: String?)] = []
        /// How many creates the sender had made when each event was announced.
        /// The history is durable BEFORE any byte leaves, so the first entry is
        /// zero — an ordering claim a structural read cannot make.
        var createsAtAnnounce: [Int] = []
        var sender: FakeInboxSenderTransport?
        var states: [(account: String, job: String,
                      state: InboxTimelineEntry.SentState, task: String?)] = []
        var deleted: Set<String> = []

        @MainActor
        func install(on model: InboxSendModel) {
            model.onSentHistory = { [weak self] event, body in
                self?.createsAtAnnounce.append(self?.sender?.creates.count ?? -1)
                self?.events.append((event, body()))
            }
            model.onSentStateChanged = { [weak self] account, job, state, task in
                self?.states.append((account, job, state, task))
                return true
            }
            model.isSentHistoryDeleted = { [weak self] _, job in
                self?.deleted.contains(job) ?? false
            }
        }
    }

    /// **A message's durable history exists before any byte leaves this Mac, and
    /// it carries the text the user actually typed.**
    ///
    /// The body travels through the seam and nowhere else: it is not on the card,
    /// not in the manifest names, and not in anything `InboxSendItem` publishes.
    func testAMessageAnnouncesItsDurableHistoryWithItsBodyBeforeDelivery() async throws {
        let (model, _) = await signedIn()
        let history = HistoryRecorder()
        history.sender = sender
        history.install(on: model)
        model.selectTarget(deviceID)
        // The create is refused, so the durable plan stays on disk for this test
        // to compare the announcement against. What is being asserted is what the
        // history said and WHEN, not whether the delivery succeeded.
        sender.createOutcomes = [.failure(InboxError.network)]

        model.sendText("meet me at 6", token: "bearer")
        await waitUntil("the durable history") { !history.events.isEmpty }

        // Durable before any byte left: nothing had been created yet.
        XCTAssertEqual(history.createsAtAnnounce.first, 0,
                       "the history was written after the delivery was attempted")
        let first = try XCTUnwrap(history.events.first)
        let plan = try XCTUnwrap(store.deviceSendPlans(for: "acct-1").first)
        XCTAssertEqual(first.event.jobID, plan.jobId)
        XCTAssertNotEqual(first.event.jobID, "staging",
                          "the sender's transient placeholder became durable history")
        XCTAssertEqual(first.event.accountID, "acct-1")
        XCTAssertEqual(first.event.peerDeviceID, deviceID)
        XCTAssertEqual(first.event.kind, .message)
        XCTAssertEqual(first.event.state, .staged)
        XCTAssertEqual(first.event.files, [], "a message announced a file manifest")
        XCTAssertEqual(first.event.at,
                       Date(timeIntervalSince1970: TimeInterval(plan.createdAt)))
        XCTAssertEqual(first.body, "meet me at 6")
        // The card still describes a message by its size alone: the body reached
        // the history seam and nothing else.
        await waitUntil("the stopped attempt") { model.items.first?.isRecoverable == true }
        XCTAssertEqual(model.items.first?.files, [])
        XCTAssertEqual(model.items.first?.byteCount, Array("meet me at 6".utf8).count)
    }

    /// A file send announces sanitized manifest names and sizes, no body, and no
    /// path of any kind — not the user's source and not the staged slot.
    func testAFileSendAnnouncesManifestNamesAndSizesAndNoBody() async throws {
        let (model, _) = await signedIn()
        let history = HistoryRecorder()
        history.install(on: model)
        model.selectTarget(deviceID)
        sender.createOutcomes = [
            .success(InboxTaskCreation(task: task(idempotencyKey: "recorded"), created: true)),
        ]
        let source = try selection("reports/q3.txt")
        model.send(files: source, sourceDraftId: nil, token: "bearer")
        await waitUntil("the durable history") { !history.events.isEmpty }

        let first = try XCTUnwrap(history.events.first)
        XCTAssertEqual(first.event.kind, .files)
        XCTAssertEqual(first.event.files, [.init(name: "reports/q3.txt", size: 18)])
        XCTAssertNil(first.body, "a file delivery produced a message body")
        XCTAssertTrue(first.event.files.allSatisfy {
            InboxConversationStore.isSafeManifestName($0.name)
        })
        // The user's own file is untouched by any of this.
        XCTAssertTrue(FileManager.default.fileExists(atPath: source[0].url.path))
    }

    /// **`saved` is reachable from one predicate.** Every local phase maps to
    /// `sending`, and the durable enum has no state nothing can write.
    func testTimelineUsesTheLiveRemoteStateWithoutChangingDurableVocabulary() async throws {
        let (model, _) = await signedIn()
        model.selectTarget(deviceID)
        sender.createOutcomes = [.success(InboxTaskCreation(task: task(state: .downloading, idempotencyKey: "live"), created: true))]
        sender.taskResults = [.success(task(state: .downloading, idempotencyKey: "live"))]
        model.sendText("state probe", token: "bearer")
        await waitUntil("downloading") { model.items.first?.activity == .tracking(.downloading) }
        let item = try XCTUnwrap(model.items.first)
        let entry = InboxTimelineEntry.sent(jobID: item.id, peerDeviceID: deviceID,
                                           peerNameSnapshot: "Mac", kind: .message,
                                           at: Date(), byteCount: 11, state: .created)
        XCTAssertEqual(model.activity(for: entry), .tracking(.downloading))
        let live = InboxSendPresentation.status(for: try XCTUnwrap(model.activity(for: entry)), language: .en)
        XCTAssertNotEqual(live, InboxTimelinePresentation.state(of: entry, language: .en))
        let spoken = InboxTimelinePresentation.accessibilityLabel(of: entry, peerName: "Mac", language: .en, liveState: live)
        XCTAssertTrue(spoken.contains(live))
        let other = InboxTimelineEntry.sent(jobID: item.id, peerDeviceID: "another-device",
                                           peerNameSnapshot: "Other", kind: .message,
                                           at: Date(), byteCount: 11, state: .created)
        XCTAssertNil(model.activity(for: other))
    }

    func testTheDurableSentStateReachesSavedOnlyFromTrackingSaved() {
        XCTAssertEqual(InboxSendModel.sentState(for: .staged), .staged)
        XCTAssertEqual(InboxSendModel.sentState(for: .preparing), .sending)
        XCTAssertEqual(InboxSendModel.sentState(for: .uploading(sent: 1, total: 2)), .sending)
        XCTAssertEqual(InboxSendModel.sentState(for: .creating), .sending)
        XCTAssertEqual(InboxSendModel.sentState(for: .unknown), .unknown)
        XCTAssertEqual(InboxSendModel.sentState(for: .stopped(.notAuthorized)), .stopped)
        XCTAssertEqual(InboxSendModel.sentState(for: .tracking(.queued)), .created)
        XCTAssertEqual(InboxSendModel.sentState(for: .tracking(.downloading)), .created)
        XCTAssertEqual(InboxSendModel.sentState(for: .tracking(.verifying)), .created)
        XCTAssertEqual(InboxSendModel.sentState(for: .tracking(.expired)), .stopped)
        XCTAssertEqual(InboxSendModel.sentState(for: .tracking(.revoked)), .stopped)
        XCTAssertEqual(InboxSendModel.sentState(for: .tracking(.failedTerminal)), .stopped)
        XCTAssertEqual(InboxSendModel.sentState(for: .tracking(.saved)), .saved)
        // Every case of the durable enum is produced by something above.
        let produced = Set([InboxSendActivity.staged, .preparing, .uploading(sent: 0, total: 1),
                            .creating, .unknown, .stopped(.notAuthorized), .tracking(.queued),
                            .tracking(.saved), .tracking(.expired)]
            .map(InboxSendModel.sentState(for:)))
        XCTAssertEqual(produced, Set(InboxTimelineEntry.SentState.allCases))
    }

    /// A running delivery reports every state change to the history, and none of
    /// those reports may CREATE a row — that is what `onSentHistory` is for.
    func testEveryStateChangeIsReportedUnderTheAccountAndTheRealJobIdentifier() async throws {
        let (model, _) = await signedIn()
        let history = HistoryRecorder()
        history.install(on: model)
        model.selectTarget(deviceID)
        sender.createOutcomes = [
            .success(InboxTaskCreation(task: task(idempotencyKey: "recorded"), created: true)),
        ]
        sender.taskResults = [.success(task(state: .saved, idempotencyKey: "recorded"))]

        model.sendText("meet me at 6", token: "bearer")
        await waitUntil("the arrival") { model.items.first?.activity.isSavedOnTarget == true }

        let job = try XCTUnwrap(model.items.first?.id)
        XCTAssertTrue(history.states.allSatisfy { $0.account == "acct-1" && $0.job == job })
        XCTAssertFalse(history.states.contains { $0.job == "staging" },
                       "the staging placeholder reported a durable state")
        XCTAssertEqual(history.states.last?.state, .saved)
        XCTAssertEqual(history.states.last?.task, taskID)
        // Nothing claimed an arrival before central said one had happened.
        let beforeSaved = history.states.prefix { $0.state != .saved }
        XCTAssertFalse(beforeSaved.contains { $0.state == .saved })
    }

    /// **Deleting the history stops the card and nothing else.** The plan, its
    /// idempotency key, its staged bytes and the running delivery are untouched,
    /// which is exactly what the confirmation the user saw promised.
    func testADeletedSendStopsBeingDescribedWhileItsDeliveryContinues() async throws {
        let (model, _) = await signedIn()
        let history = HistoryRecorder()
        history.install(on: model)
        model.selectTarget(deviceID)
        sender.createOutcomes = [.failure(InboxError.network)]

        let source = try selection()
        model.send(files: source, sourceDraftId: nil, token: "bearer")
        // The attempt must have STOPPED before the plan is read, because the
        // snapshot below is what every "unchanged" assertion is compared
        // against. `isRecoverable` alone is true as soon as a durable plan
        // exists — while the coordinator is still preparing, uploading and
        // creating — so snapshotting on it captures a plan the running attempt
        // is still legitimately writing to, and the sealed content key it
        // persists before the first create lands after the snapshot.
        await waitUntil("the stopped attempt") {
            guard let item = model.items.first, item.isRecoverable else { return false }
            if case .stopped(.unknownOutcome) = item.activity { return true }
            return false
        }

        let plan = try XCTUnwrap(store.deviceSendPlans(for: "acct-1").first)
        let key = plan.createIdempotencyKey
        let staged = try XCTUnwrap(store.sources(for: plan).first)
        _ = staged

        history.deleted.insert(plan.jobId)
        model.refreshOutstanding()
        XCTAssertTrue(model.items.isEmpty, "a deleted send is still described")

        // The delivery's durable state is exactly as it was.
        let after = try XCTUnwrap(store.deviceSendPlans(for: "acct-1").first)
        XCTAssertEqual(after.jobId, plan.jobId)
        XCTAssertEqual(after.createIdempotencyKey, key,
                       "deleting history invalidated the idempotency key")
        XCTAssertEqual(after.targetWrappedKey, plan.targetWrappedKey,
                       "deleting history discarded the sealed content key")
        XCTAssertNotNil(try? store.sources(for: after).first,
                        "deleting history removed the staged bytes")
        XCTAssertTrue(FileManager.default.fileExists(atPath: source[0].url.path),
                      "deleting history removed the user's own file")

        // Undeleted, it comes back as the same job rather than as a new one.
        history.deleted.removeAll()
        model.refreshOutstanding()
        XCTAssertEqual(model.items.map(\.id), [plan.jobId])
    }

    /// **The crash window between a durable plan and its history row.** A later
    /// process rediscovers the plan, announces it under its REAL job id and its
    /// own creation time, and re-reads the staged plaintext so a text send
    /// interrupted there comes back as the message the user wrote.
    func testARecoveredTextPlanBackfillsItsBodyFromTheStagedCopy() async throws {
        let (first, _) = await signedIn()
        first.selectTarget(deviceID)
        sender.createOutcomes = [.failure(InboxError.network)]
        first.sendText("recovered body", token: "bearer")
        await waitUntil("the stopped attempt") { first.items.first?.isRecoverable == true }
        let plan = try XCTUnwrap(store.deviceSendPlans(for: "acct-1").first)

        // A new process: a new model over the same durable store, which has never
        // seen the string. The recorder is installed BEFORE the account is
        // adopted, because adopting one is what rediscovers the plan.
        let session = CurrentValueSubject<SessionState, Never>(ready("acct-1"))
        let second = makeModel()
        let history = HistoryRecorder()
        history.sender = sender
        history.install(on: second)
        second.observe(session)
        await waitUntil("the recovered history") { !history.events.isEmpty }

        let event = try XCTUnwrap(history.events.first)
        XCTAssertEqual(event.event.jobID, plan.jobId)
        XCTAssertEqual(event.event.kind, .message)
        XCTAssertEqual(event.event.at,
                       Date(timeIntervalSince1970: TimeInterval(plan.createdAt)),
                       "a recovered send jumped to the top of the timeline")
        XCTAssertEqual(event.body, "recovered body")
    }

    /// A model describing one account never announces history under another.
    func testTheHistorySeamsCarryTheAccountThatOwnsTheWork() async throws {
        let (model, session) = await signedIn("acct-1")
        let history = HistoryRecorder()
        history.install(on: model)
        model.selectTarget(deviceID)
        sender.createOutcomes = [.failure(InboxError.network)]
        model.sendText("mine", token: "bearer")
        await waitUntil("the durable history") { !history.events.isEmpty }
        XCTAssertTrue(history.events.allSatisfy { $0.event.accountID == "acct-1" })

        // The account leaves. Its plans survive, and nothing about them is
        // announced under the next account.
        let count = history.events.count
        session.send(ready("acct-2"))
        model.refreshTargets(token: "bearer-acct-2")
        await waitUntil("the second account's list") { model.directory == .loaded }
        model.refreshOutstanding()
        XCTAssertEqual(history.events.count, count,
                       "one account's send was announced under another's history")
        XCTAssertFalse(store.deviceSendPlans(for: "acct-1").isEmpty,
                       "leaving an account destroyed its durable plans")
    }
}

// MARK: - the protected Device Inbox root

extension InboxSendModelTests {
    private var sharedRoot: URL { root.appendingPathComponent("PendingUploads") }
    private var protectedRoot: URL { PendingUploadStore.protectedDeviceRoot(besides: sharedRoot) }

    private func jobDirectories(_ url: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted()
    }

    /// Put a delivery where a build up to 1.4.3 leaves one: in the SHARED root,
    /// with none of the protected root's phase fields.
    private func legacyLayoutDelivery(uploadId: String? = nil) throws -> String {
        let staging = PendingUploadStore(root: root.appendingPathComponent("staging-src"))
            .protectedDeviceStore()
        var plan = try staging.prepare(files: try selection(), accountId: "acct-1", burnAfterRead: false,
                                       ttl: UploadPurpose.deviceTaskTTLSeconds,
                                       target: PendingUploadTarget(deviceId: deviceID, keyId: keyID,
                                                                   keyGeneration: 4))
        if let uploadId {
            plan = try staging.setUploadSession(id: uploadId, chunkSize: 64 * 1024, for: plan)
        }
        try FileManager.default.createDirectory(at: sharedRoot, withIntermediateDirectories: true)
        let destination = sharedRoot.appendingPathComponent(plan.jobId)
        try FileManager.default.moveItem(at: staging.jobURL(for: plan.jobId), to: destination)
        let planURL = destination.appendingPathComponent("plan.json")
        var json = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: planURL))
            as? [String: Any])
        json.removeValue(forKey: "sessionPhase")
        json.removeValue(forKey: "phaseUploadId")
        try JSONSerialization.data(withJSONObject: json).write(to: planURL, options: .atomic)
        return plan.jobId
    }

    /// Production wiring: the model is handed the SHARED store (what
    /// `AppEnvironment.makePendingUploadSupport` builds) and must stage the
    /// delivery in the protected sibling — never in the shared root, where an
    /// earlier build could sweep or re-upload it.
    func testASendStagesItsDeliveryInTheProtectedRootNeverTheSharedOne() async throws {
        // The production factory's own derivation (its Keychain key store is
        // unavailable under `swift test`, so the send below injects the
        // in-memory one over the same SHARED store shape).
        let production = AppEnvironment.makePendingUploadSupport(drafts: nil, root: sharedRoot)
        XCTAssertFalse(production.store.isProtectedDeviceStore)
        XCTAssertTrue(production.deviceStore.isProtectedDeviceStore)
        XCTAssertEqual(production.deviceStore.jobURL(for: "J").deletingLastPathComponent().standardizedFileURL,
                       protectedRoot.standardizedFileURL)
        supportOverride = PendingUploadSupport(store: PendingUploadStore(root: sharedRoot), keys: keys)
        let (model, _) = await signedIn()
        model.selectTarget(deviceID)
        sender.createOutcomes = []                       // every create ambiguous: the job stays

        model.send(files: try selection(), sourceDraftId: nil, token: "bearer")
        await waitUntil("the attempt to end") {
            if case .stopped = model.items.first?.activity { return true }
            return false
        }

        XCTAssertEqual(jobDirectories(sharedRoot).filter { (try? StoredObjectID.checked($0)) == $0 }, [],
                       "a delivery was staged where an earlier build can see it")
        let owned = PendingUploadStore(root: sharedRoot).protectedDeviceStore()
        let plan = try XCTUnwrap(owned.deviceSendPlans(for: "acct-1").first)
        XCTAssertEqual(plan.sessionPhase, "finalizing")
        XCTAssertEqual(plan.phaseUploadId, plan.uploadId)
        XCTAssertNil(PendingUploadStore(root: sharedRoot).plan(for: "acct-1"))
    }

    /// A shared root can never stage a delivery at all.
    func testTheSharedRootRefusesToStageADelivery() throws {
        XCTAssertThrowsError(try PendingUploadStore(root: sharedRoot).prepare(
            files: try selection(), accountId: "acct-1", burnAfterRead: false,
            ttl: UploadPurpose.deviceTaskTTLSeconds,
            target: PendingUploadTarget(deviceId: deviceID, keyId: keyID, keyGeneration: 4))) {
            XCTAssertEqual($0 as? PendingUploadError, .unusableSelection)
        }
        XCTAssertEqual(jobDirectories(sharedRoot), [])
    }

    /// A delivery an earlier build left behind moves — by rename, before it is
    /// listed — and keeps its session as UNPROVEN.
    func testAnEarlierBuildsDeliveryIsAdoptedByRenameBeforeItIsListed() async throws {
        let jobId = try legacyLayoutDelivery(uploadId: "LEGACYSESSION001")
        let stagedBefore = try FileManager.default.attributesOfItem(
            atPath: sharedRoot.appendingPathComponent(jobId).appendingPathComponent("staged/0").path)[.systemFileNumber]
        supportOverride = PendingUploadSupport(store: PendingUploadStore(root: sharedRoot), keys: keys)
        let (model, _) = await signedIn()
        model.refreshOutstanding()

        XCTAssertFalse(FileManager.default.fileExists(atPath: sharedRoot.appendingPathComponent(jobId).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: protectedRoot.appendingPathComponent(jobId).path))
        let stagedAfter = try FileManager.default.attributesOfItem(
            atPath: protectedRoot.appendingPathComponent(jobId).appendingPathComponent("staged/0").path)[.systemFileNumber]
        XCTAssertEqual(stagedAfter as? Int, stagedBefore as? Int, "the staged bytes were copied, not moved")
        XCTAssertEqual(model.items.map(\.id), [jobId])
        let plan = try XCTUnwrap(PendingUploadStore(root: sharedRoot).protectedDeviceStore()
            .deviceSendPlans(for: "acct-1").first)
        XCTAssertEqual(plan.deviceSessionState, .unproven("LEGACYSESSION001"))
    }

    /// Before adoption, a delivery an earlier build left in the shared root is
    /// never offered to the stored-link recovery surface (whose Discard would
    /// delete it), and the shared sweep keeps it.
    func testTheShareRecoverySurfaceNeverSeesADeliveryInTheSharedRoot() throws {
        let jobId = try legacyLayoutDelivery(uploadId: "LEGACYSESSION001")
        let shared = PendingUploadStore(root: sharedRoot)
        XCTAssertNil(shared.plan(for: "acct-1"), "a delivery was offered as a resumable share upload")
        shared.sweepIncomplete()
        XCTAssertTrue(FileManager.default.fileExists(atPath: sharedRoot.appendingPathComponent(jobId).path))
        // Negative half: a real share in the same root IS offered.
        _ = try shared.prepare(files: try selection(), accountId: "acct-1", burnAfterRead: false, ttl: 3600)
        XCTAssertEqual(shared.plan(for: "acct-1")?.effectivePurpose, .share)
    }

    /// The same job id in both roots: reported, shown as neither, executed
    /// from neither, and neither copy deleted.
    func testAJobInBothRootsIsAConflictNobodyExecutesOrDeletes() async throws {
        let jobId = try legacyLayoutDelivery()
        try FileManager.default.createDirectory(at: protectedRoot, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: sharedRoot.appendingPathComponent(jobId),
                                         to: protectedRoot.appendingPathComponent(jobId))
        supportOverride = PendingUploadSupport(store: PendingUploadStore(root: sharedRoot), keys: keys)
        let (model, _) = await signedIn()
        model.refreshOutstanding()

        XCTAssertEqual(model.ownershipConflictJobIDs, [jobId])
        XCTAssertEqual(model.items, [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: sharedRoot.appendingPathComponent(jobId).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: protectedRoot.appendingPathComponent(jobId).path))
        let device = PendingUploadStore(root: sharedRoot).protectedDeviceStore()
        XCTAssertEqual(device.ownership(of: jobId), .conflict)
        XCTAssertNil(device.ownedDevicePlan(jobId: jobId))
        // Nor can the delivery sender be pointed at either copy.
        let plan = try JSONDecoder().decode(PendingUploadPlan.self, from: Data(contentsOf:
            protectedRoot.appendingPathComponent(jobId).appendingPathComponent("plan.json")))
        let coordinator = InboxSendCoordinator(store: device, keys: keys,
                                               uploader: CloudUploader(transport: transport),
                                               sender: sender)
        await XCTAssertThrowsErrorAsync(try await coordinator.deliver(plan, token: "bearer")) {
            XCTAssertEqual($0 as? InboxSendFailure, .ownershipConflict)
        }
        XCTAssertEqual(transport.initCount, 0)
    }

    /// R1 blocker 1, model half: an unrecognised terminal beside a recorded
    /// object is never shown as a plain Send; Discard only, and it warns.
    func testARelaunchShowsAnUnrecognisedTerminalWithAnObjectAsDiscardOnlyAndWarns() async throws {
        let plan = try store.prepare(files: try selection(), accountId: "acct-1", burnAfterRead: false,
                                     ttl: UploadPurpose.deviceTaskTTLSeconds,
                                     target: PendingUploadTarget(deviceId: deviceID, keyId: keyID,
                                                                 keyGeneration: 4))
        let finalized = try store.fixtureFinalized(plan, storedId: "STORED0123456789")
        let url = store.planURL(for: finalized.jobId)
        var json = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        json["terminalOutcome"] = "archived-by-a-newer-build"
        try JSONSerialization.data(withJSONObject: json).write(to: url, options: .atomic)
        let (model, _) = await signedIn()
        model.refreshOutstanding()

        let item = try XCTUnwrap(model.items.first { $0.id == plan.jobId })
        XCTAssertEqual(item.activity, .stopped(.uploadUnavailable(.unrecognizedMayArrive)))
        XCTAssertEqual(InboxSendActions.offered(for: item), [.discard])
        XCTAssertTrue(InboxSendActions.warnsDeliveryMayStillArrive(.discard, for: item))
        XCTAssertEqual(sender.creates, [])
    }

    /// Relaunch: cards come from the durable record, with no request.
    func testARelaunchShowsAMarkedPlanAsUnconfirmedAndATerminalOneAsDiscardOnly() async throws {
        let marked = try store.prepare(files: try selection(), accountId: "acct-1", burnAfterRead: false,
                                       ttl: UploadPurpose.deviceTaskTTLSeconds,
                                       target: PendingUploadTarget(deviceId: deviceID, keyId: keyID,
                                                                   keyGeneration: 4))
        var m = try store.setUploadSession(id: "SESSIONMARKED001", chunkSize: 64 * 1024, for: marked)
        m = try store.markFinalizing(uploadId: "SESSIONMARKED001", for: m)
        let gone = try store.prepare(files: try selection(), accountId: "acct-1", burnAfterRead: false,
                                     ttl: UploadPurpose.deviceTaskTTLSeconds,
                                     target: PendingUploadTarget(deviceId: deviceID, keyId: keyID,
                                                                 keyGeneration: 4))
        var g = try store.setUploadSession(id: "SESSIONEXPIRED01", chunkSize: 64 * 1024, for: gone)
        g = try store.markFinalizing(uploadId: "SESSIONEXPIRED01", for: g)
        try store.recordTerminal(.expired, uploadId: "SESSIONEXPIRED01", for: g)
        let (model, _) = await signedIn()
        model.refreshOutstanding()

        let byID = Dictionary(uniqueKeysWithValues: model.items.map { ($0.id, $0) })
        let unconfirmed = try XCTUnwrap(byID[marked.jobId])
        XCTAssertEqual(unconfirmed.activity, .stopped(.uploadOutcomeUnknown))
        XCTAssertEqual(InboxSendActions.offered(for: unconfirmed), [.retry, .discard])
        XCTAssertFalse(InboxSendActions.warnsDeliveryMayStillArrive(.discard, for: unconfirmed),
                       "no create was sent, so nothing can arrive")
        let terminal = try XCTUnwrap(byID[gone.jobId])
        XCTAssertEqual(terminal.activity, .stopped(.uploadUnavailable(.expired)))
        XCTAssertEqual(InboxSendActions.offered(for: terminal), [.discard],
                       "Retry on a terminal upload would re-upload it")
        XCTAssertEqual(transport.initCount, 0)
        XCTAssertEqual(transport.recoveringFinalizes, [])
    }
}

// MARK: - swept tombstones release their content key

/// Key hygiene for the Device Inbox "lost finalize response" follow-up: a
/// Discard whose directory removal fails keeps its content key (the directory
/// still names it), and the launch sweep that later removes the retired
/// tombstone must remove that key too — nothing names the job afterwards.
/// Every other kind of entry keeps its key.
extension InboxSendModelTests {
    private var hygieneSharedRoot: URL { root.appendingPathComponent("PendingUploads") }
    private var hygieneProtectedRoot: URL {
        PendingUploadStore.protectedDeviceRoot(besides: hygieneSharedRoot)
    }
    private static let hygieneKey = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"

    private func hygieneStore(_ fm: FileManager) -> PendingUploadStore {
        PendingUploadStore(root: hygieneSharedRoot, fileManager: fm).protectedDeviceStore()
    }

    private func stagedDelivery(in store: PendingUploadStore) async throws -> PendingUploadPlan {
        let plan = try store.prepare(files: try selection(), accountId: "acct-1", burnAfterRead: false,
                                     ttl: UploadPurpose.deviceTaskTTLSeconds,
                                     target: PendingUploadTarget(deviceId: deviceID, keyId: keyID,
                                                                 keyGeneration: 4))
        try await awaitSave(plan.jobId)
        return plan
    }

    private func awaitSave(_ id: String) async throws {
        try await keys.save(id: id, keyB64url: Self.hygieneKey)
    }

    private func dirExists(_ root: URL, _ id: String) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent(id).path)
    }

    // (a) positive, store half: a retired owned tombstone the sweep removes is listed.
    func testKeyHygieneSweepListsARetiredOwnedTombstoneItRemoved() async throws {
        let store = hygieneStore(FileManager.default)
        let plan = try await stagedDelivery(in: store)
        _ = try store.markRetired(plan)

        XCTAssertEqual(store.sweepIncomplete(), [plan.jobId])
        XCTAssertFalse(dirExists(hygieneProtectedRoot, plan.jobId))
        XCTAssertEqual(store.sweepIncomplete(), [], "a directory already gone is not listed twice")
        XCTAssertEqual(PendingUploadStore(root: hygieneSharedRoot).sweepIncomplete(), [],
                       "an empty shared root lists nothing")
    }

    // (b) store half: a failed removal is not listed; the next successful one is.
    func testKeyHygieneSweepDoesNotListAFailedRemovalButListsTheRetry() async throws {
        let fm = RemovalFailingFileManager()
        let store = hygieneStore(fm)
        let plan = try await stagedDelivery(in: store)
        _ = try store.markRetired(plan)
        fm.failNextRemoval(of: store.jobURL(for: plan.jobId))

        XCTAssertEqual(store.sweepIncomplete(), [])
        XCTAssertEqual(fm.failures, 1)
        XCTAssertTrue(dirExists(hygieneProtectedRoot, plan.jobId))
        XCTAssertEqual(store.sweepIncomplete(), [plan.jobId])
        XCTAssertFalse(dirExists(hygieneProtectedRoot, plan.jobId))
    }

    // (a) positive, end to end: a normal Discard removes the key at once.
    func testKeyHygieneADiscardWhosePurgeSucceedsRemovesTheKey() async throws {
        let store = hygieneStore(FileManager.default)
        let plan = try await stagedDelivery(in: store)
        let coordinator = InboxSendCoordinator(store: store, keys: keys,
                                               uploader: CloudUploader(transport: transport),
                                               sender: sender)
        try await coordinator.discard(plan)

        XCTAssertFalse(dirExists(hygieneProtectedRoot, plan.jobId))
        let key = try await keys.key(for: plan.jobId)
        XCTAssertNil(key)
    }

    // (b) end to end: the traced sequence. Discard's purge fails -> key kept;
    // the next refresh sweeps the tombstone AND removes the key.
    func testKeyHygieneAFailedDiscardPurgeKeepsTheKeyUntilTheSweepRemovesBoth() async throws {
        let fm = RemovalFailingFileManager()
        let store = hygieneStore(fm)
        let plan = try await stagedDelivery(in: store)
        fm.failNextRemoval(of: store.jobURL(for: plan.jobId))
        let coordinator = InboxSendCoordinator(store: store, keys: keys,
                                               uploader: CloudUploader(transport: transport),
                                               sender: sender)
        try await coordinator.discard(plan)

        XCTAssertEqual(fm.failures, 1)
        XCTAssertTrue(dirExists(hygieneProtectedRoot, plan.jobId), "the purge was meant to fail")
        let kept = try await keys.key(for: plan.jobId)
        XCTAssertEqual(kept, Self.hygieneKey, "a key whose directory still exists was removed")

        supportOverride = PendingUploadSupport(store: store, keys: keys)
        let (model, _) = await signedIn()
        await model.sweptKeyRemoval?.value

        XCTAssertFalse(dirExists(hygieneProtectedRoot, plan.jobId))
        let after = try await keys.key(for: plan.jobId)
        XCTAssertNil(after, "the swept tombstone's key was orphaned")
        XCTAssertEqual(model.items, [])
    }

    // (b) end to end: the sweep's OWN removal fails too -> key kept; the next
    // refresh that succeeds removes it.
    func testKeyHygieneASweepWhoseRemovalFailsKeepsTheKeyForTheNextRefresh() async throws {
        let fm = RemovalFailingFileManager()
        let store = hygieneStore(fm)
        let plan = try await stagedDelivery(in: store)
        _ = try store.markRetired(plan)
        fm.failNextRemoval(of: store.jobURL(for: plan.jobId))

        supportOverride = PendingUploadSupport(store: store, keys: keys)
        let (model, _) = await signedIn()
        await model.sweptKeyRemoval?.value
        XCTAssertEqual(fm.failures, 1)
        XCTAssertTrue(dirExists(hygieneProtectedRoot, plan.jobId))
        let kept = try await keys.key(for: plan.jobId)
        XCTAssertEqual(kept, Self.hygieneKey)

        model.refreshOutstanding()
        await model.sweptKeyRemoval?.value
        XCTAssertFalse(dirExists(hygieneProtectedRoot, plan.jobId))
        let after = try await keys.key(for: plan.jobId)
        XCTAssertNil(after)
    }

    // (c) negative invariants: live, conflicting (retired, R2 shape),
    // unreadable, plan-less and finalized-share entries all keep their key.
    func testKeyHygieneTheSweepKeepsTheKeyOfEveryEntryItDoesNotRelease() async throws {
        let store = hygieneStore(FileManager.default)

        let live = try await stagedDelivery(in: store)

        // Conflict: a retired tombstone whose id the shared root also holds.
        let conflict = try await stagedDelivery(in: store)
        _ = try store.markRetired(conflict)
        try FileManager.default.createDirectory(at: hygieneSharedRoot, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: hygieneProtectedRoot.appendingPathComponent(conflict.jobId),
                                         to: hygieneSharedRoot.appendingPathComponent(conflict.jobId))
        XCTAssertEqual(store.ownership(of: conflict.jobId), .conflict)

        // Unreadable plan and plan-less directory, both with valid ids.
        let unreadable = "HYGIENEUNREAD001"
        let unreadableDir = hygieneProtectedRoot.appendingPathComponent(unreadable)
        try FileManager.default.createDirectory(at: unreadableDir, withIntermediateDirectories: true)
        try Data("{not a plan".utf8).write(to: unreadableDir.appendingPathComponent("plan.json"))
        try await awaitSave(unreadable)
        let planless = "HYGIENEPLANLES01"
        try FileManager.default.createDirectory(at: hygieneProtectedRoot.appendingPathComponent(planless),
                                                withIntermediateDirectories: true)
        try await awaitSave(planless)

        // A finalized share in the protected root: removed by the sweep, but
        // its pending key is not the sweep's to judge.
        let shareStaging = PendingUploadStore(root: root.appendingPathComponent("share-src"))
        let share = try shareStaging.prepare(files: try selection(), accountId: "acct-1",
                                             burnAfterRead: false, ttl: 3600)
        _ = try shareStaging.markFinalized(share, storedId: "STOREDSHARE00001")
        try FileManager.default.moveItem(at: shareStaging.jobURL(for: share.jobId),
                                         to: hygieneProtectedRoot.appendingPathComponent(share.jobId))
        try await awaitSave(share.jobId)

        supportOverride = PendingUploadSupport(store: store, keys: keys)
        let (model, _) = await signedIn()
        await model.sweptKeyRemoval?.value

        XCTAssertNil(model.sweptKeyRemoval, "no key removal should have been scheduled")
        XCTAssertFalse(dirExists(hygieneProtectedRoot, share.jobId), "the finalized share is still swept")
        for id in [live.jobId, conflict.jobId, unreadable, planless, share.jobId] {
            let key = try await keys.key(for: id)
            XCTAssertEqual(key, Self.hygieneKey, "the key of \(id) was removed")
        }
        for id in [live.jobId, conflict.jobId, unreadable, planless] {
            XCTAssertTrue(dirExists(hygieneProtectedRoot, id), "\(id) was deleted")
        }
        XCTAssertTrue(dirExists(hygieneSharedRoot, conflict.jobId), "the conflict's shared copy was deleted")
    }

    // (c) R2 unchanged: a conflicting job's Discard is refused and keeps both
    // copies and the key, and the next sweep does not release it either.
    func testKeyHygieneAConflictDiscardKeepsBothCopiesAndTheKey() async throws {
        let store = hygieneStore(FileManager.default)
        let plan = try await stagedDelivery(in: store)
        try FileManager.default.createDirectory(at: hygieneSharedRoot, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: hygieneProtectedRoot.appendingPathComponent(plan.jobId),
                                         to: hygieneSharedRoot.appendingPathComponent(plan.jobId))
        let coordinator = InboxSendCoordinator(store: store, keys: keys,
                                               uploader: CloudUploader(transport: transport),
                                               sender: sender)
        await XCTAssertThrowsErrorAsync(try await coordinator.discard(plan)) {
            XCTAssertEqual($0 as? InboxSendFailure, .ownershipConflict)
        }
        XCTAssertEqual(store.sweepIncomplete(), [])
        XCTAssertTrue(dirExists(hygieneProtectedRoot, plan.jobId))
        XCTAssertTrue(dirExists(hygieneSharedRoot, plan.jobId))
        let key = try await keys.key(for: plan.jobId)
        XCTAssertEqual(key, Self.hygieneKey)
    }

    // (c) the newer-version residual: a retired, exclusively owned tombstone —
    // the exact shape the sweep releases — whose plan declares a version this
    // build does not understand is neither listed nor deleted, and keeps its key.
    func testKeyHygieneTheSweepKeepsANewerVersionPlanAndItsKey() async throws {
        let store = hygieneStore(FileManager.default)
        let plan = try await stagedDelivery(in: store)
        _ = try store.markRetired(plan)

        let planFile = store.jobURL(for: plan.jobId).appendingPathComponent("plan.json")
        var document = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: planFile))
                                     as? [String: Any])
        XCTAssertEqual(document["version"] as? Int, PendingUploadPlan.currentVersion)
        XCTAssertEqual(document["retired"] as? Bool, true, "the fixture must be a real retired tombstone")
        document["version"] = PendingUploadPlan.currentVersion + 1
        try JSONSerialization.data(withJSONObject: document).write(to: planFile, options: .atomic)
        XCTAssertEqual(store.ownership(of: plan.jobId), .owned)

        XCTAssertEqual(store.sweepIncomplete(), [], "a newer-version plan was listed for key removal")
        XCTAssertTrue(dirExists(hygieneProtectedRoot, plan.jobId), "a newer-version plan was deleted")

        supportOverride = PendingUploadSupport(store: store, keys: keys)
        let (model, _) = await signedIn()
        await model.sweptKeyRemoval?.value

        XCTAssertNil(model.sweptKeyRemoval, "no key removal should have been scheduled")
        XCTAssertTrue(dirExists(hygieneProtectedRoot, plan.jobId), "the refresh sweep deleted it")
        let key = try await keys.key(for: plan.jobId)
        XCTAssertEqual(key, Self.hygieneKey, "the newer-version plan's key was removed")
    }
}
