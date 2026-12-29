import CryptoKit
import Foundation
import Sodium

public enum CollectionFailure: Error {
    case localKey, invalid, quota, conflict, uncertain, missingKey, sync
}

public struct CollectionDraft {
    public var title = ""
    public var description = ""
    public var password = ""
    public var aliasFor: String?
    public var fixed = false
    public static func validCode(_ code: String) -> Bool {
        code.utf8.count == 6 && code.utf8.allSatisfy { (48...57).contains($0) }
    }

    public static func generateCode(excluding previous: String = "") -> String {
        var code: String
        repeat { code = String(format: "%06d", Int.random(in: 0..<1_000_000)) } while code == previous
        return code
    }

    public var files, submissions, bytes, hours: Int

    public init(policy: CollectionPage.Policy, address: CollectionPage.Address? = nil) {
        files = address?.files ?? policy.files
        submissions = address?.submissions ?? policy.submissions
        bytes = address?.bytes ?? policy.bytes
        hours = policy.hours
        if let address {
            title = address.title
            description = address.description ?? ""
            fixed = address.fixed == true
            aliasFor = address.aliasEmail
        }
    }

    public func valid(_ policy: CollectionPage.Policy) -> Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        title.unicodeScalars.count <= 80 && !title.contains("\n") && description.unicodeScalars.count <= 500 &&
        (fixed ? Self.validCode(password) : ((password.isEmpty || (6...72).contains(password.utf8.count)) &&
            hours > 0 && hours <= policy.hours && files > 0 && files <= policy.files &&
            submissions > 0 && submissions <= policy.submissions && bytes > 0 && bytes <= policy.bytes))
    }
}

public enum CollectionAction: String, Identifiable {
    case pause, resume, close, reset, weekly
    public var id: String { rawValue }
}

public struct CollectionInvitation: Identifiable {
    public let id, title, url: String
    public let pin: String?
    public let protected: Bool
    public internal(set) var personal = false

    static func namedURL(site: String, email: String) -> String? {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.!~*'()@")
        guard email.utf8.count <= 254, email.split(separator: "@", omittingEmptySubsequences: false).count == 2,
              let encoded = email.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return site + "/receive#" + encoded
    }
}

extension CollectionClient {
    private var site: String {
        origin.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    private func slot(_ name: String, _ publicKey: String) throws -> String {
        String(digest(try JSONEncoder().encode([site, owner, name, publicKey])).prefix(32))
    }

    private func putKey(_ bytes: [UInt8], _ name: String, _ publicKey: String) async throws {
        guard let localStore else { throw CollectionFailure.localKey }
        let id = try slot(name, publicKey)
        let encoded = InboxKeyMaterial.encode(bytes)
        try await localStore.save(id: id, keyB64url: encoded)
        guard try await localStore.key(for: id) == encoded else { throw CollectionFailure.localKey }
    }

    private func discardStagedKeys(_ publicKey: String) async {
        for role in ["secret", "invite"] {
            try? await localStore?.remove(id: slot(role, publicKey))
        }
    }

    func localKeys(for publicKey: String) async throws -> (pair: InboxDeviceKeyPair, token: String?)? {
        guard let localStore,
              let saved = try await localStore.key(for: slot("secret", publicKey)) else { return nil }
        let secret = try InboxKeyMaterial.decode(saved, expecting: 32)
        let pub = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data(secret)).publicKey.rawRepresentation
        guard InboxKeyMaterial.encode(Array(pub)) == publicKey else { throw CollectionFailure.localKey }
        let token = try await localStore.key(for: slot("invite", publicKey))
        let hex = try token.map { try InboxKeyMaterial.decode($0, expecting: 32).map { String(format: "%02x", $0) }.joined() }
        return (InboxDeviceKeyPair(publicKey: Array(pub), privateKey: secret), hex)
    }

    public func localIDs(_ page: CollectionPage) async throws -> Set<String> {
        guard page.owner == owner else { throw CloudError.unauthorized }
        var result = Set<String>()
        for link in page.links {
            try Task.checkCancellation()
            if try await localStore?.key(for: slot("secret", link.publicKey)) != nil { result.insert(link.id) }
        }
        return result
    }

    func material(for link: CollectionPage.Address, page: CollectionPage, code: String) async throws
        -> (pair: InboxDeviceKeyPair, token: String?, local: Bool) {
        guard page.owner == owner else { throw CloudError.unauthorized }
        if let local = try await localKeys(for: link.publicKey) { return (local.pair, local.token, true) }
        guard link.copied, !page.profile.syncId.isEmpty, !code.isEmpty else { throw CollectionFailure.missingKey }
        let copy = try await synced(link, page: page, code: code)
        return (copy.pair, copy.token, false)
    }

