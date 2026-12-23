import XCTest
@testable import RelayiumAppKit
@testable import RelayiumKit

/// R3-G at the model boundary: what the user is offered, and what is left on
/// disk afterwards.
///
/// The rules these pin are the ones a user can be harmed by if they drift:
/// nothing resumes without being asked, a failure keeps the job rather than
/// discarding the bytes, a finished upload leaves nothing recoverable behind,
/// and one account's pending job is never visible to another.
@MainActor
final class CloudUploadModelPendingTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("r3g-model-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - doubles

    /// Succeeds, and records whether a plan already existed when the server
    /// session was opened.
    private final class OKTransport: ResumableTransport, @unchecked Sendable {
        var onInit: (() -> Void)?
        private(set) var inits = 0
        private(set) var patches = 0
        func initUpload(header: [UInt8], purpose: UploadPurpose, burnAfterRead: Bool, ttl: Int,
                        size: Int, token: String) async throws -> (uploadId: String, chunkSize: Int) {
            inits += 1
            onInit?()
            return ("upload-1", 1 << 20)
        }
        func patchChunk(uploadId: String, bytes: Data, from: Int, to: Int,
                        total: Int, token: String,
                        onBytesSent: ((Int) -> Void)?) async throws -> PatchOutcome {
            patches += 1
            return .committed(received: to)
        }
        func uploadOffset(uploadId: String, token: String) async throws -> Int { 0 }
        func finalizeUpload(uploadId: String, token: String) async throws -> UploadResult {
            UploadResult(id: "stored-1", expiresAt: 99)
        }
    }

    /// The network dies part-way and never comes back. This is the case the
    /// whole slice exists for: the job must survive it.
    private final class DroppingTransport: ResumableTransport, @unchecked Sendable {
        private(set) var touched = false
        func initUpload(header: [UInt8], purpose: UploadPurpose, burnAfterRead: Bool, ttl: Int,
                        size: Int, token: String) async throws -> (uploadId: String, chunkSize: Int) {
            ("upload-1", 1 << 20)
        }
        func patchChunk(uploadId: String, bytes: Data, from: Int, to: Int,
                        total: Int, token: String,
                        onBytesSent: ((Int) -> Void)?) async throws -> PatchOutcome {
            touched = true
            throw CloudError.network
        }
        func uploadOffset(uploadId: String, token: String) async throws -> Int { throw CloudError.network }
        func finalizeUpload(uploadId: String, token: String) async throws -> UploadResult {
            throw CloudError.network
        }
    }

    /// A transport that must never be called — the auto-resume tripwire.
    private final class ForbiddenTransport: ResumableTransport, @unchecked Sendable {
        private(set) var calls = 0
        func initUpload(header: [UInt8], purpose: UploadPurpose, burnAfterRead: Bool, ttl: Int,
                        size: Int, token: String) async throws -> (uploadId: String, chunkSize: Int) {
            calls += 1
            return ("no", 1 << 20)
        }
        func patchChunk(uploadId: String, bytes: Data, from: Int, to: Int,
                        total: Int, token: String,
                        onBytesSent: ((Int) -> Void)?) async throws -> PatchOutcome {
            calls += 1
            return .committed(received: to)
        }
        func uploadOffset(uploadId: String, token: String) async throws -> Int { calls += 1; return 0 }
        func finalizeUpload(uploadId: String, token: String) async throws -> UploadResult {
            calls += 1
            return UploadResult(id: "no", expiresAt: 0)
        }
    }

    private actor FinalizeGate {
        private var continuation: CheckedContinuation<UploadResult, Never>?
        private(set) var entered = false

        func wait() async -> UploadResult {
            entered = true
            return await withCheckedContinuation { continuation = $0 }
        }

        func release() {
            continuation?.resume(returning: UploadResult(id: "stored-1", expiresAt: 99))
            continuation = nil
        }
    }

    private final class FinalizeGatedTransport: ResumableTransport, @unchecked Sendable {
        let gate = FinalizeGate()
        func initUpload(header: [UInt8], purpose: UploadPurpose, burnAfterRead: Bool, ttl: Int,
                        size: Int, token: String) async throws -> (uploadId: String, chunkSize: Int) {
            ("upload-1", 1 << 20)
        }
        func patchChunk(uploadId: String, bytes: Data, from: Int, to: Int,
                        total: Int, token: String,
                        onBytesSent: ((Int) -> Void)?) async throws -> PatchOutcome {
            .committed(received: to)
        }
        func uploadOffset(uploadId: String, token: String) async throws -> Int { 0 }
        func finalizeUpload(uploadId: String, token: String) async throws -> UploadResult {
            await gate.wait()
        }
    }

    /// A pending-key store whose delete always fails — the cleanup-failure path.
    private final class UndeletableKeyStore: StoredLinkKeyStore, @unchecked Sendable {
        private var keys: [String: String] = [:]
        func save(id: String, keyB64url: String) async throws { keys[id] = keyB64url }
        func key(for id: String) async throws -> String? { keys[id] }
        func remove(id: String) async throws { throw KeychainError.status(-25308) }
    }

    // MARK: - helpers

    private func makeStore() -> PendingUploadStore {
        PendingUploadStore(root: root.appendingPathComponent("PendingUploads"))
    }

    private func selection(_ bytes: [UInt8] = Array("payload".utf8)) throws -> [SelectedFile] {
        let url = root.appendingPathComponent("origin-\(UUID().uuidString).bin")
        try Data(bytes).write(to: url)
        return [SelectedFile(url: url, relativePath: "a.bin")]
    }

    private func makeModel(transport: ResumableTransport,
                           store: PendingUploadStore,
                           pendingKeys: StoredLinkKeyStore,
                           finalKeys: StoredLinkKeyStore) -> CloudUploadModel {
        let model = CloudUploadModel(uploader: CloudUploader(transport: transport),
                                     keyStore: finalKeys,
                                     origin: "https://relayium.com",
                                     pending: PendingUploadSupport(store: store, keys: pendingKeys))
        model.accountId = "acct-1"
        return model
    }

    // MARK: - staging precedes the server

    /// The bytes are ours before a session exists. If the order were reversed a
    /// crash between init and staging would leave a server session with nothing
    /// on this device able to feed it.
    func testTheJobIsStagedBeforeAnyServerSessionOpens() async throws {
        let store = makeStore()
        let transport = OKTransport()
        var planAtInit: PendingUploadPlan?
        transport.onInit = { planAtInit = store.plan(for: "acct-1") }

        let model = makeModel(transport: transport, store: store,
                              pendingKeys: InMemoryStoredLinkKeyStore(),
                              finalKeys: InMemoryStoredLinkKeyStore())
        model.pick(FileSelection(files: try selection(), emptyDirectories: []))
        model.start(token: "t")
        await model.task?.value

        XCTAssertNotNil(planAtInit, "the server session opened before the bytes were staged")
    }

    // MARK: - retention across failure

    /// A transient failure keeps the job. The user gets a choice, not a lost
    /// selection — and the staged bytes and pending key are still there to make
    /// that choice mean something.
    func testATransientFailureKeepsTheJobResumable() async throws {
        let store = makeStore()
        let pendingKeys = InMemoryStoredLinkKeyStore()
        let model = makeModel(transport: DroppingTransport(), store: store,
                              pendingKeys: pendingKeys, finalKeys: InMemoryStoredLinkKeyStore())
        model.pick(FileSelection(files: try selection(), emptyDirectories: []))
        model.start(token: "t")
        await model.task?.value

        guard case let .interrupted(files, _, message) = model.state else {
            return XCTFail("expected an interrupted job, got \(model.state)")
        }
        XCTAssertEqual(files, 1)
        XCTAssertNotNil(message, "the reason the upload stopped is part of the offer")

        let plan = try XCTUnwrap(store.plan(for: "acct-1"))
        XCTAssertEqual(plan.uploadId, "upload-1")
        XCTAssertEqual(plan.uploadChunkSize, 1 << 20,
                       "the init response's session parameters must survive the process")
        let survivingKey = try await pendingKeys.key(for: plan.jobId)
        XCTAssertNotNil(survivingKey, "the content key must survive with the job")
    }

    /// A new model in a new process finds the job and offers it — and touches
    /// the network not at all. Silent auto-resume would spend a user's data on
    /// an upload they may have abandoned deliberately.
    func testANewModelOffersTheJobAndNeverAutoResumes() async throws {
        let store = makeStore()
        let pendingKeys = InMemoryStoredLinkKeyStore()
        let first = makeModel(transport: DroppingTransport(), store: store,
                              pendingKeys: pendingKeys, finalKeys: InMemoryStoredLinkKeyStore())
        first.pick(FileSelection(files: try selection(), emptyDirectories: []))
        first.start(token: "t")
        await first.task?.value

        let forbidden = ForbiddenTransport()
        let reopened = makeModel(transport: forbidden, store: makeStore(),
                                 pendingKeys: pendingKeys, finalKeys: InMemoryStoredLinkKeyStore())
        reopened.recoverPendingJob(for: "acct-1")
        await reopened.recoveryTask?.value

        guard case .interrupted = reopened.state else {
            return XCTFail("a recovered job must be offered, got \(reopened.state)")
        }
        XCTAssertEqual(forbidden.calls, 0, "recovery contacted the server without being asked")
    }

    /// A crash can occur after the atomic plan write and before Keychain save.
    /// The bytes are then undecipherable; presenting Resume would be a promise
    /// the app cannot keep, so recovery removes the orphan instead.
    func testAPlanWithoutItsPendingKeyIsNeverOffered() async throws {
        let store = makeStore()
        let plan = try store.prepare(files: try selection(), accountId: "acct-1",
                                     burnAfterRead: false, ttl: 3600)
        let forbidden = ForbiddenTransport()
        let reopened = makeModel(transport: forbidden, store: makeStore(),
                                 pendingKeys: InMemoryStoredLinkKeyStore(),
                                 finalKeys: InMemoryStoredLinkKeyStore())

        reopened.recoverPendingJob(for: "acct-1")
        await reopened.recoveryTask?.value

        if case .interrupted = reopened.state {
            XCTFail("a job with no content key was offered for resume")
        }
        XCTAssertNil(store.plan(for: "acct-1"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.jobURL(for: plan.jobId).path))
        XCTAssertEqual(forbidden.calls, 0)
    }

    func testAPlanWithACorruptedPendingKeyIsNeverOffered() async throws {
        let store = makeStore()
        let plan = try store.prepare(files: try selection(), accountId: "acct-1",
                                     burnAfterRead: false, ttl: 3600)
        let keys = InMemoryStoredLinkKeyStore()
        try await keys.save(id: plan.jobId, keyB64url: "not-a-32-byte-key")
        let forbidden = ForbiddenTransport()
        let reopened = makeModel(transport: forbidden, store: makeStore(),
                                 pendingKeys: keys, finalKeys: InMemoryStoredLinkKeyStore())

        reopened.recoverPendingJob(for: "acct-1")
        await reopened.recoveryTask?.value

        if case .interrupted = reopened.state {
            XCTFail("a job with an unusable content key was offered for resume")
        }
        XCTAssertNil(store.plan(for: "acct-1"))
        let remainingKey = try await keys.key(for: plan.jobId)
        XCTAssertNil(remainingKey)
        XCTAssertEqual(forbidden.calls, 0)
    }

    func testAKeyCorruptedAfterRecoveryCannotLeaveAFalseResumeOffer() async throws {
        let store = makeStore()
        let pendingKeys = InMemoryStoredLinkKeyStore()
        let plan = try store.prepare(files: try selection(), accountId: "acct-1",
                                     burnAfterRead: false, ttl: 3600)
        try await pendingKeys.save(id: plan.jobId,
                                   keyB64url: encodeStoreKey(Array(repeating: 4, count: 32)))
        let model = makeModel(transport: ForbiddenTransport(), store: store,
                              pendingKeys: pendingKeys,
                              finalKeys: InMemoryStoredLinkKeyStore())
        model.recoverPendingJob(for: "acct-1")
        await model.recoveryTask?.value
        guard case .interrupted = model.state else {
            return XCTFail("the valid job was not offered")
        }

        try await pendingKeys.save(id: plan.jobId, keyB64url: "not-a-content-key")
        model.resume(token: "t")
        await model.task?.value

        guard case .failed = model.state else {
            return XCTFail("a corrupted key remained resumable")
        }
        XCTAssertNil(store.plan(for: "acct-1"))
        let remainingKey = try await pendingKeys.key(for: plan.jobId)
        XCTAssertNil(remainingKey)
    }

    func testPreparingIsBusyAndCanBeCancelledWithoutLeavingAJob() async throws {
        let store = makeStore()
        let model = makeModel(transport: OKTransport(), store: store,
                              pendingKeys: InMemoryStoredLinkKeyStore(),
                              finalKeys: InMemoryStoredLinkKeyStore())
        model.pick(FileSelection(files: try selection(), emptyDirectories: []))

        model.start(token: "t")
        guard case .preparing = model.state else {
            return XCTFail("start did not enter the preparation state synchronously")
        }
        XCTAssertTrue(model.isBusy)
        let running = model.task
        model.cancel()
        await running?.value

        XCTAssertFalse(model.isBusy)
        XCTAssertNil(store.plan(for: "acct-1"))
    }

    func testARecoveryRefreshNeverReplacesAnExistingSelection() async throws {
        let store = makeStore()
        let keys = InMemoryStoredLinkKeyStore()
        let pendingPlan = try store.prepare(files: try selection([9, 9]), accountId: "acct-1",
                                            burnAfterRead: false, ttl: 3600)
        try await keys.save(id: pendingPlan.jobId,
                            keyB64url: encodeStoreKey(Array(repeating: 4, count: 32)))
        let model = makeModel(transport: ForbiddenTransport(), store: store,
                              pendingKeys: keys, finalKeys: InMemoryStoredLinkKeyStore())
        model.pick(FileSelection(files: try selection([1, 2, 3]), emptyDirectories: []))

        model.recoverPendingJob(for: "acct-1")

        guard case .picked = model.state else {
            return XCTFail("an account refresh replaced the user's current selection")
        }
        XCTAssertNil(model.recoveryTask)
        XCTAssertEqual(store.plan(for: "acct-1")?.jobId, pendingPlan.jobId)
    }

    // MARK: - the explicit choices

    func testResumeFinishesTheJobAndClearsEverythingItLeftBehind() async throws {
        let store = makeStore()
        let pendingKeys = InMemoryStoredLinkKeyStore()
        let finalKeys = InMemoryStoredLinkKeyStore()

        let first = makeModel(transport: DroppingTransport(), store: store,
                              pendingKeys: pendingKeys, finalKeys: finalKeys)
        first.pick(FileSelection(files: try selection(), emptyDirectories: []))
        first.start(token: "t")
        await first.task?.value
        let jobId = try XCTUnwrap(store.plan(for: "acct-1")).jobId
        let stagedKey = try await pendingKeys.key(for: jobId)

        let reopened = makeModel(transport: OKTransport(), store: makeStore(),
                                 pendingKeys: pendingKeys, finalKeys: finalKeys)
        reopened.recoverPendingJob(for: "acct-1")
        await reopened.recoveryTask?.value
        reopened.resume(token: "t")
        await reopened.task?.value

        guard case let .done(link, _, keyWarning, _) = reopened.state else {
            return XCTFail("expected a finished upload, got \(reopened.state)")
        }
        XCTAssertNil(keyWarning)
        // The key that opens the object is the one the job was staged with.
        let promoted = try await finalKeys.key(for: "stored-1")
        XCTAssertEqual(promoted, stagedKey)
        XCTAssertTrue(link.contains("stored-1"))
        // Nothing recoverable is left: no plan, no staged bytes, no pending key.
        XCTAssertNil(store.plan(for: "acct-1"))
        XCTAssertNil(makeStore().plan(for: "acct-1"))
        let leftoverKey = try await pendingKeys.key(for: jobId)
        XCTAssertNil(leftoverKey)
        XCTAssertNil(reopened.cleanupWarning)
    }

    func testDiscardRemovesTheJobAndItsKey() async throws {
        let store = makeStore()
        let pendingKeys = InMemoryStoredLinkKeyStore()
        let model = makeModel(transport: DroppingTransport(), store: store,
                              pendingKeys: pendingKeys, finalKeys: InMemoryStoredLinkKeyStore())
        model.pick(FileSelection(files: try selection(), emptyDirectories: []))
        model.start(token: "t")
        await model.task?.value
        let jobId = try XCTUnwrap(store.plan(for: "acct-1")).jobId

        model.discardPendingJob()
        await model.cleanupTask?.value

        XCTAssertNil(store.plan(for: "acct-1"))
        let discardedKey = try await pendingKeys.key(for: jobId)
        XCTAssertNil(discardedKey)
        if case .interrupted = model.state { XCTFail("discard left the job on screen") }
    }

    // MARK: - completion is not repeatable

    /// The dangerous case: the server has the object, and cleanup fails. The
    /// upload must NOT come back as a resumable job on the next launch — that
    /// would upload the same bytes again and bill the user twice for one file.
    /// The failure is said out loud instead.
    func testAFinalizedJobIsNeverOfferedAgainEvenIfCleanupFails() async throws {
        let store = makeStore()
        let pendingKeys = UndeletableKeyStore()
        let model = makeModel(transport: OKTransport(), store: store,
                              pendingKeys: pendingKeys, finalKeys: InMemoryStoredLinkKeyStore())
        model.pick(FileSelection(files: try selection(), emptyDirectories: []))
        model.start(token: "t")
        await model.task?.value

        guard case .done = model.state else {
            return XCTFail("the upload itself succeeded, got \(model.state)")
        }
        XCTAssertNotNil(model.cleanupWarning, "a cleanup failure must be stated, not swallowed")

        let reopened = makeModel(transport: ForbiddenTransport(), store: makeStore(),
                                 pendingKeys: pendingKeys, finalKeys: InMemoryStoredLinkKeyStore())
        reopened.recoverPendingJob(for: "acct-1")
        await reopened.recoveryTask?.value
        if case .interrupted = reopened.state {
            XCTFail("a finalized upload was offered for resume — it would be uploaded twice")
        }
    }

    /// Cancel normally wins at the check immediately before finalize. If the
    /// request was already in flight, however, a successful server response is
    /// a completed object, not an interrupted upload. Keep the link visible as
    /// long as this same job still owns the screen.
    func testCancelRacingAnInFlightFinalizeShowsTheCompletedLink() async throws {
        let store = makeStore()
        let transport = FinalizeGatedTransport()
        let model = makeModel(transport: transport, store: store,
                              pendingKeys: InMemoryStoredLinkKeyStore(),
                              finalKeys: InMemoryStoredLinkKeyStore())
        model.pick(FileSelection(files: try selection(), emptyDirectories: []))
        model.start(token: "t")
        let running = model.task
        while !(await transport.gate.entered) { await Task.yield() }

        model.cancel()
        guard case .interrupted = model.state else {
            return XCTFail("cancel did not pause the staged job")
        }
        await transport.gate.release()
        await running?.value

        guard case let .done(link, _, _, _) = model.state else {
            return XCTFail("a server-completed upload was left as interrupted: \(model.state)")
        }
        XCTAssertTrue(link.contains("stored-1"))
        XCTAssertNil(store.plan(for: "acct-1"))
    }

    // MARK: - account isolation

    func testOnlyTheMatchingReadyAccountRecoversTheJob() async throws {
        let store = makeStore()
        let pendingKeys = InMemoryStoredLinkKeyStore()
        let model = makeModel(transport: DroppingTransport(), store: store,
                              pendingKeys: pendingKeys, finalKeys: InMemoryStoredLinkKeyStore())
        model.pick(FileSelection(files: try selection(), emptyDirectories: []))
        model.start(token: "t")
        await model.task?.value

        let other = makeModel(transport: ForbiddenTransport(), store: makeStore(),
                              pendingKeys: pendingKeys, finalKeys: InMemoryStoredLinkKeyStore())
        other.accountId = "acct-2"
        other.recoverPendingJob(for: "acct-2")
        await other.recoveryTask?.value
        if case .interrupted = other.state { XCTFail("another account was shown this job") }

        // Signed out entirely: no account, nothing offered.
        let signedOut = makeModel(transport: ForbiddenTransport(), store: makeStore(),
                                  pendingKeys: pendingKeys, finalKeys: InMemoryStoredLinkKeyStore())
        signedOut.accountId = nil
        signedOut.recoverPendingJob(for: nil)
        await signedOut.recoveryTask?.value
        if case .interrupted = signedOut.state { XCTFail("a signed-out app was shown a pending job") }
    }

    /// Sign-out and account switch hide the job SYNCHRONOUSLY — before any
    /// await — and then remove it. A job that stayed on screen for one runloop
    /// turn after the account left is a job the next account can see.
    func testAnAccountChangeHidesTheJobSynchronouslyAndPurgesIt() async throws {
        let store = makeStore()
        let pendingKeys = InMemoryStoredLinkKeyStore()
        let model = makeModel(transport: DroppingTransport(), store: store,
                              pendingKeys: pendingKeys, finalKeys: InMemoryStoredLinkKeyStore())
        model.pick(FileSelection(files: try selection(), emptyDirectories: []))
        model.start(token: "t")
        await model.task?.value
        let jobId = try XCTUnwrap(store.plan(for: "acct-1")).jobId
        guard case .interrupted = model.state else { return XCTFail("expected an interrupted job") }

        model.purgePendingJob()

        if case .interrupted = model.state { XCTFail("the job survived the account leaving") }
        await model.cleanupTask?.value
        XCTAssertNil(store.plan(for: "acct-1"))
        let purgedKey = try await pendingKeys.key(for: jobId)
        XCTAssertNil(purgedKey)
    }

    func testAnAccountLeavingBeforeRecoveryAdoptsThePlanStillPurgesIt() async throws {
        let store = makeStore()
        let pendingKeys = InMemoryStoredLinkKeyStore()
        let plan = try store.prepare(files: try selection(), accountId: "acct-1",
                                     burnAfterRead: false, ttl: 3600)
        try await pendingKeys.save(id: plan.jobId,
                                   keyB64url: encodeStoreKey(Array(repeating: 4, count: 32)))
        let model = makeModel(transport: ForbiddenTransport(), store: store,
                              pendingKeys: pendingKeys,
                              finalKeys: InMemoryStoredLinkKeyStore())

        // `job` is deliberately still nil: this is the account-switch window
        // before a recovery scan has adopted the on-disk plan.
        model.purgePendingJob()
        await model.cleanupTask?.value

        XCTAssertNil(store.plan(for: "acct-1"))
        let remainingKey = try await pendingKeys.key(for: plan.jobId)
        XCTAssertNil(remainingKey)
        XCTAssertNil(model.accountId)
        if case .interrupted = model.state {
            XCTFail("an undisplayed outgoing-account job became visible")
        }
    }

    /// A late callback from a superseded attempt must not repaint a screen the
    /// user has moved past — the same generation rule the rest of this model
    /// already lives by, now covering the recovery states.
    func testAStaleRecoveryCallbackRepaintsNothing() async throws {
        let store = makeStore()
        let model = makeModel(transport: DroppingTransport(), store: store,
                              pendingKeys: InMemoryStoredLinkKeyStore(),
                              finalKeys: InMemoryStoredLinkKeyStore())
        model.pick(FileSelection(files: try selection(), emptyDirectories: []))
        model.start(token: "t")
        await model.task?.value
        guard case .interrupted = model.state else { return XCTFail("expected an interrupted job") }

        let stale = model.currentGeneration
        model.discardPendingJob()          // bumps the generation
        model.report(sent: 5, total: 10, g: stale)

        if case .uploading = model.state { XCTFail("a superseded attempt repainted the screen") }
    }
}

