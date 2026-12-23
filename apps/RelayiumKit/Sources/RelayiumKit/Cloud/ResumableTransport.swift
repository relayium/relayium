import Foundation

public enum PatchOutcome: Equatable, Sendable {
    /// The server committed up to `received` (which may be inside the chunk we
    /// sent — it commits whatever landed before a reset).
    case committed(received: Int)
    /// 409: the server was already past where we started. Its offset wins.
    case serverAhead(received: Int)
}

/// The protocol default used when the server reports 0 at initialization. A
/// pending plan persists the resolved value beside its upload id, so a later
/// process never guesses this value for an existing session.
public let DEFAULT_UPLOAD_CHUNK_SIZE = 8 << 20

/// Refuse a server or a corrupted pending plan that would make the uploader
/// reserve an unbounded buffer. Production currently issues 8 MiB; 64 MiB
/// leaves room for a future tuning change without allowing an init response to
/// turn directly into a multi-gigabyte allocation.
public let MAX_UPLOAD_CHUNK_SIZE = 64 << 20

@inline(__always)
public func validUploadChunkSize(_ size: Int) -> Bool {
    size > 0 && size <= MAX_UPLOAD_CHUNK_SIZE
}

/// `Content-Range: bytes <from>-<to-1>/<total>` — end is inclusive on the wire,
/// exclusive in our call sites.
func contentRangeHeader(from: Int, to: Int, total: Int) -> String {
    "bytes \(from)-\(to - 1)/\(total)"
}

/// Sort a 429 into the three the upload path can actually produce.
///
/// Only one of them means "wait": the per-account concurrency gate, which is the
/// only one that sets `Retry-After` (`uploads_resumable.go:205`). The two quota
/// gates (`:166` daily, `:188` monthly) set no such header, and telling someone
/// to wait a minute for a limit that resets next month is worse than saying
/// nothing.
///
/// So the header is the discriminator and the body only picks between the two
/// quota wordings. Matching server prose is a wire contract that can drift, so an
/// unrecognised body degrades to the generic wait rather than asserting a cause.
func tooManyRequestsError(retryAfter: String?, body: String) -> CloudError {
    if let r = retryAfter, !r.isEmpty { return .rateLimited }
    let text = body.lowercased()
    if text.contains("daily quota") { return .dailyQuota }
    if text.contains("monthly traffic") { return .monthlyTraffic }
    return .rateLimited
}

/// The four calls of the resumable upload protocol, behind a protocol so the
/// chunk loop can be tested without a server.
public protocol ResumableTransport {
    /// Select the response shape only at finalize. The same transport may
    /// serve a Device Inbox upload concurrently.
    func requestingSharePolicy() -> ResumableTransport
    /// `purpose` is a REQUIREMENT rather than a defaulted argument, and
    /// deliberately so: Swift forbids default values in a protocol requirement,
    /// but even if it did not, a conformer that silently inherited `share`
    /// would publish a device delivery as a public object. Every conformer,
    /// including every test fake, has to say which one it is sending.
    func initUpload(header: [UInt8], purpose: UploadPurpose,
                    burnAfterRead: Bool, ttl: Int,
                    size: Int, token: String) async throws -> (uploadId: String, chunkSize: Int)
    /// `bytes` is a slice of the caller's packing buffer and shares its storage.
    /// Implementations must not copy it — that copy is the whole memory problem.
    ///
    /// `onBytesSent` reports bytes of THIS chunk that have left, cumulatively.
    /// Without it the only progress signal is the chunk committing, and the
    /// server hands out 8 MiB chunks: on a 2 Mbit uplink that is one movement
    /// every ~28 seconds, which reads as a frozen transfer rather than a slow
    /// one. May be called from any thread.
    func patchChunk(uploadId: String, bytes: Data, from: Int, to: Int,
                    total: Int, token: String,
                    onBytesSent: ((Int) -> Void)?) async throws -> PatchOutcome
    func uploadOffset(uploadId: String, token: String) async throws -> Int
    func finalizeUpload(uploadId: String, token: String) async throws -> UploadResult
    /// A finalize that carries `{"recoverFinalized":true}`, for Device Inbox
    /// and durable Mac Share recovery. Against a session that
    /// is already terminal central answers from its durable finalize record
    /// instead of refusing, so a lost answer can be recovered without a second
    /// object. Against an OPEN session it is an ordinary finalize — which is why
    /// the caller persists its finalizing phase before every call.
    ///
    /// A requirement with a default: every conformer that predates it inherits
    /// an implementation that throws, so a test fake that forgot it fails
    /// closed (the caller reports "could not confirm") rather than inventing an
    /// object. `finalizeUpload` keeps its exact request for legacy share callers.
    func finalizeUploadRecovering(uploadId: String, token: String) async throws -> FinalizeAnswer
}