    private func mutate(_ path: String, method: String = "POST", body: [String: Any]? = nil,
                        expected: Int = 204) async throws -> Data {
        var req = try request(path)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let body { req.httpBody = try JSONSerialization.data(withJSONObject: body) }
        try Task.checkCancellation()
        let (data, response) = try await session.data(for: req)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw CloudError.network }
        switch status {
        case expected: return data
        case 400: throw CollectionFailure.invalid
        case 403, 429: throw CollectionFailure.quota
        case 404, 409: throw CollectionFailure.conflict
        default: throw CloudError.downloadUnavailable(status: status)
        }
    }

    public func sendMailboxCode(email: String) async throws -> String {
        struct Ticket: Decodable { let request: String }
        let data = try await mutate("/mailbox", body: ["owner": owner, "mode": "start", "email": email], expected: 200)
        let ticket = try JSONDecoder().decode(Ticket.self, from: data)
        guard ticket.request.utf8.count == 64 else { throw CloudError.decoding }
        return ticket.request
    }

    public func verifyMailbox(email: String, request: String, code: String) async throws -> CollectionMailbox {
        try await changeMailbox(["mode": "verify", "email": email, "request": request, "code": code])
    }

    public func removeMailbox(email: String) async throws -> CollectionMailbox {
        try await changeMailbox(["mode": "remove", "email": email])
    }

    private func changeMailbox(_ fields: [String: String]) async throws -> CollectionMailbox {
        var body = fields
        body["owner"] = owner
        let data = try await mutate("/mailbox", body: body, expected: 200)
        let result = try JSONDecoder().decode(CollectionMailbox.self, from: data)
        guard result.owner == owner else { throw CloudError.unauthorized }
        return result
    }

    public func create(_ draft: CollectionDraft) async throws -> CollectionInvitation {
        let dashboard = try await page()
        guard let policy = dashboard.policy, policy.enabled, draft.valid(policy) else { throw CollectionFailure.invalid }
        if draft.fixed {
            guard dashboard.fixedCodeAvailable == true, let email = dashboard.mailbox?.email, !email.isEmpty,
                  draft.aliasFor == email else { throw CollectionFailure.conflict }
        }
        let pair = try InboxKeyMaterial.generateKeyPair()
        let pub = InboxKeyMaterial.encode(pair.publicKey)
        let random = generateStoreKey()
        let token = random.map { String(format: "%02x", $0) }.joined()
        do {
            try await putKey(pair.privateKey, "secret", pub)
            if !draft.fixed { try await putKey(random, "invite", pub) }
            try Task.checkCancellation()
        } catch {
            await discardStagedKeys(pub)
            try Task.checkCancellation()
            throw CollectionFailure.localKey
        }
        var payload: [String: Any] = ["title": draft.title, "description": draft.description,
            "fixed": draft.fixed, "password": draft.password, "publicKey": pub]
        if draft.fixed {
            payload["personal"] = true
            payload["aliasFor"] = draft.aliasFor
        } else {
            payload["tokenHash"] = digest(Data(token.utf8))
            payload["hours"] = draft.hours
            payload["bytes"] = draft.bytes
            payload["files"] = draft.files
            payload["submissions"] = draft.submissions
        }
        // Keep both keys on an ambiguous response. A refresh can find the committed link by public key.
        do {
            let data = try await mutate("", body: payload, expected: 201)
            let link = try JSONDecoder().decode(CollectionPage.Address.self, from: data)
            guard link.publicKey == pub, link.fixed == draft.fixed, (link.personal == true) == draft.fixed else { throw CollectionFailure.uncertain }
            return try reveal(link, pair: pair, token: token)
        } catch let error as CollectionFailure where error == .invalid || error == .quota {
            await discardStagedKeys(pub)
            throw error
        } catch { throw CollectionFailure.uncertain }
    }

    private func checked(_ id: String) throws -> String {
        guard id.utf8.count == 32, id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { throw CollectionFailure.invalid }
        return id
    }

    private func reveal(_ link: CollectionPage.Address, pair: InboxDeviceKeyPair,
                        token: String?) throws -> CollectionInvitation {
        let id = try checked(link.id)
        guard link.state == "open" else { throw CollectionFailure.conflict }
        if link.fixed == true {
            let personal = link.personal == true
            let url: String
            if personal {
                guard let email = link.aliasEmail,
                      let named = CollectionInvitation.namedURL(site: site, email: email) else { throw CollectionFailure.invalid }
                url = named
            } else {
                url = site + "/receive/" + id
            }
            // Older personal addresses can still be shared, even without a recoverable six-digit code.
            guard let box = link.pinBox, !box.isEmpty else {
                guard personal else { throw CollectionFailure.invalid }
                return CollectionInvitation(id: id, title: link.title, url: url, pin: nil, protected: true, personal: true)
            }
            let bytes = try InboxKeyMaterial.decode(box, expecting: 54)
            ensureInboxSodium()
            guard let raw = sodium.box.open(anonymousCipherText: bytes, recipientPublicKey: pair.publicKey,
                                            recipientSecretKey: pair.privateKey),
                  raw.count == 6, raw.allSatisfy({ (48...57).contains($0) }) else { throw CollectionFailure.invalid }
            return CollectionInvitation(id: id, title: link.title, url: url,
                                        pin: String(decoding: raw, as: UTF8.self), protected: true, personal: personal)
        }
        guard let expires = link.expires, TimeInterval(expires) > Date().timeIntervalSince1970 else {
            throw CollectionFailure.conflict
        }
        let fragment = try Self.verifiedFragment(token: token, address: link)
        return CollectionInvitation(id: id, title: link.title, url: site + "/receive#" + fragment, pin: nil,
                                    protected: link.protected == true)
    }

    public func invitation(linkID: String, code: String) async throws -> CollectionInvitation {
        let fresh = try await page()
        guard let link = fresh.links.first(where: { $0.id == linkID }) else { throw CollectionFailure.conflict }
        let keys = try await material(for: link, page: fresh, code: code)
        return try reveal(link, pair: keys.pair, token: keys.token)
    }

    public func modify(_ address: CollectionPage.Address, action: CollectionAction) async throws {
        let id = try checked(address.id)
        if action == .reset || action == .weekly {
            guard address.fixed == true && address.personal != true else { throw CollectionFailure.invalid }
        }
        _ = try await mutate("/" + id + "/" + action.rawValue)
    }

    public func edit(_ address: CollectionPage.Address, draft: CollectionDraft,
                     removePassword: Bool, expiry: Date?) async throws {
        let id = try checked(address.id)
        guard let revision = address.revision else { throw CollectionFailure.conflict }
        var body: [String: Any] = ["revision": revision, "title": draft.title,
            "description": draft.description, "rate": address.controls?.rate ?? 0]
        if address.personal == true {
            guard !removePassword else { throw CollectionFailure.invalid }
            if !draft.password.isEmpty {
                guard CollectionDraft.validCode(draft.password) else { throw CollectionFailure.invalid }
                body["password"] = draft.password
            }
        }
        if address.fixed == false {
            if removePassword || !draft.password.isEmpty { body["password"] = removePassword ? "" : draft.password }
            if let expiry { body["expires"] = Int64(expiry.timeIntervalSince1970) }
        }
        _ = try await mutate("/" + id + "/settings", method: "PUT", body: body)
    }

    public func limits(_ address: CollectionPage.Address, draft: CollectionDraft) async throws {
        let id = try checked(address.id)
        _ = try await mutate("/" + id + "/limits", body: ["bytes": draft.bytes,
            "files": draft.files, "submissions": draft.submissions])
    }
}

