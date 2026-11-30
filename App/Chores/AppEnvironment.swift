import Foundation
import ChoresCore

/// Owns the app's long-lived collaborators. One instance, created at launch.
@MainActor
final class AppEnvironment {
    let backend: any ChoresBackend
    let snapshotCache: SnapshotCache
    let outbox: Outbox
    let appleTokens: any AppleTokenProviding
    let pushRegistrar: PushRegistrar
    /// The real clock, except on a fixture launched with `-frozenNow`.
    let clock: @Sendable () -> Date

    /// `pushTokens` is the real store only for the live backend.
    init(backend: any ChoresBackend, directory: URL, appleTokens: any AppleTokenProviding,
         pushTokens: any PushTokenStore = MemoryPushTokenStore(),
         clock: @escaping @Sendable () -> Date = { Date() }) {
        self.backend = backend
        self.snapshotCache = SnapshotCache(directory: directory)
        self.outbox = Outbox(directory: directory, backend: backend)
        self.appleTokens = appleTokens
        self.pushRegistrar = PushRegistrar(backend: backend, environment: Self.pushEnvironment,
                                           store: pushTokens)
        self.clock = clock
    }

    /// Debug builds hold sandbox tokens; archived builds production ones.
    private static var pushEnvironment: PushEnvironment {
        #if DEBUG
        return .development
        #else
        return .production
        #endif
    }

    /// UI tests run against the in-memory backend.
    static let uiTestFlag = "-ui-testing"

    /// Starts claimed as a child with chores every day, since kid mode for real
    /// takes two devices.
    static let uiTestKidFlag = "-ui-testing-kid"

    /// A device that remembers being claimed, on an empty backend: `LostSessionView`.
    static let uiTestLostSessionFlag = "-ui-testing-lost-session"

    /// The App Store screenshot fixtures, a lived-in family from each side. Used
    /// by `tools/screenshots.sh` only; tests keep their small fixtures.
    static let screenshotParentFlag = "-screenshots-parent"
    static let screenshotKidFlag = "-screenshots-kid"

    /// Pins a fixture's clock, e.g. `-frozenNow 2026-09-27T18:30:00+03:00`, to
    /// show the Sunday wrap-up card. The live app ignores it.
    static let frozenNowFlag = "-frozenNow"

    private static var frozenNow: Date? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: frozenNowFlag),
              index + 1 < arguments.count else { return nil }
        return ISO8601DateFormatter().date(from: arguments[index + 1])
    }

    static var isUITesting: Bool {
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains(uiTestFlag)
            || arguments.contains(uiTestKidFlag)
            || arguments.contains(uiTestLostSessionFlag)
            || arguments.contains(screenshotParentFlag)
            || arguments.contains(screenshotKidFlag)
    }

    /// The names in the screenshots, per language. Not in the string catalogue,
    /// because no user ever sees them.
    private static var screenshotFamily:
        (family: String, parent: String, children: [String], chores: [String]) {
        if Locale.current.language.languageCode?.identifier == "fi" {
            return ("Koti", "Äiti",
                    ["Aino", "Eero", "Väinö"],
                    ["Roskat", "Tiskit", "Imurointi", "Sängyn petaus", "Kissan ruoka", "Pyykit"])
        }
        return ("Home", "Mum",
                ["Ada", "Oscar", "Iris"],
                ["Bins", "Dishes", "Vacuum", "Make bed", "Feed the cat", "Laundry"])
    }

    /// Set once a device resolves to a profile; shared with `RootView`.
    static let hasBeenClaimedKey = "device.hasBeenClaimed"

    /// A dismissed wrap-up card: the prefix for the parent, plus a profile id
    /// for a child.
    static let wrapUpDismissedKeyPrefix = "wrapUpDismissedWeek"

    /// Points a Debug build at the hosted project.
    static let hostedFlag = "-hosted"

    /// Debug talks to the local stack, Release always to the hosted project, so
    /// a distributed build has no path to a laptop.
    private static var credentials: (url: String, anonKey: String) {
        #if DEBUG
        if !ProcessInfo.processInfo.arguments.contains(hostedFlag) {
            return (Secrets.Local.supabaseURL, Secrets.Local.supabaseAnonKey)
        }
        #endif
        return (Secrets.Hosted.supabaseURL, Secrets.Hosted.supabaseAnonKey)
    }

    static func live() -> AppEnvironment {
        let arguments = ProcessInfo.processInfo.arguments
        if isUITesting {
            // The simulator keeps defaults between runs.
            if arguments.contains(uiTestLostSessionFlag) {
                UserDefaults.standard.set(true, forKey: hasBeenClaimedKey)
            } else {
                UserDefaults.standard.removeObject(forKey: hasBeenClaimedKey)
            }
            // So a fixture can show the wrap-up card again.
            for key in UserDefaults.standard.dictionaryRepresentation().keys
            where key.hasPrefix(wrapUpDismissedKeyPrefix) {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        if arguments.contains(screenshotParentFlag) || arguments.contains(screenshotKidFlag) {
            let content = screenshotFamily
            let now = frozenNow ?? Date()
            let backend = InMemoryChoresBackend()
            backend.seedDemoFamily(
                familyName: content.family,
                parentName: content.parent,
                childNames: content.children,
                childColors: ProfilePalette.options,
                choreNames: content.chores,
                now: now,
                // The second child, whose day is halfway done.
                claimingChildAt: arguments.contains(screenshotKidFlag) ? 1 : nil)
            return AppEnvironment(
                backend: backend,
                directory: FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString),
                appleTokens: StubAppleTokenProvider(),
                clock: { now })
        }
        if arguments.contains(uiTestKidFlag) {
            let now = frozenNow ?? Date()
            let backend = InMemoryChoresBackend()
            backend.seedClaimedChild(childName: "Kid",
                                     choreNames: ["Bins", "Dishes"],
                                     onISOWeekdays: Array(1...7))
            return AppEnvironment(
                backend: backend,
                directory: FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString),
                appleTokens: StubAppleTokenProvider(),
                clock: { now })
        }
        if arguments.contains(uiTestFlag) {
            return .preview()
        }
        if arguments.contains(uiTestLostSessionFlag) {
            // A session with no profile, which `.preview()` would not have.
            let backend = InMemoryChoresBackend()
            backend.seedLostSession()
            return AppEnvironment(
                backend: backend,
                directory: FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString),
                appleTokens: StubAppleTokenProvider())
        }
        let (urlString, anonKey) = credentials
        guard let url = URL(string: urlString), url.host != nil, !anonKey.isEmpty else {
            fatalError("""
                Secrets.swift is missing or incomplete.
                Copy Secrets.swift.example to Secrets.swift and fill in both
                Local and Hosted.
                """)
        }
        return AppEnvironment(
            backend: SupabaseChoresBackend(url: url, anonKey: anonKey),
            directory: SnapshotCache.defaultDirectory(),
            appleTokens: isUITesting ? StubAppleTokenProvider() : AppleSignInProvider(),
            pushTokens: UserDefaultsPushTokenStore())
    }

    /// In-memory, with a fresh temporary directory each call.
    static func preview() -> AppEnvironment {
        AppEnvironment(
            backend: InMemoryChoresBackend(),
            directory: FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString),
            appleTokens: StubAppleTokenProvider())
    }
}
