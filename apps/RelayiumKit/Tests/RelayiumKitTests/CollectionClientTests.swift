import XCTest
import CryptoKit
@testable import RelayiumKit

final class CollectionClientTests: XCTestCase {
    func testBoundCopy() throws {
        let key = try InboxKeyMaterial.generateKeyPair()
        let pub = InboxKeyMaterial.encode(key.publicKey)
        let address = CollectionPage.Address(id: "sample", publicKey: pub, title: "demo", copied: true)
        let raw = [UInt8](repeating: 13, count: 32)
        let code = InboxKeyMaterial.encode(raw)
        let origin = "https://example.test"
        let prefix = ["relayium-collection-sync-v1",origin,"owner"]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let generation = SHA256.hash(data: try encoder.encode(prefix + [code])).map { String(format: "%02x", $0) }.joined()
        let plain = try encoder.encode(["id":address.id, "privateKey": InboxKeyMaterial.encode(key.privateKey)])
        let sealed = try AES.GCM.seal(plain, using: SymmetricKey(data: Data(raw)),
            authenticating: encoder.encode(prefix + [generation,address.id,pub]))
        let envelope = InboxKeyMaterial.encode([UInt8](try XCTUnwrap(sealed.combined)))
        let result = try CollectionClient.openCopy(envelope, code: code, owner: "owner", origin: origin,
                                                   generation: generation, address: address)
        XCTAssertTrue(result.publicKey == key.publicKey && result.privateKey == key.privateKey)
        XCTAssertThrowsError(try CollectionClient.openCopy(envelope, code: code, owner: "other", origin: origin,
                                                          generation: generation, address: address))
        XCTAssertThrowsError(try CollectionClient.openCopy(envelope, code: code, owner: "owner", origin: origin + ".invalid",
                                                          generation: generation, address: address))
    }

    // Optional integration fixture owned by the loopback browser test.
    func testBrowserSubmission() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let origin = env["RELAYIUM_COLLECTION_FIXTURE"], origin == "http://127.0.0.1:19193",
              let token = env["COLLECTION_TEST_SESSION"], let code = env["COLLECTION_TEST_CODE"],
              let owner = env["COLLECTION_TEST_OWNER"] else { throw XCTSkip("No local browser fixture") }
        let client = CollectionClient(origin: try XCTUnwrap(URL(string: origin)), owner: owner, bearer: token)
        let page = try await client.page()
        let item = try XCTUnwrap(page.entries.first)
        let review = try await client.review(item, page: page, code: code)
        var count = 0
        try await client.download(review) { piece in
            XCTAssertTrue(piece.allSatisfy { $0 == 93 })
            count += piece.count
        }
        XCTAssertEqual(count, 64 * 1024 * 1024)
        try await client.markSaved(review)
        let updated = try await client.page()
        XCTAssertEqual(updated.entries.first?.status, "saved")
    }
}