// MARK: - the shared-root sweep releases dead content keys

/// Recovery's launch sweep removes the pending key of every job the sweep
/// itself removed and listed — a retired share, or one whose staged bytes are
/// gone — and of no other. Keys are never enumerated.
extension CloudUploadModelPendingTests {
    private var sharedRoot: URL { root.appendingPathComponent("PendingUploads") }
    private var protectedRoot: URL { PendingUploadStore.protectedDeviceRoot(besides: sharedRoot) }
    private static let hygieneKey = encodeStoreKey(Array(repeating: 4, count: 32))

    private func stagedShare(in store: PendingUploadStore,
                             keys: StoredLinkKeyStore) async throws -> PendingUploadPlan {
        let plan = try store.prepare(files: try selection(), accountId: "acct-1",
                                     burnAfterRead: false, ttl: 3600)
        try await keys.save(id: plan.jobId, keyB64url: Self.hygieneKey)
        return plan
    }

    /// A `FileManager` whose removal of one armed path parks until released,
    /// so a test can supersede recovery while its sweep is mid-removal.
    private final class GatedRemovalFileManager: FileManager, @unchecked Sendable {
        private let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var gated: String?

        /// Blocks the calling thread; call it off the main actor.
        func waitUntilEntered(seconds: Int) -> Bool {
            entered.wait(timeout: .now() + .seconds(seconds)) == .success
        }

