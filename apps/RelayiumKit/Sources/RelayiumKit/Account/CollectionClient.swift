import CryptoKit
import Foundation

public struct CollectionPage: Decodable {
    public struct Address: Decodable {
        public let id, publicKey, title: String
        public let copied: Bool
    }
    public struct Entry: Decodable, Identifiable {
        public let fileId, link, reference, sealed, status: String
        public let files, plain, wire: Int
        public var id: String { fileId }
    }
    public struct Profile: Decodable { public let syncId: String }
    public let version: Int?
    public let links: [Address]
    public let entries: [Entry]
    public let owner, next: String
    public let profile: Profile
}

private final class NoCollectionRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// A copy is opened in memory for one selected submission. The sync code,
/// address private key and unsealed file key are never sent to the server.
/// The panel can separately opt into a device-only Keychain copy of the sync code.
public final class CollectionClient {
    /// Mark a saved batch without retaining its manifest or key for retry.
    public struct SaveReceipt: Identifiable {
        public let id, reference: String
        fileprivate let owner: String
    }

    public struct Review {
        public var receipt: SaveReceipt {
            SaveReceipt(id: entry.fileId, reference: entry.reference, owner: owner)
        }

        public let manifest: StoredManifest
        public let entry: CollectionPage.Entry
        fileprivate let key: [UInt8]
        fileprivate let owner, generation: String
        fileprivate let slices: Bool
    }

    let origin: URL
    let owner, bearer: String
    private let session: URLSession
    public init(origin: URL, owner: String, bearer: String) {
        self.origin = origin
        self.owner = owner
        self.bearer = bearer
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCache = nil
        session = URLSession(configuration: config, delegate: NoCollectionRedirect(), delegateQueue: nil)
    }
    deinit { session.invalidateAndCancel() }

    private func request(_ path: String, query: [URLQueryItem] = []) throws -> URLRequest {
        guard !bearer.isEmpty, !owner.isEmpty,
              var parts = URLComponents(url: origin.appendingPathComponent("api/collections" + path),
                                        resolvingAgainstBaseURL: false) else { throw CloudError.unauthorized }
        parts.queryItems = query.isEmpty ? nil : query
        guard let url = parts.url else { throw CloudError.decoding }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization")
        return request
    }

    private func fetch<T: Decodable>(_ req: URLRequest) async throws -> T {
        try Task.checkCancellation()
        let (data, response) = try await session.data(for: req)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              data.count <= 8 * 1024 * 1024 else { throw CloudError.decoding }
        return try JSONDecoder().decode(T.self, from: data)
    }

    public func arrivalVersion() async throws -> Int {
        struct Hint: Decodable { let owner: String; let version: Int }
        let hint: Hint = try await fetch(request("", query: [
            URLQueryItem(name: "limit", value: "1"), URLQueryItem(name: "versionOnly", value: "1")
        ]))
        guard hint.owner == owner else { throw CloudError.decoding }
        return hint.version
    }

    public func page(cursor: String = "") async throws -> CollectionPage {
        let result: CollectionPage = try await fetch(request("", query: [
            URLQueryItem(name: "limit", value: "20"), URLQueryItem(name: "cursor", value: cursor)
        ]))
        guard result.owner == owner, result.entries.count <= 20 else { throw CloudError.decoding }
        return result
    }

