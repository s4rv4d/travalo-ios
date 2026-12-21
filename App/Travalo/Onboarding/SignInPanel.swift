import AuthenticationServices
import SwiftUI

/// The Sign in with Apple button with its error line (and, in debug builds, "Developer sign-in").
/// Calls `onSignedIn` once a session is kept.
struct SignInPanel: View {
    @Environment(Account.self) private var account
    @Environment(ServerSettings.self) private var settings
    var onSignedIn: () -> Void

    @State private var working = false
    @State private var problem: SignInProblem?

    var body: some View {
        VStack(spacing: 12) {
            if let problem {
                Label {
                    Text(problem.description).font(.tvCaption).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: problem == .cancelled ? "info.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(problem == .cancelled ? Color.tvAccentText : Color.tvWarning)
                }
                .foregroundStyle(Color.tvText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .card(fill: Color.tvCard.opacity(0.92), border: (problem == .cancelled ? Color.tvBorder : Color.tvWarning.opacity(0.5)))
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            ZStack {
                SignInWithAppleButton(.signIn) { request in
                    request.requestedScopes = [.fullName, .email]
                    problem = nil
                } onCompletion: { result in
                    handle(result)
                }
                .signInWithAppleButtonStyle(.white)
                .frame(height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .disabled(working)
                .opacity(working ? 0.4 : 1)
                if working { ProgressView().tint(.black) }
            }
            #if DEBUG
            if DeveloperSignIn.isAvailable {
                Button {
                    developerSignIn()
                } label: {
                    Label("Developer sign-in (debug build)", systemImage: "hammer.fill")
                        .font(.system(.footnote).weight(.semibold))
                }
                .buttonStyle(.tvSecondary)
                .disabled(working)
            }
            #endif
        }
        .animation(.snappy, value: problem)
    }

    private func handle(_ result: Result<ASAuthorization, Error>) {
        switch result {
        case .failure(let error):
            problem = Account.appleProblem(error)
        case .success(let authorization):
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential else {
                problem = .appleFailed
                return
            }
            working = true
            Task {
                defer { working = false }
                do {
                    try await account.signIn(with: credential, settings: settings)
                    onSignedIn()
                } catch {
                    problem = (error as? SignInProblem) ?? .appleFailed
                }
            }
        }
    }

    #if DEBUG
    private func developerSignIn() {
        working = true
        problem = nil
        Task {
            defer { working = false }
            do {
                try await DeveloperSignIn.signIn(account: account, settings: settings)
                onSignedIn()
            } catch {
                problem = (error as? SignInProblem) ?? .appleFailed
            }
        }
    }
    #endif
}

/// Sign in for a phone that already has a trip: a full page of its own after an update to this
/// version (the trip on this phone becomes the account's first trip), or a sheet over the app when
/// the server asks to sign in again. Local data is never touched.
struct SignInPage: View {
    @Environment(Account.self) private var account
    @Environment(\.dismiss) private var dismiss
    var again: Bool
    var onSkip: () -> Void = {}

    var body: some View {
        ZStack(alignment: .bottom) {
            PhotoBackdrop(photo: .fuji, solidFrom: 0.62)
            VStack(alignment: .leading, spacing: 14) {
                PhotoCredit(photo: .fuji)
                Spacer(minLength: 0)
                Image(systemName: again ? "person.badge.key.fill" : "icloud.and.arrow.up.fill")
                    .font(.system(size: 40, weight: .semibold)).foregroundStyle(Color.tvAccentText)
                    .accessibilityHidden(true)
                Text(again ? "Sign in again" : "Keep your trip safe")
                    .font(.system(size: 30, weight: .bold))
                Text(again
                     ? "Your sign-in has expired. Everything on this phone is still here; sign in to carry on syncing it."
                     : "Sign in with Apple and the trip on this phone is saved to your account, so you can open it on another phone too. Door codes and private notes stay on this phone. Documents you import are read and backed up too, so keep passports and visa QR codes out.")
                    .font(.tvBody).foregroundStyle(Color.tvText.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
                SignInPanel { dismiss() }
                    .padding(.top, 8)
                Button(again ? "Not now" : "Continue without signing in") {
                    account.needsSignInAgain = false
                    onSkip()
                    dismiss()
                }
                .font(.system(.footnote).weight(.semibold))
                .foregroundStyle(Color.tvSecondary)
                .frame(maxWidth: .infinity, minHeight: 36)
            }
            .padding(20)
        }
        .foregroundStyle(Color.tvText)
        .background(Color.tvPage.ignoresSafeArea())
        .presentationBackground(Color.tvPage)
    }
}