        func gate(_ url: URL) {
            lock.lock(); defer { lock.unlock() }
            gated = url.standardizedFileURL.path
        }

        override func removeItem(at url: URL) throws {
            lock.lock()
            let hit = gated == url.standardizedFileURL.path
            if hit { gated = nil }
            lock.unlock()
            if hit {
                entered.signal()
                release.wait()
            }
            try super.removeItem(at: url)
        }
    }

    // M1
    func testRecoveryRemovesTheKeyOfARetiredShareTheSweepRemoved() async throws {
        let store = makeStore()
        let keys = InMemoryStoredLinkKeyStore()
        let plan = try await stagedShare(in: store, keys: keys)
        _ = try store.markRetired(plan)

        let model = makeModel(transport: ForbiddenTransport(), store: makeStore(),
                              pendingKeys: keys, finalKeys: InMemoryStoredLinkKeyStore())
        model.recoverPendingJob(for: "acct-1")
        await model.recoveryTask?.value

        XCTAssertFalse(FileManager.default.fileExists(atPath: store.jobURL(for: plan.jobId).path))
        let key = try await keys.key(for: plan.jobId)
        XCTAssertNil(key, "the swept tombstone's pending key was orphaned")
    }

    // M2
    func testRecoveryKeepsTheKeyOfEveryEntryTheSweepDoesNotRelease() async throws {
        let store = makeStore()
        let keys = InMemoryStoredLinkKeyStore()

        let live = try await stagedShare(in: store, keys: keys)

        let finalized = try await stagedShare(in: store, keys: keys)
        _ = try store.markFinalized(finalized, storedId: "STOREDSHARE00001")

        let unreadable = "SHAREDUNREAD0001"
        let unreadableDir = sharedRoot.appendingPathComponent(unreadable)
        try FileManager.default.createDirectory(at: unreadableDir, withIntermediateDirectories: true)
        try Data("{not a plan".utf8).write(to: unreadableDir.appendingPathComponent("plan.json"))
        try await keys.save(id: unreadable, keyB64url: Self.hygieneKey)

        let planless = "SHAREDPLANLESS01"
        try FileManager.default.createDirectory(at: sharedRoot.appendingPathComponent(planless),
                                                withIntermediateDirectories: true)
        try await keys.save(id: planless, keyB64url: Self.hygieneKey)

        let newer = try await stagedShare(in: store, keys: keys)
        _ = try store.markRetired(newer)
        let planFile = store.planURL(for: newer.jobId)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: planFile))
            as? [String: Any])
        json["version"] = PendingUploadPlan.currentVersion + 1
        try JSONSerialization.data(withJSONObject: json).write(to: planFile, options: .atomic)

        // Collision: a retired share whose id the protected root also holds.
        let collision = try await stagedShare(in: store, keys: keys)
        _ = try store.markRetired(collision)
        try FileManager.default.createDirectory(at: protectedRoot, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: store.jobURL(for: collision.jobId),
                                         to: protectedRoot.appendingPathComponent(collision.jobId))

        let forbidden = ForbiddenTransport()
        let linkKeys = InMemoryStoredLinkKeyStore()
        let model = makeModel(transport: forbidden, store: makeStore(),
                              pendingKeys: keys, finalKeys: linkKeys)
        model.recoverPendingJob(for: "acct-1")
        await model.recoveryTask?.value

        for id in [live.jobId, unreadable, planless, newer.jobId, collision.jobId] {
            let key = try await keys.key(for: id)
            XCTAssertEqual(key, Self.hygieneKey, "the key of \(id) was removed")
        }
        // The finalized share's pending key goes only because its link key was
        // salvaged first (S1–S7 below pin that path in detail).
        let salvaged = try await linkKeys.key(for: "STOREDSHARE00001")
        XCTAssertEqual(salvaged, Self.hygieneKey, "the finalized share's link key was not salvaged")
        guard case .interrupted = model.state else {
            return XCTFail("the live share must still be offered, got \(model.state)")
        }
        XCTAssertEqual(store.plan(for: "acct-1")?.jobId, live.jobId)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: protectedRoot.appendingPathComponent(collision.jobId).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.jobURL(for: collision.jobId).path),
                      "the shared copy of a conflict was deleted (R2)")
        XCTAssertEqual(forbidden.calls, 0)
    }

    // M4
    func testRecoveryKeepsAConflictingSharedCopyAndItsKeyButNeverOffersIt() async throws {
        let store = makeStore()
        let keys = InMemoryStoredLinkKeyStore()

        // A retired share and an unreadable entry, each with a protected twin.
        let retired = try await stagedShare(in: store, keys: keys)
        _ = try store.markRetired(retired)
        let unreadable = "SHAREDUNREAD0001"
        let unreadableDir = sharedRoot.appendingPathComponent(unreadable)
        try FileManager.default.createDirectory(at: unreadableDir, withIntermediateDirectories: true)
        try Data("{not a plan".utf8).write(to: unreadableDir.appendingPathComponent("plan.json"))
        try await keys.save(id: unreadable, keyB64url: Self.hygieneKey)
        try FileManager.default.createDirectory(at: protectedRoot, withIntermediateDirectories: true)
        for id in [retired.jobId, unreadable] {
            try FileManager.default.copyItem(at: sharedRoot.appendingPathComponent(id),
                                             to: protectedRoot.appendingPathComponent(id))
        }

        let forbidden = ForbiddenTransport()
        let model = makeModel(transport: forbidden, store: makeStore(),
                              pendingKeys: keys, finalKeys: InMemoryStoredLinkKeyStore())
        model.recoverPendingJob(for: "acct-1")
        await model.recoveryTask?.value

        for id in [retired.jobId, unreadable] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: sharedRoot.appendingPathComponent(id).path),
                          "the shared copy of conflict \(id) was deleted (R2)")
            let key = try await keys.key(for: id)
            XCTAssertEqual(key, Self.hygieneKey, "the key of conflict \(id) was removed")
        }
        // `plan(for:)` offers only a readable, valid, non-retired, unfinalized
        // share with its staged bytes: the retained copies are neither.
        guard case .idle = model.state else {
            return XCTFail("a retained conflicting copy was offered, got \(model.state)")
        }
        XCTAssertNil(store.plan(for: "acct-1"))
        XCTAssertEqual(forbidden.calls, 0)
    }

    // M3
    func testASupersededRecoveryStillRemovesTheKeysItsSweepReleased() async throws {
        let fm = GatedRemovalFileManager()
        let store = PendingUploadStore(root: sharedRoot, fileManager: fm)
        let keys = InMemoryStoredLinkKeyStore()
        let plan = try await stagedShare(in: store, keys: keys)
        _ = try store.markRetired(plan)
        fm.gate(store.jobURL(for: plan.jobId))

        let model = makeModel(transport: ForbiddenTransport(), store: store,
                              pendingKeys: keys, finalKeys: InMemoryStoredLinkKeyStore())
        model.recoverPendingJob(for: "acct-1")
        let recovery = try XCTUnwrap(model.recoveryTask)

        // Wait, off the main actor, until the sweep is inside the removal.
        let reached = await Task.detached { fm.waitUntilEntered(seconds: 30) }.value
        guard reached else {
            fm.release.signal()
            return XCTFail("the sweep never reached the gated removal")
        }
        let before = model.currentGeneration
        model.cancel()                       // cancels recovery and bumps the generation
        XCTAssertNotEqual(model.currentGeneration, before)
        fm.release.signal()
        await recovery.value

        XCTAssertFalse(FileManager.default.fileExists(atPath: store.jobURL(for: plan.jobId).path))
        let key = try await keys.key(for: plan.jobId)
        XCTAssertNil(key, "a superseded recovery dropped the ids its sweep released")
    }
}

