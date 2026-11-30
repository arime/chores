import Foundation

/// The support and privacy pages from `docs/site/`, linked from parent mode only.
enum AppLinks {
    private static let base = URL(string: "https://arime.github.io/chores/")!

    static var privacyPolicy: URL { localized("privacy") }
    static var support: URL { localized("support") }

    /// The Finnish page is one path component down; other languages get English.
    private static func localized(_ page: String) -> URL {
        let url = base.appendingPathComponent(page)
        guard Locale.current.language.languageCode?.identifier == "fi" else { return url }
        return url.appendingPathComponent("fi")
    }

}
