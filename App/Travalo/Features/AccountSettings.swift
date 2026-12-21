import SwiftUI
import TripCore

/// Settings > Account: who is signed in, Sign in with Apple when nobody is, Sign out and
/// Delete account.
struct AccountCard: View {
    @Environment(TripStore.self) private var store
    @Environment(Account.self) private var account
    @Environment(SyncEngine.self) private var sync
    @Environment(ServerSettings.self) private var settings
    @State private var confirmSignOut = false
    @State private var offerRemoval = false
    @State private var confirmDelete = false
    @State private var deleting = false
    @State private var deleteError: String?
    @Binding var showSignIn: Bool

    var body: some View {
        SettingsCard(icon: "person.crop.circle.fill", title: "Account", pill: pill) {
            if account.isSignedIn {
                SettingsRow(title: account.name ?? "Apple ID", detail: account.email, symbol: "apple.logo")
                SettingsDivider()
                SettingsAction(title: "Sign out", symbol: "rectangle.portrait.and.arrow.right") { confirmSignOut = true }
                SettingsAction(title: "Delete account and data", symbol: "trash", role: .destructive, busy: deleting) {
                    confirmDelete = true
                }
                .disabled(deleting)
                if let deleteError {
                    Text(deleteError).font(.tvCaption).foregroundStyle(Color.tvWarning)
                }
                Text("Signing out keeps the trip on this phone and stops syncing it. Door codes and private notes stay on this phone. Documents you imported are backed up to your account, so do not import passports or visa QR codes.")
                    .tvSecondaryText()
            } else {
                Text(account.needsSignInAgain
                     ? "Your sign-in has expired. Sign in again to keep syncing your trip."
                     : "Not signed in. Your trip is only on this phone.")
                    .tvSecondaryText()
                SettingsAction(title: "Sign in with Apple", symbol: "apple.logo") { showSignIn = true }
            }
        }
        .confirmationDialog("Sign out?", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("Sign out") { signOut() }
        } message: {
            Text("Your trip stays on this phone and stops syncing. You can remove it from this phone next.")
        }
        .confirmationDialog("Remove the trip from this phone too?", isPresented: $offerRemoval, titleVisibility: .visible) {
            Button("Keep it on this phone", role: .cancel) {}
            Button("Remove from this phone", role: .destructive) { store.resetAll() }
        } message: {
            Text("Removing deletes the trip, its documents and your private notes from this phone.")
        }
        .confirmationDialog("Delete your account?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete account and data", role: .destructive) { deleteAccount() }
        } message: {
            Text("This deletes your account and every trip and document saved in it. It cannot be undone. The trip on this phone stays until you remove it.")
        }
    }

    private var pill: (text: String, color: Color, icon: String?)? {
        if account.isSignedIn { return ("Signed in", .tvGreen, "checkmark") }
        return account.needsSignInAgain ? ("Expired", .tvAmber, "exclamationmark.triangle") : ("Not signed in", .tvSecondary, nil)
    }

    private func signOut() {
        Task {
            await account.signOut(settings: settings)
            sync.stop()
            offerRemoval = store.trip != nil && !store.isDemo
        }
    }

    private func deleteAccount() {
        deleting = true
        deleteError = nil
        Task {
            defer { deleting = false }
            do {
                try await account.deleteAccount(settings: settings)
                sync.forgetRecord()
                offerRemoval = store.trip != nil && !store.isDemo
            } catch {
                deleteError = (error as? BackendError)?.description ?? error.localizedDescription
            }
        }
    }
}

/// Settings > Sync: state, last synced time, pending changes and "Sync now".
struct SyncCard: View {
    @Environment(TripStore.self) private var store
    @Environment(Account.self) private var account
    @Environment(SyncEngine.self) private var sync