// MARK: - d2 salvage: a finalized share's link key is filed before its job goes

/// `completed()` marks the plan finalized before it saves the stored-link key,
/// so a crash in between leaves the pending key as the only copy of the key
/// that opens the link. Recovery files it under the stored-object id — or
/// proves it already is — before the job directory and the pending key go.
extension CloudUploadModelPendingTests {
    private static let storedId = "STOREDSHARE00001"
    private static let otherKey = encodeStoreKey(Array(repeating: 5, count: 32))

    /// A finalized share in the shared root, its pending key saved unless
    /// `withPendingKey` is false.
    private func finalizedShare(in store: PendingUploadStore, keys: StoredLinkKeyStore,
                                withPendingKey: Bool = true) async throws -> PendingUploadPlan {
        let plan = try await stagedShare(in: store, keys: keys)
        _ = try store.markFinalized(plan, storedId: Self.storedId)
        if !withPendingKey { try await keys.remove(id: plan.jobId) }
        return plan
    }

    private func recover(store: PendingUploadStore, pendingKeys: StoredLinkKeyStore,
                         linkKeys: StoredLinkKeyStore) async -> CloudUploadModel {
        let model = makeModel(transport: ForbiddenTransport(), store: store,
                              pendingKeys: pendingKeys, finalKeys: linkKeys)
        model.recoverPendingJob(for: "acct-1")
        await model.recoveryTask?.value
        return model
    }