    static func openCopy(_ value: String, code: String, owner: String, origin: String,
                         generation: String, address: CollectionPage.Address) throws -> InboxDeviceKeyPair {
        struct Copy: Decodable { let id, privateKey: String }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let scope = ["relayium-collection-sync-v1", origin, owner]
        let digest = SHA256.hash(data: try encoder.encode(scope + [code]))
        guard digest.map({ String(format: "%02x", $0) }).joined() == generation,
              value.count <= 4096, let bytes = Data(base64Encoded:
                value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
                + String(repeating: "=", count: (4 - value.utf8.count % 4) % 4)) else { throw CloudError.decoding }
        let raw = try InboxKeyMaterial.decode(code, expecting: 32)
        let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: bytes), using: SymmetricKey(data: Data(raw)),
            authenticating: encoder.encode(scope + [generation, address.id, address.publicKey]))
        let copy = try JSONDecoder().decode(Copy.self, from: plain)
        guard copy.id == address.id else { throw CloudError.decoding }
        let secret = try InboxKeyMaterial.decode(copy.privateKey, expecting: 32)
        let pub = try InboxKeyMaterial.validatePublicKey(algorithm: InboxProtocol.keyAlgorithm, encoded: address.publicKey)
        guard try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data(secret)).publicKey.rawRepresentation == Data(pub)
        else { throw CloudError.decoding }
        return InboxDeviceKeyPair(publicKey: pub, privateKey: secret)
    }

    public func review(_ entry: CollectionPage.Entry, page: CollectionPage, code: String) async throws -> Review {
        struct Meta: Decodable { let encManifest: String; let size: Int; let slices: Bool? }
        guard page.owner == owner, !page.profile.syncId.isEmpty,
              let link = page.links.first(where: { $0.id == entry.link && $0.copied }) else { throw CloudError.decoding }
        let id = try StoredObjectID.checked(entry.fileId)
        let generation = page.profile.syncId
        let copies: [String: String] = try await fetch(request("/sync", query: [
            URLQueryItem(name: "generation", value: generation), URLQueryItem(name: "link", value: link.id)
        ]))
        guard let encoded = copies[link.id] else { throw CloudError.decoding }
        let pair = try Self.openCopy(encoded, code: code, owner: owner,
                                     origin: origin.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")),
                                     generation: generation, address: link)
        let key = try InboxKeyMaterial.unsealContentKey(algorithm: InboxProtocol.keyAlgorithm,
                                                        wrappedKey: entry.sealed, keyPair: pair)
        let meta: Meta = try await fetch(request("/files/\(id)/meta"))
        guard meta.size == entry.wire, let ciphertext = Data(base64Encoded: meta.encManifest) else { throw CloudError.decoding }
        let manifest = try decryptManifestRaw(key: key, [UInt8](ciphertext))
        guard manifest.files.count == entry.files, try validateManifestFiles(manifest.files) == entry.plain,
              cipherSizeFor(manifest.files.map(\.size)) == entry.wire else { throw CloudError.decoding }
        return Review(manifest: manifest, entry: entry, key: key, owner: owner, generation: generation, slices: meta.slices == true)
    }

    public func download(_ review: Review, write: ([UInt8]) throws -> Void) async throws {
        guard review.owner == owner, try await page().profile.syncId == review.generation else { throw CloudError.unauthorized }
        let id = try StoredObjectID.checked(review.entry.fileId)
        let req = try request("/files/\(id)/blob")
        let cloud = CloudClient(baseURL: origin, session: session)
        try await Self.stream(wire: review.entry.wire, plain: review.entry.plain, key: review.key,
                              slices: review.slices, open: { offset in
            var request = req
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            if offset > 0 {
                request.setValue("bytes=\(offset)-\(review.entry.wire - 1)", forHTTPHeaderField: "Range")
            }
            return try await cloud.streamedChunks(request, redirects: false)
        }, write: write)
    }

    static func stream(wire: Int, plain: Int, key: [UInt8], slices: Bool,
                       open: (Int) async throws -> (HTTPURLResponse, BoundedDataStream),
                       write: ([UInt8]) throws -> Void) async throws {
        let decryptor = StoreDecryptor(key: key)
        var count = 0
        for attempt in 0...3 {
            try Task.checkCancellation()
            if attempt > 0 { try await Task.sleep(nanoseconds: UInt64(attempt) * 250_000_000) }
            let http: HTTPURLResponse
            let chunks: BoundedDataStream
            do { (http, chunks) = try await open(count) }
            catch CloudError.network where attempt > 0 && attempt < 3 { continue }
            defer { chunks.cancel() }
            guard http.statusCode == (count == 0 ? 200 : 206) else {
                throw CloudError.downloadUnavailable(status: http.statusCode)
            }
            let encoding = http.value(forHTTPHeaderField: "Content-Encoding") ?? "identity"
            guard encoding.lowercased() == "identity" else { throw CloudError.decoding }
            if count > 0 {
                guard http.value(forHTTPHeaderField: "Content-Range") == "bytes \(count)-\(wire - 1)/\(wire)",
                      http.expectedContentLength == Int64(wire - count) else { throw CloudError.decoding }
            }
            chunks.monitorNetworkIdle(for: 30)
            let reader = chunks.makeAsyncIterator()
            while true {
                let next: Data?
                do { next = try await reader.next() }
                catch {
                    try Task.checkCancellation()
                    guard slices, count > 0, count < wire, attempt < 3 else { throw error }
                    break
                }
                guard let bytes = next else { break }
                try Task.checkCancellation()
                guard bytes.count <= wire - count else { throw CloudError.decoding }
                for piece in try decryptor.push([UInt8](bytes)) { try write(piece) }
                // The same decryptor keeps any partial frame across requests.
                count += bytes.count
            }
            try Task.checkCancellation()
            if count == wire { return try decryptor.end(expectedBytes: plain) }
            guard slices, count > 0 else { throw CloudError.network }
        }
        throw CloudError.network
    }

    public func markSaved(_ review: Review) async throws {
        try await markSaved(review.receipt)
    }

    public func markSaved(_ receipt: SaveReceipt) async throws {
        guard receipt.owner == owner else { throw CloudError.unauthorized }
        var req = try request("/marks")
        req.httpMethod = "PUT"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["status":"saved","files":[receipt.id]])
        let (_, response) = try await session.data(for: req)
        guard (response as? HTTPURLResponse)?.statusCode == 204 else { throw CloudError.decoding }
    }
}