extension ResumableTransport {
    public func requestingSharePolicy() -> ResumableTransport { self }

    public func finalizeUploadRecovering(uploadId: String, token: String) async throws -> FinalizeAnswer {
        throw CloudError.server(status: 0)
    }
}

/// What central's terminal record says about an upload that did not produce a
/// usable object. A closed set: anything else is not an answer.
public enum FinalizeOutcome: String, Equatable, Sendable {
    /// Central refused or never completed the upload; no object exists.
    case failed
    /// The object was stored and has since expired.
    case expired
    /// The object was stored and has since been removed.
    case removed
}

/// One answer to an opted-in finalize.
public enum FinalizeAnswer: Equatable {
    /// 200: the object, freshly completed or (`recovered`) read back from the
    /// session's durable record — nothing was completed or counted again.
    case completed(UploadResult, recovered: Bool)
    /// 409 with a closed outcome: authoritative about the upload itself.
    case notCompleted(FinalizeOutcome)
    /// 409 `running`: a finalize of this session is still in flight.
    /// `retryAfter` is the server's hint in seconds, when it gave a readable one.
    case running(retryAfter: Int?)
    /// 409 that is not a recovery answer — a server without finalize recovery,
    /// or an outcome this build does not know. Says nothing about the object.
    case unconfirmedConflict
}

/// Parse one opted-in finalize response. Separate from the transport so the
/// wire contract is testable without a server.
func finalizeAnswer(status: Int, body: Data, retryAfter: String?) -> FinalizeAnswer? {
    switch status {
    case 200:
        struct Body: Decodable {
            let result: UploadResult
            let recovered: Bool
            enum CodingKeys: CodingKey { case recovered }
            init(from decoder: Decoder) throws {
                result = try UploadResult(from: decoder)
                let values = try decoder.container(keyedBy: CodingKeys.self)
                recovered = try values.decodeIfPresent(Bool.self, forKey: .recovered) ?? false
            }
        }
        guard let b = try? JSONDecoder().decode(Body.self, from: body) else { return nil }
        return .completed(b.result, recovered: b.recovered)
    case 409:
        struct Body: Decodable { let error: String?; let outcome: String? }
        guard let b = try? JSONDecoder().decode(Body.self, from: body),
              b.error == "already_finalized", let raw = b.outcome else {
            return .unconfirmedConflict
        }
        if raw == "running" {
            let hint = retryAfter.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            return .running(retryAfter: hint)
        }
        guard let outcome = FinalizeOutcome(rawValue: raw) else { return .unconfirmedConflict }
        return .notCompleted(outcome)
    default:
        return nil
    }
}

/// Only a transport explicitly promising concurrent safety can use the two
/// request path. Existing conformers retain the serial protocol unchanged.
public protocol PipelinedResumableTransport: ResumableTransport, Sendable {
    func initPipelinedUpload(header: [UInt8], purpose: UploadPurpose,
                            burnAfterRead: Bool, ttl: Int, size: Int,
                            token: String) async throws -> PipelinedUploadSession
    func patchPipelinedChunk(uploadId: String, bytes: Data, from: Int, to: Int,
                             total: Int, token: String,
                             onBytesSent: (@Sendable (Int) -> Void)?) async throws -> PatchOutcome
}

public struct PipelinedUploadSession: Sendable {
    public let uploadId: String
    public let chunkSize: Int
    public let pipelineVersion: String?
    public init(uploadId: String, chunkSize: Int, pipelineVersion: String? = nil) {
        self.uploadId = uploadId; self.chunkSize = chunkSize; self.pipelineVersion = pipelineVersion
    }
    var supportsPipeline: Bool { pipelineVersion == "ordered-v1" }
}

public struct HTTPResumableTransport: PipelinedResumableTransport {
    private var reportSharePolicy = false

    public func requestingSharePolicy() -> ResumableTransport {
        var copy = self
        copy.reportSharePolicy = true
        return copy
    }

    let baseURL: URL
    let session: URLSession

    public init(baseURL: URL, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.session = session
    }