    private func dirExists(_ store: PendingUploadStore, _ plan: PendingUploadPlan) -> Bool {
        FileManager.default.fileExists(atPath: store.jobURL(for: plan.jobId).path)
    }

    // S1
    func testRecoverySalvagesTheLinkKeyOfAFinalizedShareBeforeRemovingIt() async throws {
        let store = makeStore()
        let keys = InMemoryStoredLinkKeyStore()
        let linkKeys = InMemoryStoredLinkKeyStore()
        let plan = try await finalizedShare(in: store, keys: keys)

        let model = await recover(store: makeStore(), pendingKeys: keys, linkKeys: linkKeys)

        let link = try await linkKeys.key(for: Self.storedId)
        XCTAssertEqual(link, Self.hygieneKey, "the only copy of the link key was not salvaged")
        XCTAssertFalse(dirExists(store, plan), "the salvaged job was left behind")
        let pendingKey = try await keys.key(for: plan.jobId)
        XCTAssertNil(pendingKey, "the dead pending key was left behind")
        guard case .idle = model.state else { return XCTFail("got \(model.state)") }
    }

    // S2
    func testRecoveryRemovesAFinalizedShareWhoseLinkKeyIsAlreadyEqual() async throws {
        let store = makeStore()
        let keys = InMemoryStoredLinkKeyStore()
        let linkKeys = InMemoryStoredLinkKeyStore()
        let plan = try await finalizedShare(in: store, keys: keys)
        try await linkKeys.save(id: Self.storedId, keyB64url: Self.hygieneKey)

        _ = await recover(store: makeStore(), pendingKeys: keys, linkKeys: linkKeys)

        let link = try await linkKeys.key(for: Self.storedId)
        XCTAssertEqual(link, Self.hygieneKey)
        XCTAssertFalse(dirExists(store, plan))
        let pendingKey = try await keys.key(for: plan.jobId)
        XCTAssertNil(pendingKey)
    }

