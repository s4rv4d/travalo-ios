import AuthenticationServices
import Foundation
import Observation

/// Why signing in did not work, in words for the person.
enum SignInProblem: Error, Equatable, CustomStringConvertible {
    case cancelled
    case appleFailed
    case offline
    case serverDown
    case notConfigured
    case signupsClosed
    case rejected(String)

    var description: String {
        switch self {
        case .cancelled:
            return "Sign-in was cancelled. Your trip needs an account, so try again when you are ready."
        case .appleFailed:
            return "Sign in with Apple did not finish. Check that this iPhone is signed in to an Apple Account, then try again."
        case .offline:
            return "No internet connection. Connect to Wi-Fi or mobile data and try again."
        case .serverDown:
            return "The Travalo server is not answering right now. Try again in a minute."
        case .notConfigured:
            return "This build has no server set up, so it cannot sign in. Add the server in Settings."
        case .signupsClosed:
            return "This server is not accepting new accounts."
        case .rejected(let message):
            return message
        }
    }
}

/// The signed-in person: the session token (Keychain, this device only), the account id, and the
/// name and email Apple shared on the first sign-in. Local trip data never depends on it.
@MainActor
@Observable
final class Account {
    private static let service = "com.sarvad.travalo.session"
    private static let keychainAccount = "session"
    private static let nameKey = "account.name"
    private static let emailKey = "account.email"
    private static let userIdKey = "account.userId"
    private static let signedOutKey = "account.signedOut"

    private struct Stored: Codable { var token: String; var userId: String }

    private(set) var sessionToken: String?
    /// The server's id for this person. Kept after the session expires so sync resumes on the
    /// same trip after "Sign in again".
    private(set) var userId: String?
    private(set) var name: String?
    private(set) var email: String?
    /// The server refused the session: show "Sign in again". Local data is untouched.
    var needsSignInAgain = false
    /// The person signed out (or deleted the account) on purpose: the app does not ask them to
    /// sign in at launch; Settings offers it.
    private(set) var signedOutByChoice = UserDefaults.standard.bool(forKey: "account.signedOut")

    var isSignedIn: Bool { sessionToken != nil }

    @ObservationIgnored private var observer: NSObjectProtocol?