    public func initUpload(header: [UInt8], purpose: UploadPurpose,
                           burnAfterRead: Bool, ttl: Int,
                           size: Int, token: String) async throws -> (uploadId: String, chunkSize: Int) {
        let result = try await initPipelinedUpload(header: header, purpose: purpose,
            burnAfterRead: burnAfterRead, ttl: ttl, size: size, token: token)
        return (result.uploadId, result.chunkSize)
    }

    public func initPipelinedUpload(header: [UInt8], purpose: UploadPurpose,
                                    burnAfterRead: Bool, ttl: Int,
                                    size: Int, token: String) async throws -> PipelinedUploadSession {
        // Refused, never rewritten. The server refuses this pair too
        // (`resolveUploadRetention`), but discovering it there costs the whole
        // staging pass, and quietly clearing the flag instead would hand the
        // caller an object with retention it did not ask for.
        //
        // `server(status: 0)` is this file's existing spelling for a local
        // invariant that broke — the same one `CloudUploader.pump` uses when
        // its own offsets stop making sense — and this combination is
        // unreachable through a validated pending plan.
        guard purpose.allowsBurnAfterRead || !burnAfterRead else {
            throw CloudError.server(status: 0)
        }
        var comps = URLComponents(url: baseURL.appendingPathComponent("api/uploads"),
                                  resolvingAgainstBaseURL: false)!
        // Always sent, for both purposes. The web sender omits a default
        // `share` and the server backfills it; a native client that relied on
        // that would be one refactor away from a delivery uploaded as a public
        // object, and the request is the only place that decision is visible.
        comps.queryItems = [.init(name: "purpose", value: purpose.rawValue),
                            .init(name: "burnAfterRead", value: burnAfterRead ? "1" : "0"),
                            .init(name: "ttl", value: String(ttl)),
                            .init(name: "size", value: String(size))]
        var req = URLRequest(url: comps.url!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data(header)
        // A server that does not know this packing hint keeps its 8 MiB default.
        // The server chooses the actual size. Larger batches use more client
        // buffer, within unchanged server caps, framing and request concurrency.
        if purpose == .share, size >= 64 << 20 {
            req.setValue("large-v1", forHTTPHeaderField: "X-Relayium-Upload-Chunk")
        }
        let (data, http) = try await send(req)
        guard http.statusCode == 200 else { throw statusError(http, data) }
        struct Body: Decodable { let uploadId: String; let chunkSize: Int; let uploadPipeline: String? }
        guard let b = try? JSONDecoder().decode(Body.self, from: data) else { throw CloudError.decoding }
        // The server may report 0 to mean "use your default" — same rule as web.
        return PipelinedUploadSession(uploadId: b.uploadId,
            chunkSize: b.chunkSize > 0 ? b.chunkSize : DEFAULT_UPLOAD_CHUNK_SIZE,
            pipelineVersion: b.uploadPipeline)
    }

    public func patchChunk(uploadId: String, bytes: Data, from: Int, to: Int,
                           total: Int, token: String,
                           onBytesSent: ((Int) -> Void)?) async throws -> PatchOutcome {
        try await patch(uploadId: uploadId, bytes: bytes, from: from, to: to,
                        total: total, token: token, pipeline: false, onBytesSent: onBytesSent)
    }

    public func patchPipelinedChunk(uploadId: String, bytes: Data, from: Int, to: Int,
                                    total: Int, token: String,
                                    onBytesSent: (@Sendable (Int) -> Void)?) async throws -> PatchOutcome {
        try await patch(uploadId: uploadId, bytes: bytes, from: from, to: to,
                        total: total, token: token, pipeline: true, onBytesSent: onBytesSent)
    }

    private func patch(uploadId: String, bytes: Data, from: Int, to: Int,
                       total: Int, token: String, pipeline: Bool,
                       onBytesSent: ((Int) -> Void)?) async throws -> PatchOutcome {
        var req = URLRequest(url: baseURL.appendingPathComponent("api/uploads/\(uploadId)"))
        req.httpMethod = "PATCH"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue(contentRangeHeader(from: from, to: to, total: total),
                     forHTTPHeaderField: "Content-Range")
        if pipeline { req.setValue("ordered-v1", forHTTPHeaderField: "X-Relayium-Upload-Pipeline") }
        // Assigned, not re-wrapped: `Data(bytes)` here was one of three full
        // copies of every chunk that the memory investigation found.
        req.httpBody = bytes
        let (data, http) = try await send(req, onBytesSent: onBytesSent)
        struct Body: Decodable { let received: Int }
        switch http.statusCode {
        case 200:
            guard let b = try? JSONDecoder().decode(Body.self, from: data) else { throw CloudError.decoding }
            return .committed(received: b.received)
        case 409:
            guard let b = try? JSONDecoder().decode(Body.self, from: data) else { throw CloudError.decoding }
            return .serverAhead(received: b.received)
        default:
            throw statusError(http, data)
        }
    }

    public func uploadOffset(uploadId: String, token: String) async throws -> Int {
        var req = URLRequest(url: baseURL.appendingPathComponent("api/uploads/\(uploadId)"))
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, http) = try await send(req)
        guard http.statusCode == 200 else { throw statusError(http, data) }
        struct Body: Decodable { let received: Int }
        guard let b = try? JSONDecoder().decode(Body.self, from: data) else { throw CloudError.decoding }
        return b.received
    }