    // S3
    func testRecoveryKeepsEverythingWhenTheLinkKeyDiffersFromThePendingKey() async throws {
        let store = makeStore()
        let keys = InMemoryStoredLinkKeyStore()
        let linkKeys = InMemoryStoredLinkKeyStore()
        let plan = try await finalizedShare(in: store, keys: keys)
        try await linkKeys.save(id: Self.storedId, keyB64url: Self.otherKey)

        _ = await recover(store: makeStore(), pendingKeys: keys, linkKeys: linkKeys)

        let link = try await linkKeys.key(for: Self.storedId)
        XCTAssertEqual(link, Self.otherKey, "a differing link key was overwritten")
        XCTAssertTrue(dirExists(store, plan), "an ambiguous finalized share was deleted")
        let pendingKey = try await keys.key(for: plan.jobId)
        XCTAssertEqual(pendingKey, Self.hygieneKey, "an ambiguous pending key was removed")
        // The surfaced condition, and it holds on every later launch.
        let outcome = await CloudUploadModel.salvageFinalizedShare(
            FinalizedShareEntry(jobId: plan.jobId, storedId: Self.storedId),
            pending: PendingUploadSupport(store: makeStore(), keys: keys), linkKeys: linkKeys)
        XCTAssertEqual(outcome, .conflict)
        XCTAssertTrue(dirExists(store, plan))
    }

