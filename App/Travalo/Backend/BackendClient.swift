import CryptoKit
import Foundation

enum BackendError: Error, Sendable, CustomStringConvertible, Equatable {
    case notConfigured
    case offline
    case extractUnconfigured
    case unreadable(String)
    /// The app key (`X-App-Key`) was refused.
    case unauthorized
    /// The session is missing, expired or revoked: sign in again.
    case sessionInvalid
    case notSignedIn
    case tooLarge
    /// `409 version_conflict`: someone else uploaded first.
    case conflict(currentVersion: Int?)
    /// `412 already_exists`: creating a trip that is already there.
    case alreadyExists(currentVersion: Int?)
    case notFound
    case server(code: String, message: String, retryable: Bool)
    case badResponse

    var description: String {
        switch self {
        case .notConfigured:
            return "No server is set up on this phone, so documents cannot be read automatically."
        case .offline:
            return "The phone looks offline, or the server could not be reached."
        case .extractUnconfigured:
            return "The server is reachable, but reading documents is not switched on there."
        case .unreadable:
            return "No booking could be read from this document."
        case .unauthorized:
            return "The server did not accept this app's key. Check it in Settings."
        case .sessionInvalid:
            return "Your sign-in has expired. Sign in again to keep syncing."
        case .notSignedIn:
            return "Sign in with Apple to use the server."
        case .tooLarge:
            return "This document is too large to send. Paste its text instead."
        case .conflict:
            return "The trip was changed on another device."
        case .alreadyExists:
            return "This trip is already on the server."
        case .notFound:
            return "The server does not have this trip."
        case .server(_, let message, _):
            return message
        case .badResponse:
            return "The server answered in a way this app did not understand."
        }
    }

    var isRetryable: Bool {
        if case .server(_, _, let retryable) = self { return retryable }
        return false
    }

    /// The server could not be reached or is failing (worth trying again later).
    var isUnreachable: Bool {
        switch self {
        case .offline: return true
        case .server(let code, _, let retryable): return retryable || code == "timeout" || code.hasPrefix("http_5")
        default: return false
        }
    }
}

extension Notification.Name {
    /// Posted (on any thread) when the server answers `401 session_invalid`.
    static let travaloSessionInvalid = Notification.Name("TravaloSessionInvalid")
}

struct HealthInfo: Sendable {
    var version: String
}

/// Calls the Travalo backend. Every `/v1` call carries `X-App-Key` and, except sign-in, the
/// person's session as `Authorization: Bearer`.
struct BackendClient: Sendable {
    let config: ServerConfig
    let session: String?
    private let urlSession: URLSession

    static let extractTimeout: TimeInterval = 100

    init(config: ServerConfig, session: String?) {
        self.config = config
        self.session = session
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = Self.extractTimeout
        cfg.timeoutIntervalForResource = Self.extractTimeout
        cfg.waitsForConnectivity = false
        urlSession = URLSession(configuration: cfg)
    }

    // MARK: Health

