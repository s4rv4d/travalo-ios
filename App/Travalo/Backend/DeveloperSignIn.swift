#if DEBUG
import Foundation

/// Debug builds only (this file is empty in Release): Sign in with Apple cannot finish in a
/// Simulator without an Apple Account, so testing uses a session made on a local test server.
///
/// Launch with `-TravaloDevSessionFile <path>`, a file holding a session token issued by that
/// server. "Developer sign-in" reads it, checks it with `GET /v1/me` and keeps it like a real
/// sign-in. Nothing here exists in Release builds and the server has no matching route.
enum DeveloperSignIn {
    static var tokenFile: String? {
        let value = UserDefaults.standard.string(forKey: "TravaloDevSessionFile")
        return (value?.isEmpty ?? true) ? nil : value
    }

    static var isAvailable: Bool { tokenFile != nil }

    @MainActor
    static func signIn(account: Account, settings: ServerSettings) async throws(SignInProblem) {
        guard let path = tokenFile,
              let raw = try? String(contentsOfFile: path, encoding: .utf8) else {
            throw .rejected("No developer session file was given at launch.")
        }
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let config = settings.config else { throw .notConfigured }
        do {
            let me = try await BackendClient(config: config, session: token).me()
            account.adopt(token: token, userId: me.userId, name: me.name ?? "Developer", email: me.email)
        } catch let error as BackendError {
            throw Account.problem(error)
        } catch {
            throw .rejected(error.localizedDescription)
        }
    }
}
#endif