    init() {
        #if DEBUG
        // Test hook: `-TravaloForgetSession YES` starts signed out (the Keychain outlives a reinstall).
        if UserDefaults.standard.bool(forKey: "TravaloForgetSession") {
            Keychain.delete(service: Self.service, account: Self.keychainAccount)
            UserDefaults.standard.removeObject(forKey: Self.userIdKey)
        }
        #endif
        if let data = Keychain.read(service: Self.service, account: Self.keychainAccount),
           let stored = try? JSONDecoder().decode(Stored.self, from: data) {
            sessionToken = stored.token
            userId = stored.userId
        }
        userId = userId ?? UserDefaults.standard.string(forKey: Self.userIdKey)
        name = UserDefaults.standard.string(forKey: Self.nameKey)
        email = UserDefaults.standard.string(forKey: Self.emailKey)
        observer = NotificationCenter.default.addObserver(forName: .travaloSessionInvalid, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sessionExpired() }
        }
    }

    /// The session kept in the Keychain, read without an `Account` (for stores that call the server
    /// on their own, such as the toilets and bins). Nil when signed out or after the session expired.
    static func storedSessionToken() -> String? {
        guard let data = Keychain.read(service: service, account: keychainAccount),
              let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return nil }
        return stored.token
    }

    func client(_ settings: ServerSettings) -> BackendClient? {
        guard let config = settings.config else { return nil }
        return BackendClient(config: config, session: sessionToken)
    }

    // MARK: Sign in with Apple

    /// Sends Apple's identity token (and the name and email Apple gives only on the first sign-in)
    /// to `POST /v1/auth/apple` and keeps the session.
    func signIn(with credential: ASAuthorizationAppleIDCredential, settings: ServerSettings) async throws(SignInProblem) {
        guard let tokenData = credential.identityToken, let token = String(data: tokenData, encoding: .utf8) else {
            throw .appleFailed
        }
        let code = credential.authorizationCode.flatMap { String(data: $0, encoding: .utf8) }
        let name = credential.fullName.flatMap { parts -> BackendClient.SignInRequest.Name? in
            guard parts.givenName != nil || parts.familyName != nil else { return nil }
            return .init(givenName: parts.givenName, middleName: parts.middleName, familyName: parts.familyName)
        }
        guard let config = settings.config else { throw .notConfigured }
        let client = BackendClient(config: config, session: nil)
        do {
            let result = try await client.signInApple(.init(
                identityToken: token, authorizationCode: code, fullName: name, email: credential.email))
            let display = [name?.givenName, name?.familyName].compactMap { $0 }.joined(separator: " ")
            adopt(token: result.sessionToken, userId: result.userId,
                  name: display.isEmpty ? nil : display, email: credential.email)
        } catch let error as BackendError {
            throw Self.problem(error)
        } catch {
            throw .rejected(error.localizedDescription)
        }
    }

    static func problem(_ error: BackendError) -> SignInProblem {
        switch error {
        case .offline: return .offline
        case .notConfigured: return .notConfigured
        case .server(let code, let message, _):
            if code == "signups_closed" { return .signupsClosed }
            if code == "invalid_identity_token" { return .rejected("Apple's sign-in could not be checked. Try again.") }
            if error.isUnreachable { return .serverDown }
            return .rejected(message)
        case .unauthorized: return .rejected("The server did not accept this app's key. Check it in Settings.")
        default: return error.isUnreachable ? .serverDown : .rejected(error.description)
        }
    }

    static func appleProblem(_ error: Error) -> SignInProblem {
        guard let auth = error as? ASAuthorizationError else { return .appleFailed }
        switch auth.code {
        case .canceled: return .cancelled
        default: return .appleFailed
        }
    }

    /// Keeps a session (from sign-in, or the debug developer sign-in).
    func adopt(token: String, userId: String, name: String? = nil, email: String? = nil) {
        if let data = try? JSONEncoder().encode(Stored(token: token, userId: userId)) {
            Keychain.write(data, service: Self.service, account: Self.keychainAccount)
        }
        sessionToken = token
        self.userId = userId
        UserDefaults.standard.set(userId, forKey: Self.userIdKey)
        if let name { self.name = name; UserDefaults.standard.set(name, forKey: Self.nameKey) }
        if let email { self.email = email; UserDefaults.standard.set(email, forKey: Self.emailKey) }
        needsSignInAgain = false
        signedOutByChoice = false
        UserDefaults.standard.removeObject(forKey: Self.signedOutKey)
    }

    /// Fills in the name and email the server has (after a sign-in on a second device).
    func refreshProfile(settings: ServerSettings) async {
        guard let client = client(settings), let me = try? await client.me() else { return }
        if let name = me.name { self.name = name; UserDefaults.standard.set(name, forKey: Self.nameKey) }
        if let email = me.email { self.email = email; UserDefaults.standard.set(email, forKey: Self.emailKey) }
    }

    private func sessionExpired() {
        guard sessionToken != nil else { return }
        sessionToken = nil
        Keychain.delete(service: Self.service, account: Self.keychainAccount)
        needsSignInAgain = true
    }

    // MARK: Sign out and delete

    /// Revokes the session on the server (best effort) and forgets it here. Trip data stays.
    func signOut(settings: ServerSettings) async {
        if let client = client(settings) { try? await client.signOut() }
        forget()
    }

    /// `DELETE /v1/me`, then forgets the session.
    func deleteAccount(settings: ServerSettings) async throws(BackendError) {
        guard let client = client(settings) else { throw .notConfigured }
        do { try await client.deleteAccount() } catch let error as BackendError { throw error } catch { throw .badResponse }
        forget()
    }

    private func forget() {
        Keychain.delete(service: Self.service, account: Self.keychainAccount)
        sessionToken = nil
        userId = nil
        name = nil
        email = nil
        needsSignInAgain = false
        UserDefaults.standard.removeObject(forKey: Self.nameKey)
        UserDefaults.standard.removeObject(forKey: Self.emailKey)
        UserDefaults.standard.removeObject(forKey: Self.userIdKey)
        signedOutByChoice = true
        UserDefaults.standard.set(true, forKey: Self.signedOutKey)
    }
}
