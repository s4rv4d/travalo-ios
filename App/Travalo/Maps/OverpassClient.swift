import Foundation

/// One Overpass request, tried on the main public instance and then on two others when a server
/// is busy (429, 502, 503, 504), times out or cannot be reached. Never more than three requests.
struct OverpassClient {
    enum FetchError: Error {
        case rejected(Int)
        case allBusy
    }

    static let endpoints = [
        "https://overpass-api.de/api/interpreter",
        "https://overpass.private.coffee/api/interpreter",
        "https://overpass.kumi.systems/api/interpreter",
    ]
    static let timeout: TimeInterval = 100

    /// `Travalo/<version> (<contact>)`: the contact is the one set for Transitous
    /// (`TravaloTransitousContact`), when the build has one.
    static var userAgent: String {
        let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0"
        let contact = TransitousContact.value
        return "Travalo/\(version) (\(contact.isEmpty ? "private trip companion app" : contact))"
    }

    /// `parse` reads an answer; nil (an error page) moves on to the next server. Used by the
    /// toilets-and-bins layer.
    func fetch<Result: Sendable>(_ query: String, parse: @Sendable (Data) -> Result?) async throws -> (Result, String) {
        #if DEBUG
        // Test hook: `-TravaloOverpassOffline YES` never sends a request (the stored copy only).
        if UserDefaults.standard.bool(forKey: "TravaloOverpassOffline") { throw FetchError.allBusy }
        #endif
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = Self.timeout
        configuration.timeoutIntervalForResource = Self.timeout
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        // A form body: everything but unreserved characters percent-encoded.
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let encoded = "data=" + (query.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "")
        for endpoint in Self.endpoints {
            guard let url = URL(string: endpoint) else { continue }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: Self.timeout)
            request.httpMethod = "POST"
            request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.httpBody = Data(encoded.utf8)
            let data: Data
            let status: Int
            do {
                let (d, response) = try await session.data(for: request)
                data = d
                status = (response as? HTTPURLResponse)?.statusCode ?? 0
            } catch {
                if Task.isCancelled { throw error }
                continue  // timed out or unreachable: the next server
            }
            switch status {
            case 200..<300:
                // A busy server sometimes answers 200 with an error page: try the next one.
                guard let result = parse(data) else { continue }
                return (result, url.host() ?? endpoint)
            case 429, 502, 503, 504:
                continue
            default:
                throw FetchError.rejected(status)
            }
        }
        throw FetchError.allBusy
    }
}
