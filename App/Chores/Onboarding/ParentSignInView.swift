import AuthenticationServices
import SwiftUI
import ChoresCore

/// The parent door. Everything a parent does begins here, because their family
/// hangs off their Apple ID rather than off this device.
struct ParentSignInView: View {
    let environment: AppEnvironment
    let onFinished: () async -> Void
    /// Set only when this is the root of its own stack, with no back button.
    var onCancel: (() -> Void)? = nil

    @State private var isBusy = false
    @State private var errorMessage: String?

    var body: some View {
        OnboardingScaffold(navigation: .forScreen(onCancel: onCancel),
                           kicker: Text("Parent"), title: Text("Sign in to keep your family")) {
            Text("""
                Signing in with Apple is what lets your family come back if this \
                phone is replaced, wiped, or the app is reinstalled.
                """)
                .font(.system(size: 15))
                .lineSpacing(15 * 0.5)
                .foregroundStyle(Theme.neutral500)
                .frame(maxWidth: 300, alignment: .leading)

            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.danger)
            }
        } footer: {
            if environment.appleTokens.presentsSystemUI {
                SignInWithAppleButton(.signIn) { request in
                    request.requestedScopes = []
                } onCompletion: { _ in
                    // The provider drives its own controller; this button only
                    // supplies Apple's required appearance and hit target.
                }
                .signInWithAppleButtonStyle(.white)
                .frame(height: 50)
                .allowsHitTesting(false)
                .overlay {
                    Button { Task { await signIn() } } label: {
                        Color.clear.contentShape(Rectangle())
                    }
                    .accessibilityLabel("Sign in with Apple")
                    .accessibilityIdentifier("parentSignIn.button")
                }
            } else {
                Button("Sign in with Apple") { Task { await signIn() } }
                    .buttonStyle(.primary)
                    .accessibilityIdentifier("parentSignIn.button")
            }
        }
        .disabled(isBusy)
    }

    private func signIn() async {
        isBusy = true
        defer { isBusy = false }
        errorMessage = nil
        do {
            let token = try await environment.appleTokens.requestToken()
            try await environment.backend.signInWithApple(idToken: token.idToken,
                                                          nonce: token.nonce)
            await onFinished()
        } catch let error as ASAuthorizationError where error.code == .canceled {
            // Backed out of Apple's sheet (not Swift's CancellationError).
        } catch {
            errorMessage = String(localized: "Couldn't sign in. Please try again.")
        }
    }
}