    // S4
    func testAFinalizedShareWithoutAPendingKeyIsStillRemoved() async throws {
        let store = makeStore()
        let keys = InMemoryStoredLinkKeyStore()
        let linkKeys = InMemoryStoredLinkKeyStore()
        let plan = try await finalizedShare(in: store, keys: keys, withPendingKey: false)

        _ = await recover(store: makeStore(), pendingKeys: keys, linkKeys: linkKeys)

        XCTAssertFalse(dirExists(store, plan), "today's removal of a keyless finalized share changed")
        let link = try await linkKeys.key(for: Self.storedId)
        XCTAssertNil(link, "a link key was invented without a pending key")
    }

    // S5
    func testAFinalizedShareWithAProtectedTwinIsUntouched() async throws {
        let store = makeStore()
        let keys = InMemoryStoredLinkKeyStore()
        let linkKeys = InMemoryStoredLinkKeyStore()
        let plan = try await finalizedShare(in: store, keys: keys)
        try FileManager.default.createDirectory(at: protectedRoot, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: store.jobURL(for: plan.jobId),
                                         to: protectedRoot.appendingPathComponent(plan.jobId))

        _ = await recover(store: makeStore(), pendingKeys: keys, linkKeys: linkKeys)

        XCTAssertTrue(dirExists(store, plan), "the shared copy of a conflict was deleted (R2)")
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: protectedRoot.appendingPathComponent(plan.jobId).path))
        let pendingKey = try await keys.key(for: plan.jobId)
        XCTAssertEqual(pendingKey, Self.hygieneKey, "the id-filed key of a conflict was removed")
        let link = try await linkKeys.key(for: Self.storedId)
        XCTAssertNil(link, "a conflict was acted on (R2)")
    }

    // S6
    func testSalvageIsIdempotentAcrossAnInterruptedFirstLaunch() async throws {
        let fm = RemovalFailingFileManager()
        let store = PendingUploadStore(root: sharedRoot, fileManager: fm)
        let keys = InMemoryStoredLinkKeyStore()
        let linkKeys = InMemoryStoredLinkKeyStore()
        let plan = try await finalizedShare(in: store, keys: keys)
        fm.failNextRemoval(of: store.jobURL(for: plan.jobId))

        // First launch: the key is filed, the directory refuses to go, so the
        // pending key — which still names it — stays too.
        _ = await recover(store: store, pendingKeys: keys, linkKeys: linkKeys)
        XCTAssertEqual(fm.failures, 1)
        let firstLink = try await linkKeys.key(for: Self.storedId)
        XCTAssertEqual(firstLink, Self.hygieneKey)
        XCTAssertTrue(dirExists(store, plan))
        let firstPending = try await keys.key(for: plan.jobId)
        XCTAssertEqual(firstPending, Self.hygieneKey)

        // Second launch finishes it; a third finds nothing to do.
        _ = await recover(store: store, pendingKeys: keys, linkKeys: linkKeys)
        _ = await recover(store: store, pendingKeys: keys, linkKeys: linkKeys)
        let link = try await linkKeys.key(for: Self.storedId)
        XCTAssertEqual(link, Self.hygieneKey)
        XCTAssertFalse(dirExists(store, plan))
        let pendingKey = try await keys.key(for: plan.jobId)
        XCTAssertNil(pendingKey)
    }

    // S7
    func testASupersededRecoveryStillCompletesTheSalvage() async throws {
        let fm = GatedRemovalFileManager()
        let store = PendingUploadStore(root: sharedRoot, fileManager: fm)
        let keys = InMemoryStoredLinkKeyStore()
        let linkKeys = InMemoryStoredLinkKeyStore()
        let plan = try await finalizedShare(in: store, keys: keys)
        // Park the sweep on another entry, so recovery is superseded BEFORE the
        // salvage has started.
        let retired = try await stagedShare(in: store, keys: keys)
        _ = try store.markRetired(retired)
        fm.gate(store.jobURL(for: retired.jobId))

        let model = makeModel(transport: ForbiddenTransport(), store: store,
                              pendingKeys: keys, finalKeys: linkKeys)
        model.recoverPendingJob(for: "acct-1")
        let recovery = try XCTUnwrap(model.recoveryTask)
        let reached = await Task.detached { fm.waitUntilEntered(seconds: 30) }.value
        guard reached else {
            fm.release.signal()
            return XCTFail("the sweep never reached the gated removal")
        }
        model.cancel()
        fm.release.signal()
        await recovery.value

        let link = try await linkKeys.key(for: Self.storedId)
        XCTAssertEqual(link, Self.hygieneKey, "a superseded recovery abandoned the salvage")
        XCTAssertFalse(dirExists(store, plan))
        let pendingKey = try await keys.key(for: plan.jobId)
        XCTAssertNil(pendingKey)
    }
}