    // Drop unsolicited share limits on an Inbox response, including a replay.
    private func scopedResult(_ result: UploadResult) -> UploadResult {
        reportSharePolicy ? result : UploadResult(id: result.id, expiresAt: result.expiresAt)
    }

    public func finalizeUpload(uploadId: String, token: String) async throws -> UploadResult {
        var req = URLRequest(url: baseURL.appendingPathComponent("api/uploads/\(uploadId)/finalize"))
        if reportSharePolicy { req.setValue("1", forHTTPHeaderField: "X-Relayium-Upload-Policy") }
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, http) = try await send(req)
        guard http.statusCode == 200 else { throw statusError(http, data) }
        guard let r = try? JSONDecoder().decode(UploadResult.self, from: data) else {
            throw CloudError.decoding
        }
        return scopedResult(r)
    }

    public func finalizeUploadRecovering(uploadId: String, token: String) async throws -> FinalizeAnswer {
        var req = URLRequest(url: baseURL.appendingPathComponent("api/uploads/\(uploadId)/finalize"))
        if reportSharePolicy { req.setValue("1", forHTTPHeaderField: "X-Relayium-Upload-Policy") }
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data(#"{"recoverFinalized":true}"#.utf8)
        let (data, http) = try await send(req)
        switch http.statusCode {
        case 200, 409:
            guard let answer = finalizeAnswer(status: http.statusCode, body: data,
                                              retryAfter: http.value(forHTTPHeaderField: "Retry-After"))
            else { throw CloudError.decoding }
            if case let .completed(result, recovered) = answer {
                return .completed(scopedResult(result), recovered: recovered)
            }
            return answer
        default:
            throw statusError(http, data)
        }
    }

    private func statusError(_ http: HTTPURLResponse, _ data: Data) -> CloudError {
        switch http.statusCode {
        case 401: return .unauthorized
        case 413: return .quota
        case 429:
            return tooManyRequestsError(
                retryAfter: http.value(forHTTPHeaderField: "Retry-After"),
                body: String(data: data, encoding: .utf8) ?? "")
        case 404: return .notFound
        default:  return .server(status: http.statusCode)
        }
    }

    private func send(_ req: URLRequest,
                      onBytesSent: ((Int) -> Void)? = nil) async throws -> (Data, HTTPURLResponse) {
        do {
            // A per-task delegate rather than a session-wide one: this type is
            // handed a URLSession it does not own (the app shares one, tests
            // pass a stubbed one), and installing a session delegate would
            // reach beyond this request.
            let delegate = onBytesSent.map(UploadProgressDelegate.init)
            let (data, resp) = try await session.data(for: req, delegate: delegate)
            guard let http = resp as? HTTPURLResponse else { throw CloudError.network }
            return (data, http)
        } catch let e as CloudError {
            throw e
        } catch {
            throw CloudError.network
        }
    }
}

/// Turns URLSession's `didSendBodyData` into the cumulative byte count
/// `patchChunk` promises its caller.
///
/// `totalBytesSent` is what the transport has handed to the kernel, not what
/// the server has acknowledged — so it can reach the chunk's full size a little
/// before the response arrives. That is the right signal for a progress bar
/// (the bytes really have left) and the wrong one for the resume offset, which
/// keeps coming from the server's own `received` in the PATCH response.
final class UploadProgressDelegate: NSObject, URLSessionTaskDelegate {
    private let onBytesSent: (Int) -> Void

    init(onBytesSent: @escaping (Int) -> Void) {
        self.onBytesSent = onBytesSent
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64,
                    totalBytesExpectedToSend: Int64) {
        onBytesSent(Int(totalBytesSent))
    }
}
