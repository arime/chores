import Foundation

struct AppleToken: Equatable, Sendable {
    let idToken: String
    let nonce: String
}

/// Where the Apple identity token comes from; stubbed in UI tests, which cannot
/// drive Apple's sheet.
protocol AppleTokenProviding: Sendable {
    /// False when tapping goes nowhere near Apple, so the view can render an
    /// ordinary button instead of one that promises a sheet it will not show.
    var presentsSystemUI: Bool { get }
    func requestToken() async throws -> AppleToken
}

/// Always the same token, so a relaunch in a UI test is the same person.
struct StubAppleTokenProvider: AppleTokenProviding {
    let presentsSystemUI = false
    func requestToken() async throws -> AppleToken {
        AppleToken(idToken: "ui-testing-parent", nonce: "ui-testing-nonce")
    }
}
