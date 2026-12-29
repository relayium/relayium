import XCTest
@testable import RelayiumKit
@testable import RelayiumAppKit

final class CollectionManagementTests: XCTestCase {
    private let policy = CollectionPage.Policy(enabled: true, links: 1, files: 5, bytes: 10_000_000,
                                               submissions: 5, hours: 24)

    func testDraftHonorsLimitsAndUTF8Password() {
        var draft = CollectionDraft(policy: policy)
        XCTAssertFalse(draft.valid(policy))
        draft.title = "Photos"
        XCTAssertTrue(draft.valid(policy))
        draft.password = "12345"
        XCTAssertFalse(draft.valid(policy))
        draft.password = "测试"
        XCTAssertTrue(draft.valid(policy))
        draft.password = String(repeating: "字", count: 25)
        XCTAssertFalse(draft.valid(policy))
        draft.password = ""
        draft.hours = 25
        XCTAssertFalse(draft.valid(policy))
        draft.hours = 24
        draft.files = 0
        XCTAssertFalse(draft.valid(policy))
        draft.files = 1
        draft.bytes = policy.bytes + 1
        XCTAssertFalse(draft.valid(policy))
        draft.fixed = true
        for bad in ["", "12345", "12345a", "１２３４５６", "1234567"] {
            draft.password = bad
            XCTAssertFalse(draft.valid(policy))
        }
        draft.password = "000042"
        XCTAssertTrue(draft.valid(policy))
        let generated = CollectionDraft.generateCode(excluding: draft.password)
        XCTAssertTrue(CollectionDraft.validCode(generated))
        XCTAssertNotEqual(generated, draft.password)
    }

    #if os(macOS)
    @MainActor func testInvitationOptInAndNamedAddress() throws {
        let url = try XCTUnwrap(CollectionInvitation.namedURL(site: "https://example.invalid", email: "files+photos@example.test"))
        XCTAssertEqual(url, "https://example.invalid/receive#files%2Bphotos@example.test")
        for pin in [true, false] {
            let separate = try XCTUnwrap(CollectionShareSheet.invitation("Hello", address: url, pin: pin,
                protected: true, include: false, secret: "842173"))
            XCTAssertFalse(separate.contains("842173"))
            let together = try XCTUnwrap(CollectionShareSheet.invitation("Hello", address: url, pin: pin,
                protected: true, include: true, secret: "842173"))
            XCTAssertTrue(together.hasPrefix("Hello\n" + url + "\n"))
            XCTAssertTrue(together.hasSuffix("842173"))
            XCTAssertNil(CollectionShareSheet.invitation("Hello", address: url, pin: pin, protected: true,
                include: true, secret: ""))
        }
        XCTAssertEqual(CollectionShareSheet.invitation("Hello", address: url, pin: false, protected: false,
            include: true, secret: "842173"), "Hello\n" + url)
    }

    @MainActor func testSizeConversionDoesNotSilentlyRoundLimits() {
        XCTAssertEqual(CollectionEditor.bytes("0.000001"), 1)
        XCTAssertEqual(CollectionEditor.bytes("1,5"), 1_500_000)
        for input in ["-1", "1MB", "1.0000001", "0.2.3", "1e9", ""] {
            XCTAssertNil(CollectionEditor.bytes(input))
        }
    }
    #endif

    func testLinkPathsRejectUnexpectedIdentifiersBeforeNetworking() async throws {
        let c = CollectionClient(origin: URL(string: "https://example.invalid")!, owner: "a", bearer: "b")
        for id in ["..", "a/b", String(repeating:"g", count:32)] {
            do {
                try await c.modify(.init(id: id, publicKey: "", title: "x", copied: false), action: .close)
                XCTFail("Unsafe identifier")
            } catch CollectionFailure.invalid {}
        }
    }