    /// `GET /healthz`, no auth. Takes only a base URL, so it works before a key is entered.
    static func health(baseURL: URL) async throws -> HealthInfo {
        var request = URLRequest(url: baseURL.appendingPathComponent("healthz"))
        request.timeoutInterval = 15
        let (data, response) = try await perform(request, session: .shared)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw BackendError.badResponse }
        struct Body: Decodable { var ok: Bool?; var version: String? }
        guard let body = try? JSONDecoder().decode(Body.self, from: data), body.ok == true else {
            throw BackendError.badResponse
        }
        return HealthInfo(version: body.version ?? "")
    }

    // MARK: Accounts

    struct SignInRequest: Encodable {
        struct Name: Encodable { var givenName: String?; var middleName: String?; var familyName: String? }
        var identityToken: String
        var authorizationCode: String?
        var fullName: Name?
        var email: String?
    }

    struct SignInResult: Decodable, Sendable {
        var sessionToken: String
        var userId: String
        var expiresAt: String?
        var isNewUser: Bool?
    }

    struct Me: Decodable, Sendable {
        var userId: String
        var name: String?
        var email: String?
        var createdAt: String?
    }

    /// `POST /v1/auth/apple`: Apple's identity token for a session. The only call without a session.
    func signInApple(_ body: SignInRequest) async throws -> SignInResult {
        let payload = try JSONEncoder().encode(body)
        let (data, _) = try await send("POST", "v1/auth/apple", body: payload, contentType: "application/json",
                                       timeout: 30, needsSession: false)
        return try decode(SignInResult.self, data)
    }

    func signOut() async throws {
        _ = try await send("POST", "v1/auth/signout", timeout: 15)
    }

    func me() async throws -> Me {
        try decode(Me.self, try await send("GET", "v1/me", timeout: 20).0)
    }

    /// `DELETE /v1/me`: the account, its sessions and every synced trip and document.
    func deleteAccount() async throws {
        _ = try await send("DELETE", "v1/me", timeout: 30)
    }

    // MARK: Trips

    struct TripSummary: Decodable, Sendable, Identifiable, Equatable {
        var tripId: String
        var name: String
        var version: Int
        var updatedAt: String
        var bytes: Int?
        var id: String { tripId }
    }

    struct RemoteTrip: Decodable, Sendable {
        var tripId: String
        var name: String
        var version: Int
        var updatedAt: String
        var state: SyncedState
    }

    enum WriteCondition: Sendable {
        case create
        case version(Int)
    }

    func listTrips() async throws -> [TripSummary] {
        try decode([TripSummary].self, try await send("GET", "v1/trips", timeout: 20).0)
    }

    /// The trip, or nil when the server copy is still `knownVersion` (`304`).
    func trip(_ tripId: String, knownVersion: Int? = nil) async throws -> RemoteTrip? {
        var headers: [String: String] = [:]
        if let knownVersion { headers["If-None-Match"] = "\"\(knownVersion)\"" }
        let (data, response) = try await send("GET", "v1/trips/\(tripId)", headers: headers, timeout: 60)
        if response.statusCode == 304 { return nil }
        return try decode(RemoteTrip.self, data)
    }

    /// Uploads the trip state; returns the new version.
    func putTrip(_ tripId: String, name: String, state: SyncedState, condition: WriteCondition) async throws -> Int {
        struct Body: Encodable { var name: String; var state: SyncedState }
        let payload = try SyncedState.encoder.encode(Body(name: String(name.prefix(200)), state: state))
        var headers: [String: String] = [:]
        switch condition {
        case .create: headers["If-None-Match"] = "*"
        case .version(let v): headers["If-Match"] = "\"\(v)\""
        }
        let (data, _) = try await send("PUT", "v1/trips/\(tripId)", body: payload, contentType: "application/json",
                                       headers: headers, timeout: 60)
        struct Result: Decodable { var version: Int }
        return try decode(Result.self, data).version
    }

    struct RemoteDocument: Decodable, Sendable {
        var docId: String
        var contentType: String
        var bytes: Int
        var sha256: String
    }

    func documents(_ tripId: String) async throws -> [RemoteDocument] {
        try decode([RemoteDocument].self, try await send("GET", "v1/trips/\(tripId)/documents", timeout: 20).0)
    }

    func putDocument(_ tripId: String, docId: String, data: Data, contentType: String) async throws -> RemoteDocument {
        let (body, _) = try await send("PUT", "v1/trips/\(tripId)/documents/\(docId)", body: data,
                                       contentType: contentType, timeout: 120)
        return try decode(RemoteDocument.self, body)
    }

    func document(_ tripId: String, docId: String) async throws -> Data {
        try await send("GET", "v1/trips/\(tripId)/documents/\(docId)", timeout: 120).0
    }

    // MARK: Toilets and bins

    /// `GET /v1/amenities`: the server's weekly copy of OpenStreetMap public toilets and bins for the
    /// trip's cities. Nil body when the copy is still `etag` (`304`).
    func amenities(etag: String?) async throws -> (body: Data?, etag: String?) {
        var headers: [String: String] = [:]
        if let etag { headers["If-None-Match"] = etag }
        let (data, response) = try await send("GET", "v1/amenities", headers: headers, timeout: 30)
        let tag = response.value(forHTTPHeaderField: "ETag")
        return (response.statusCode == 304 ? nil : data, tag ?? etag)
    }

    // MARK: Extract

    /// `POST /v1/extract`. One retry on a retryable failure.
    func extract(_ body: ExtractRequest, documentBytes: Data) async throws -> ExtractResponse {
        let payload: Data
        do { payload = try JSONEncoder().encode(body) } catch { throw BackendError.badResponse }
        var key = Self.sha256Hex(documentBytes)
        var attempt = 0
        while true {
            do {
                let (data, _) = try await send("POST", "v1/extract", body: payload, contentType: "application/json",
                                               headers: ["Idempotency-Key": key], timeout: Self.extractTimeout)
                guard let decoded = try? JSONDecoder().decode(ExtractResponse.self, from: data) else {
                    throw BackendError.badResponse
                }
                return decoded
            } catch let error as BackendError {
                // Same document sent with different `known` bookings: key on the whole body instead.
                if case .server("idempotency_conflict", _, _) = error, key == Self.sha256Hex(documentBytes) {
                    key = Self.sha256Hex(payload)
                    continue
                }
                if error.isRetryable, attempt == 0 { attempt += 1; continue }
                throw error
            }
        }
    }

    // MARK: Plumbing

    /// Sends one request; returns the body for 2xx and 304, throws `BackendError` otherwise.
    private func send(
        _ method: String, _ path: String, body: Data? = nil, contentType: String? = nil,
        headers: [String: String] = [:], timeout: TimeInterval, needsSession: Bool = true
    ) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: config.baseURL.appendingPathComponent(path))
        request.httpMethod = method
        request.httpBody = body
        request.timeoutInterval = timeout
        if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        request.setValue(config.appKey, forHTTPHeaderField: "X-App-Key")
        if needsSession {
            guard let session, !session.isEmpty else { throw BackendError.notSignedIn }
            request.setValue("Bearer \(session)", forHTTPHeaderField: "Authorization")
        }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = try await Self.perform(request, session: urlSession)
        guard let http = response as? HTTPURLResponse else { throw BackendError.badResponse }
        if (200..<300).contains(http.statusCode) || http.statusCode == 304 { return (data, http) }
        let error = Self.errorFrom(status: http.statusCode, data: data)
        if error == .sessionInvalid { NotificationCenter.default.post(name: .travaloSessionInvalid, object: nil) }
        throw error
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do { return try SyncedState.decoder.decode(type, from: data) } catch { throw BackendError.badResponse }
    }

    private static func perform(_ request: URLRequest, session: URLSession) async throws -> (Data, URLResponse) {
        do {
            return try await session.data(for: request)
        } catch {
            throw map(error)
        }
    }

    private static func map(_ error: Error) -> BackendError {
        if let error = error as? BackendError { return error }
        if let url = error as? URLError {
            switch url.code {
            case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff:
                return .offline
            case .timedOut, .networkConnectionLost:
                return .server(code: "timeout", message: "The server took too long to answer.", retryable: true)
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return .server(code: "unreachable", message: "The Travalo server is not answering right now.", retryable: true)
            case .cancelled:
                return .server(code: "cancelled", message: "Cancelled.", retryable: false)
            default:
                return .server(code: "network", message: url.localizedDescription, retryable: false)
            }
        }
        return .server(code: "network", message: error.localizedDescription, retryable: false)
    }

    private static func errorFrom(status: Int, data: Data) -> BackendError {
        struct Wire: Decodable {
            struct Inner: Decodable { var code: String?; var message: String?; var retryable: Bool?; var currentVersion: Int? }
            var error: Inner?
            var currentVersion: Int?
        }
        let wire = try? JSONDecoder().decode(Wire.self, from: data)
        let inner = wire?.error
        let code = inner?.code ?? "http_\(status)"
        let message = inner?.message ?? "The server answered with status \(status)."
        let current = inner?.currentVersion ?? wire?.currentVersion
        switch (status, code) {
        case (503, "extract_unconfigured"): return .extractUnconfigured
        case (422, _): return .unreadable(message)
        case (401, "session_invalid"): return .sessionInvalid
        case (401, _): return .unauthorized
        case (409, "version_conflict"): return .conflict(currentVersion: current)
        case (412, _): return .alreadyExists(currentVersion: current)
        case (404, _): return .notFound
        case (413, "payload_too_large"): return .tooLarge
        default:
            return .server(code: code, message: message, retryable: inner?.retryable ?? (status == 502 || status == 503 || status == 504))
        }
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
