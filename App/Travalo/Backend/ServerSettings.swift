import Foundation
import Observation

/// What the app needs to call the backend: the address and the app key (`X-App-Key`).
struct ServerConfig: Sendable, Equatable {
    let baseURL: URL
    let appKey: String
}

/// Server address (UserDefaults) and app key (Keychain), with build-time defaults from Info.plist
/// (`TravaloServerURL`, `TravaloAPIToken`, set in the xcconfig files). Empty means "no server".
///
/// Debug builds only: the launch arguments `-TravaloServerURL <url>` and `-TravaloAppKey <key>`
/// point this run at another server (a local one for testing) without changing anything saved.
@MainActor
@Observable
final class ServerSettings {
    private static let urlKey = "server.url"
    private static let tokenService = "com.sarvad.travalo.server"
    private static let tokenAccount = "token"

    var urlText: String
    /// The app key, sent as `X-App-Key` on every request.
    var tokenText: String
    /// True while launch arguments override the saved values (debug builds only).
    private(set) var isOverridden = false

    init(defaults: UserDefaults = .standard) {
        let storedURL = defaults.string(forKey: Self.urlKey)
        urlText = storedURL ?? Self.plistValue("TravaloServerURL")
        if let data = Keychain.read(service: Self.tokenService, account: Self.tokenAccount),
           let text = String(data: data, encoding: .utf8) {
            tokenText = text
        } else {
            tokenText = Self.plistValue("TravaloAPIToken")
        }
        #if DEBUG
        let arguments = UserDefaults(suiteName: nil)?.volatileDomain(forName: UserDefaults.argumentDomain) ?? [:]
        if let url = arguments["TravaloServerURL"] as? String, !url.isEmpty {
            urlText = url
            isOverridden = true
        }
        if let key = arguments["TravaloAppKey"] as? String, !key.isEmpty {
            tokenText = key
            isOverridden = true
        }
        #endif
    }

    private static func plistValue(_ key: String) -> String {
        let raw = (Bundle.main.object(forInfoDictionaryKey: key) as? String) ?? ""
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("$(") ? "" : trimmed
    }

    /// Writes the current values. An empty URL is stored as empty (it overrides the build default).
    /// Nothing is written while launch arguments override the values.
    func save(defaults: UserDefaults = .standard) {
        guard !isOverridden else { return }
        defaults.set(urlText.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.urlKey)
        let token = tokenText.trimmingCharacters(in: .whitespacesAndNewlines)
        if token.isEmpty {
            Keychain.delete(service: Self.tokenService, account: Self.tokenAccount)
        } else {
            Keychain.write(Data(token.utf8), service: Self.tokenService, account: Self.tokenAccount)
        }
    }

    /// The address alone (enough for `/healthz`), nil when empty or not a usable URL.
    var baseURL: URL? {
        var text = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        guard !text.isEmpty, let url = URL(string: text), let host = url.host, !host.isEmpty else { return nil }
        let local = ["localhost", "127.0.0.1", "::1"].contains(host)
        guard url.scheme == "https" || (url.scheme == "http" && local) else { return nil }
        return url
    }

    /// Address and app key both present.
    var config: ServerConfig? {
        let token = tokenText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = baseURL, !token.isEmpty else { return nil }
        return ServerConfig(baseURL: url, appKey: token)
    }

    var isConfigured: Bool { config != nil }

    func wipe(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: Self.urlKey)
        Keychain.delete(service: Self.tokenService, account: Self.tokenAccount)
    }
}