    // Optional disposable loopback server with a new account per run.
    func testNativeRoundTrip() async throws {
        guard let fixture = ProcessInfo.processInfo.environment["RELAYIUM_NATIVE_COLLECTION_FIXTURE"] else {
            throw XCTSkip("Requires isolated collection service")
        }
        let params = try JSONDecoder().decode([String].self, from: Data(contentsOf: URL(fileURLWithPath: fixture)))
        guard params.count == 3, let origin = URL(string: params[0]), origin.host == "127.0.0.1",
              origin.scheme == "http" else { throw CloudError.decoding }
        let keys = InMemoryStoredLinkKeyStore()
        func client(_ store: StoredLinkKeyStore?) -> CollectionClient {
            CollectionClient(origin: origin, owner: params[1], bearer: params[2], localStore: store)
        }
        let first = client(keys)
        let start = try await first.page()
        var draft = CollectionDraft(policy: try XCTUnwrap(start.policy))
        draft.title = "Project files"
        draft.password = "test-only"
        do {
            _ = try await client(nil).create(draft)
            XCTFail("Must not publish without durable keys")
        } catch CollectionFailure.localKey {}
        let created = try await first.create(draft)
        let second = client(keys)
        let invitation = try await second.invitation(linkID: created.id, code: "")
        XCTAssertTrue(created.url == invitation.url)
        let initial = try await second.page()
        XCTAssertEqual(initial.links.count, 1)
        XCTAssertTrue(initial.profile.syncId.isEmpty)
        let address = try XCTUnwrap(initial.links.first)
        XCTAssertTrue(created.protected)
        let unrelated = CollectionClient(origin: origin, owner: "unrelated", bearer: "unused", localStore: keys)
        let differentSite = CollectionClient(origin: URL(string: "https://example.invalid")!, owner: params[1],
                                             bearer: "unused", localStore: keys)
        for isolated in [unrelated, differentSite] {
            let material = try await isolated.localKeys(for: address.publicKey)
            XCTAssertTrue(material == nil)
        }
        let token = try XCTUnwrap(URL(string: created.url)?.fragment?.split(separator: ".").dropFirst().first)
        try await submit(origin: origin, address: address, token: String(token), password: draft.password)
        let submitted = try await second.page()
        let entry = try XCTUnwrap(submitted.entries.first)
        let pending = try await second.page(filter: .pending)
        XCTAssertEqual(pending.entries.map(\.id), [entry.id])
        XCTAssertEqual(pending.overview?.pending, 1)
        let soon = try await second.page(filter: .soon)
        XCTAssertEqual(soon.total, soon.overview?.soon)
        let review = try await second.review(entry, page: submitted, code: "")
        XCTAssertFalse(review.usedSyncCode)
        XCTAssertEqual(review.manifest.files.first?.name, "sample.txt")
        var contents = [UInt8]()
        try await second.download(review) { contents += $0 }
        XCTAssertEqual(contents, [1, 2, 3, 4])
        try await second.markSaved(review)
        let saved = try await second.page()
        XCTAssertEqual(saved.entries.first?.status, "saved")
        let remaining = try await second.page(filter: .pending)
        XCTAssertTrue(remaining.entries.isEmpty)
        draft.title = "Edited"
        draft.password = ""
        try await second.edit(try XCTUnwrap(saved.links.first), draft: draft, removePassword: false, expiry: nil)
        do {
            try await second.edit(address, draft: draft, removePassword: true, expiry: nil)
            XCTFail("Stale edits must not remove the password")
        } catch CollectionFailure.conflict {}
        draft.files = 3
        try await second.limits(address, draft: draft)
        try await second.modify(address, action: .pause)
        let paused = try await second.page()
        XCTAssertEqual(paused.links.first?.state, "paused")
        XCTAssertEqual(paused.links.first?.files, 3)
        XCTAssertEqual(paused.links.first?.title, "Edited")
        XCTAssertEqual(paused.links.first?.protected, true)
        try await second.modify(address, action: .resume)
        draft.fixed = true
        let mailbox = try await second.mailbox()
        XCTAssertEqual(mailbox, start.mailbox)
        XCTAssertEqual(mailbox.email, "collect@example.test")
        draft.aliasFor = mailbox.email
        draft.password = "012345"
        let permanent = try await second.create(draft)
        XCTAssertTrue(permanent.personal)
        XCTAssertEqual(permanent.url, origin.absoluteString + "/receive#collect@example.test")
        XCTAssertEqual(permanent.pin, draft.password)
        let both = try await second.page()
        let fixed = try XCTUnwrap(both.links.first { $0.personal == true })
        do {
            try await second.modify(fixed, action: .reset)
            XCTFail("Legacy PIN reset must not change a personal link")
        } catch CollectionFailure.invalid {}
        draft.password = "007031"
        try await second.edit(fixed, draft: draft, removePassword: false, expiry: nil)
        let rotated = try await second.invitation(linkID: permanent.id, code: "")
        XCTAssertEqual(rotated.url, permanent.url)
        XCTAssertEqual(rotated.pin, draft.password)
        let code = InboxKeyMaterial.encode(generateStoreKey())
        try await second.synchronize(code: code, enable: true)
        let other = client(nil)
        let syncedPage = try await other.page()
        let unlocked = try await other.review(entry, page: syncedPage, code: code)
        XCTAssertTrue(unlocked.usedSyncCode)
        var recoveredBytes = [UInt8]()
        try await other.download(unlocked) { recoveredBytes += $0 }
        XCTAssertEqual(recoveredBytes, contents)
        let recovered = try await other.invitation(linkID: created.id, code: code)
        XCTAssertTrue(recovered.url == created.url)
        let restored = try await other.invitation(linkID: permanent.id, code: code)
        XCTAssertTrue(rotated.pin == restored.pin)
        let replacement = "team@example.test"
        let request = try await second.sendMailboxCode(email: replacement)
        let proof = try String(contentsOfFile: fixture + ".code", encoding: .utf8)
        let bound = try await second.verifyMailbox(email: replacement, request: request, code: proof)
        XCTAssertTrue(bound.bound)
        XCTAssertEqual(bound.email, replacement)
        let changed = try await second.page()
        XCTAssertFalse(changed.links.contains { $0.id == fixed.id && $0.state == "open" })
        XCTAssertTrue(changed.links.contains { $0.id == created.id && $0.state == "open" })
        let fallback = try await second.removeMailbox(email: replacement)
        XCTAssertEqual(fallback, mailbox)
        try await second.modify(address, action: .close)
        let closed = try await second.page()
        XCTAssertFalse(closed.links.contains { $0.state == "open" })
    }