// MARK: - Discard of a live share that became a conflict (R2)

extension CloudUploadModelPendingTests {
    /// Recover a live share onto the screen, then optionally give it a
    /// protected twin — the conflict appearing after the job is displayed, the
    /// only way Discard can reach one (`plan(for:)` never offers it).
    private func displayedShare(twin: Bool)
        async throws -> (CloudUploadModel, PendingUploadPlan, InMemoryStoredLinkKeyStore) {
        let store = makeStore()
        let keys = InMemoryStoredLinkKeyStore()
        let plan = try await stagedShare(in: store, keys: keys)
        let model = makeModel(transport: ForbiddenTransport(), store: store,
                              pendingKeys: keys, finalKeys: InMemoryStoredLinkKeyStore())
        model.recoverPendingJob(for: "acct-1")
        await model.recoveryTask?.value
        guard case .interrupted = model.state else {
            XCTFail("precondition: the live share must be offered, got \(model.state)")
            return (model, plan, keys)
        }
        if twin {
            try FileManager.default.createDirectory(at: protectedRoot, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: sharedRoot.appendingPathComponent(plan.jobId),
                                             to: protectedRoot.appendingPathComponent(plan.jobId))
        }
        return (model, plan, keys)
    }

    func testDiscardOfALiveShareWithAProtectedTwinIsRefusedAndKeepsEverything() async throws {
        let (model, plan, keys) = try await displayedShare(twin: true)
        let planFile = sharedRoot.appendingPathComponent(plan.jobId).appendingPathComponent("plan.json")
        let before = try Data(contentsOf: planFile)

        model.discardPendingJob()
        await model.cleanupTask?.value

        XCTAssertEqual(model.cleanupWarning, L10n.t(.sendErrorOwnershipConflict),
                       "the refusal was not surfaced")
        XCTAssertEqual(try Data(contentsOf: planFile), before, "the conflicting shared plan was tombstoned")
        XCTAssertTrue(FileManager.default.fileExists(atPath: protectedRoot.appendingPathComponent(plan.jobId).path))
        let key = try await keys.key(for: plan.jobId)
        XCTAssertEqual(key, Self.hygieneKey, "the id-filed key of a conflict was removed")
        if case .interrupted = model.state { XCTFail("a refused conflict stayed resumable on screen") }
        XCTAssertNil(makeStore().plan(for: "acct-1"))
        XCTAssertEqual(makeStore().protectedDeviceStore().ownershipConflicts(), [plan.jobId])
    }

    func testDiscardOfALiveShareWithoutATwinStillCleansUp() async throws {
        let (model, plan, keys) = try await displayedShare(twin: false)

        model.discardPendingJob()
        await model.cleanupTask?.value

        XCTAssertNil(model.cleanupWarning)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sharedRoot.appendingPathComponent(plan.jobId).path))
        let key = try await keys.key(for: plan.jobId)
        XCTAssertNil(key)
    }
}