extension CollectionClient {
    /// Explicit opt-in. Uses the same owner, origin and generation binding as collection-keys.ts.
    public func synchronize(code: String, enable: Bool) async throws {
        let page = try await page()
        guard let raw = try? InboxKeyMaterial.decode(code, expecting: 32),
              InboxKeyMaterial.encode(raw) == code else { throw CollectionFailure.sync }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let scope = ["relayium-collection-sync-v1", site, owner]
        let generation = digest(try encoder.encode(scope + [code]))
        if page.profile.syncId.isEmpty {
            guard enable else { throw CollectionFailure.sync }
            _ = try await mutate("/sync", method: "PUT", body: [
                "owner": owner, "mode": "enable", "syncId": generation])
        } else if generation != page.profile.syncId {
            throw CollectionFailure.sync
        }
        for link in page.links where !link.copied {
            try Task.checkCancellation()
            guard let local = try await localKeys(for: link.publicKey) else { continue }
            guard link.fixed == true || local.token != nil else { throw CollectionFailure.localKey }
            let record = ["id": link.id, "privateKey": InboxKeyMaterial.encode(local.pair.privateKey),
                          "token": link.fixed == true ? "" : local.token ?? ""]
            let aad = try encoder.encode(scope + [generation, link.id, link.publicKey])
            let sealed = try AES.GCM.seal(encoder.encode(record), using: SymmetricKey(data: Data(raw)), authenticating: aad)
            guard let combined = sealed.combined else { throw CollectionFailure.sync }
            _ = try await mutate("/sync", method: "PUT", body: [
                "owner": owner, "mode": "put", "syncId": generation, "link": link.id,
                "ciphertext": InboxKeyMaterial.encode(Array(combined))])
        }
    }
}