    private func submit(origin: URL, address: CollectionPage.Address, token: String, password: String) async throws {
        let key = generateStoreKey()
        let body = Data(encryptChunks(key: key, files: [[1,2,3,4]]))
        let manifest = try encryptManifest(key: key, StoredManifest(files: [.init(name: "sample.txt", size: 4)]))
        let sealed = try InboxKeyMaterial.sealContentKey(algorithm: InboxProtocol.keyAlgorithm,
            targetPublicKey: address.publicKey, contentKey: key)
        let session = String(repeating: "e", count: 64)
        let payload: [String: Any] = ["token":token, "password":password, "sealed":sealed, "session":session,
            "files":1, "plain":4, "wire":body.count, "manifest":Data(manifest).base64EncodedString()]
        let endpoint = origin.appendingPathComponent("api/collect/uploads")
        var request = URLRequest(url:endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField:"Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, status) = try await URLSession.shared.data(for:request)
        XCTAssertEqual((status as? HTTPURLResponse)?.statusCode, 200)
        struct Created: Decodable { let uploadId: String }
        let id = try JSONDecoder().decode(Created.self, from:data).uploadId
        var upload = URLRequest(url:endpoint.appendingPathComponent(id))
        upload.httpMethod = "PATCH"
        upload.httpBody = body
        upload.setValue(session, forHTTPHeaderField:"X-Collect-Session")
        upload.setValue("bytes 0-23/24", forHTTPHeaderField:"Content-Range")
        let (_, response) = try await URLSession.shared.data(for:upload)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        var finish = URLRequest(url:endpoint.appendingPathComponent(id + "/finalize"))
        finish.httpMethod = "POST"
        finish.setValue(session, forHTTPHeaderField:"X-Collect-Session")
        let (_, result) = try await URLSession.shared.data(for:finish)
        XCTAssertEqual((result as? HTTPURLResponse)?.statusCode, 200)
    }
}
