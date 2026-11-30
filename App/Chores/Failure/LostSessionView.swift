import SwiftUI

/// A set-up device whose profile is gone: a new code first, signing in second.
struct LostSessionView: View {
    let onReclaim: () -> Void
    let onSignIn: () -> Void

    var body: some View {
        OnboardingScaffold(kicker: Text("Something's wrong"), title: Text("This device isn't set up")) {
            Text("Ask a parent to open Manage → People and show you a new code.")
                .font(.system(size: 15))
                .lineSpacing(15 * 0.5)
                .foregroundStyle(Theme.neutral300)
                .frame(maxWidth: 300, alignment: .leading)
        } footer: {
            VStack(spacing: 10) {
                Button("Enter a code") { onReclaim() }
                    .buttonStyle(.primary)
                    .accessibilityIdentifier("lostSession.reclaim")

                Button("I'm a parent — sign in") { onSignIn() }
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.neutral500)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 44)
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("lostSession.signIn")
            }
        }
    }
}

#Preview { LostSessionView(onReclaim: {}, onSignIn: {}) }