    var body: some View {
        SettingsCard(icon: "arrow.triangle.2.circlepath.icloud.fill", title: "Sync", pill: pill) {
            if !account.isSignedIn {
                Text("Sign in to save your trip and its booking documents to your account and keep them in step.")
                    .tvSecondaryText()
            } else if store.isDemo {
                Text("The demo trip is not synced.").tvSecondaryText()
            } else {
                if case .failed(let message) = sync.status {
                    Label(message, systemImage: "exclamationmark.icloud.fill")
                        .font(.tvCaption).foregroundStyle(Color.tvWarning)
                } else if sync.status == .offline {
                    Text("Offline: changes wait on this phone and are sent when you are back online.").tvSecondaryText()
                }
                SettingsRow(title: "Last synced", symbol: "clock") {
                    if let last = sync.lastSyncedAt {
                        Text(last, format: .relative(presentation: .named)).font(.tvBody).foregroundStyle(Color.tvSecondary)
                    } else {
                        SettingsValue("Not yet")
                    }
                }
                SettingsDivider()
                SettingsRow(title: "Waiting to upload", symbol: "icloud.and.arrow.up") { SettingsValue(pendingText) }
                SettingsAction(title: "Sync now", symbol: "arrow.clockwise", busy: sync.status == .syncing) {
                    Task { await sync.syncNow() }
                }
                .disabled(sync.status == .syncing)
            }
        }
    }

    private var pill: (text: String, color: Color, icon: String?) {
        if !account.isSignedIn || store.isDemo { return ("Off", .tvSecondary, "icloud.slash") }
        switch sync.status {
        case .idle: return ("Up to date", .tvGreen, "checkmark.icloud.fill")
        case .syncing: return ("Syncing", .tvAccentText, "arrow.triangle.2.circlepath")
        case .offline: return ("Offline", .tvAmber, "icloud.slash")
        case .failed: return ("Error", .tvWarning, "exclamationmark.icloud.fill")
        case .off: return ("Off", .tvSecondary, "icloud.slash")
        }
    }

    private var pendingText: String {
        var parts: [String] = []
        if sync.pendingChanges > 0 { parts.append(sync.pendingChanges == 1 ? "1 change" : "\(sync.pendingChanges) changes") }
        if sync.pendingDocuments > 0 { parts.append(sync.pendingDocuments == 1 ? "1 document" : "\(sync.pendingDocuments) documents") }
        return parts.isEmpty ? "Nothing" : parts.joined(separator: ", ")
    }
}

/// The cloud on the map home: synced, syncing, waiting or off. Opens Settings.
struct SyncCloudIcon: View {
    @Environment(SyncEngine.self) private var sync
    @Environment(Account.self) private var account

    var body: some View {
        Image(systemName: symbol)
            .foregroundStyle(color)
            .symbolEffect(.pulse, isActive: sync.status == .syncing)
            .contentTransition(.symbolEffect(.replace))
            .accessibilityLabel(label)
    }

    private var pending: Bool { sync.pendingChanges > 0 || sync.pendingDocuments > 0 }

    private var symbol: String {
        if !account.isSignedIn { return "icloud.slash" }
        switch sync.status {
        case .syncing: return "arrow.triangle.2.circlepath.icloud"
        case .offline: return "icloud.slash"
        case .failed: return "exclamationmark.icloud"
        case .off: return "icloud.slash"
        case .idle: return pending ? "icloud.and.arrow.up" : "checkmark.icloud"
        }
    }

    private var color: Color {
        if !account.isSignedIn { return .tvSecondary }
        switch sync.status {
        case .failed: return .tvWarning
        case .offline, .off: return .tvSecondary
        default: return .tvAccentText
        }
    }

    private var label: String {
        if !account.isSignedIn { return "Not signed in, not synced" }
        switch sync.status {
        case .syncing: return "Syncing"
        case .offline: return "Offline, changes waiting"
        case .failed: return "Sync problem"
        case .off: return "Not syncing"
        case .idle: return pending ? "Changes waiting to sync" : "Synced"
        }
    }
}
