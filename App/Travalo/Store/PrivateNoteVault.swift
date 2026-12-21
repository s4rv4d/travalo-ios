import Foundation
import LocalAuthentication

/// Private notes for stays (door code, lockbox). Stored only in the Keychain of this device, keyed
/// by booking id. Never part of the pack, the overlay, the backup or any request.
enum PrivateNoteVault {
    private static let service = "com.sarvad.travalo.private-notes"

    static func hasNote(bookingId: String) -> Bool {
        Keychain.read(service: service, account: bookingId) != nil
    }

    static func read(bookingId: String) -> String {
        guard let data = Keychain.read(service: service, account: bookingId),
              let text = String(data: data, encoding: .utf8) else { return "" }
        return text
    }

    @discardableResult
    static func save(_ text: String, bookingId: String) -> Bool {
        if text.isEmpty {
            Keychain.delete(service: service, account: bookingId)
            return true
        }
        return Keychain.write(Data(text.utf8), service: service, account: bookingId)
    }

    static func deleteAll() {
        Keychain.deleteAll(service: service)
    }

    enum AuthResult { case ok, cancelled, unavailable(String) }

    /// Face ID, Touch ID or the device passcode.
    static func authenticate(reason: String) async -> AuthResult {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            return .unavailable("Set a passcode on this phone to protect private notes.")
        }
        do {
            let ok = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
            return ok ? .ok : .cancelled
        } catch {
            return .cancelled
        }
    }
}
