import Foundation

/// The app's name and version, read from the bundle. The home screen says
/// "Chores" while the App Store says "Snappy Chores"; this follows the phone.
enum AppIdentity {
    /// Resolved the way the home screen does.
    static var displayName: String {
        let info = Bundle.main.infoDictionary
        return info?["CFBundleDisplayName"] as? String
            ?? info?["CFBundleName"] as? String
            ?? "Chores"
    }

    /// `MARKETING_VERSION`.
    static var marketingVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }

    /// `CURRENT_PROJECT_VERSION`; `tools/build-commit.sh` maps it to a commit.
    static var build: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
    }

    /// "Chores 1.4.0 (2)". Not localized.
    static var summary: String {
        let version = [marketingVersion, build.isEmpty ? "" : "(\(build))"]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return version.isEmpty ? displayName : "\(displayName) \(version)"
    }
}
