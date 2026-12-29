import XCTest
import CryptoKit
@testable import RelayiumKit

final class CollectionClientTests: XCTestCase {
    func testRestartReplaysCiphertextAndChecksIdentity() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let key = [UInt8](repeating: 4, count: 32)
        let plain = [UInt8](repeating: 7, count: STORE_CHUNK_SIZE + 64)
        let data = Data(encryptChunks(key: key, files: [plain]))
        let cut = data.count - 13
        func reopen(_ owner: String) throws -> CollectionPrefix {
            try XCTUnwrap(CollectionPrefix(identity: [owner, "object"], wire: data.count, directory: dir))
        }
        try reopen("a").append(data.prefix(cut))
        XCTAssertEqual(try reopen("b").length, 0)
        var output = [UInt8]()
        try await CollectionClient.stream(wire: data.count, plain: plain.count, key: key,
            slices: true, prefix: try reopen("a"), open: { offset in
                XCTAssertEqual(offset, cut)
                let chunks = BoundedDataStream()
                chunks.yield(data.suffix(13))
                chunks.finish()
                return (HTTPURLResponse(url: URL(string: "https://example.invalid")!, statusCode: 206,
                    httpVersion: nil, headerFields: ["Content-Length": "13",
                    "Content-Range": "bytes \(cut)-\(data.count - 1)/\(data.count)"])!, chunks)
            }) { output += $0 }
        XCTAssertEqual(output, plain)
        XCTAssertEqual(try reopen("a").length, 0)
        try reopen("a").append(data.prefix(cut))
        do {
            try await CollectionClient.stream(wire: data.count, plain: plain.count, key: key,
                slices: true, prefix: try reopen("a"), open: { offset in
                    XCTAssertEqual(offset, cut)
                    return (HTTPURLResponse(url: URL(string: "https://example.invalid")!, statusCode: 200,
                        httpVersion: nil, headerFields: nil)!, BoundedDataStream())
                }) { _ in }
            XCTFail("ignored range")
        } catch CloudError.downloadUnavailable(status: 200) {}
        XCTAssertEqual(try reopen("a").length, 0)
    }

    func testResumeAcrossPartialFrameAndRefuseIgnoredRange() async throws {
        let key = [UInt8](repeating: 4, count: 32)
        let plain = [UInt8](repeating: 7, count: STORE_CHUNK_SIZE + 64)
        let data = Data(encryptChunks(key: key, files: [plain]))
        let cut = data.count - 12
        for status in [206, 200] {
            var offsets = [Int]()
            var result = [UInt8]()
            do {
                try await CollectionClient.stream(wire: data.count, plain: plain.count, key: key, slices: true, open: { start in
                    offsets.append(start)
                    let stream = BoundedDataStream()
                    stream.yield(start == 0 ? data.prefix(cut) : data.suffix(data.count - start))
                    stream.finish()
                    return (HTTPURLResponse(url: URL(string: "https://example.invalid")!,
                        statusCode: start == 0 ? 200 : status, httpVersion: nil, headerFields: [
                            "Content-Length": String(data.count - start),
                            "Content-Range": "bytes \(start)-\(data.count - 1)/\(data.count)"
                        ])!, stream)
                }) { result += $0 }
                XCTAssertEqual(status, 206)
                XCTAssertEqual(result, plain)
            } catch CloudError.downloadUnavailable {
                XCTAssertEqual(status, 200)
                XCTAssertEqual(result.count, STORE_CHUNK_SIZE)
            }
            XCTAssertEqual(offsets, [0, cut])
        }
    }

    func testBoundCopy() throws {
        let key = try InboxKeyMaterial.generateKeyPair()
        let pub = InboxKeyMaterial.encode(key.publicKey)
        var address = CollectionPage.Address(id: "sample", publicKey: pub, title: "demo", copied: true)
        let raw = [UInt8](repeating: 13, count: 32)
        let code = InboxKeyMaterial.encode(raw)
        let origin = "https://example.test"
        let prefix = ["relayium-collection-sync-v1",origin,"owner"]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let generation = SHA256.hash(data: try encoder.encode(prefix + [code])).map { String(format: "%02x", $0) }.joined()
        let token = String(repeating: "a", count: 64)
        address.state = "open"
        address.fixed = false
        address.invitationHash = SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
        let plain = try encoder.encode(["id":address.id, "token":token, "privateKey": InboxKeyMaterial.encode(key.privateKey)])
        let sealed = try AES.GCM.seal(plain, using: SymmetricKey(data: Data(raw)),
            authenticating: encoder.encode(prefix + [generation,address.id,pub]))
        let envelope = InboxKeyMaterial.encode([UInt8](try XCTUnwrap(sealed.combined)))
        let result = try CollectionClient.openCopy(envelope, code: code, owner: "owner", origin: origin,
                                                   generation: generation, address: address)
        XCTAssertTrue(result.pair.publicKey == key.publicKey && result.pair.privateKey == key.privateKey)
        XCTAssertEqual(try CollectionClient.verifiedFragment(token: result.token, address: address), "v1." + token + "." + pub)
        XCTAssertThrowsError(try CollectionClient.verifiedFragment(token: String(repeating: "b", count: 64), address: address))
        address.fixed = true
        XCTAssertThrowsError(try CollectionClient.verifiedFragment(token: token, address: address))
        address.fixed = false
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
