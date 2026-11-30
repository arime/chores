import Foundation

/// Remembers the APNs token between launches, so a sign-out before UIKit hands
/// it over again can still remove this phone's registration.
public protocol PushTokenStore: Sendable {
    func load() -> String?
    func save(_ token: String)
}

public struct UserDefaultsPushTokenStore: PushTokenStore {
    private static let key = "push.deviceToken"

    public init() {}

    public func load() -> String? { UserDefaults.standard.string(forKey: Self.key) }
    public func save(_ token: String) { UserDefaults.standard.set(token, forKey: Self.key) }
}

/// For tests and in-memory fixtures, which must not touch a real phone's token.
public final class MemoryPushTokenStore: PushTokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var token: String?

    public init(token: String? = nil) {
        self.token = token
    }

    public func load() -> String? { lock.withLock { token } }
    public func save(_ token: String) { lock.withLock { self.token = token } }
}

/// Registers this phone's APNs token once both the token and the parent profile
/// are known, in whichever order they arrive, and removes it when the session
/// ends.
public actor PushRegistrar {
    private let backend: any ChoresBackend
    private let environment: PushEnvironment
    private let store: any PushTokenStore

    private var token: String?
    private var parent: Profile?
    /// What was last sent, so a repeat arrival does not hit the server again.
    private var registered: (token: String, profileID: UUID)?

    public init(backend: any ChoresBackend, environment: PushEnvironment,
                store: any PushTokenStore) {
        self.backend = backend
        self.environment = environment
        self.store = store
        self.token = store.load()
    }

    public func tokenDidArrive(_ token: String) async {
        self.token = token
        store.save(token)
        await registerIfReady()
    }

    /// Called on every launch into parent mode, so a changed token reaches the server.
    public func parentDidAppear(_ profile: Profile) async {
        parent = profile
        await registerIfReady()
    }

    /// Call before ending the session; afterwards there is no identity to
    /// delete with. If it throws, do not end the session, or the phone keeps
    /// receiving the old family's reminders.
    public func sessionWillEnd() async throws {
        parent = nil
        registered = nil
        guard let token else { return }
        try await backend.forgetDeviceToken(token)
    }

    private func registerIfReady() async {
        guard let token, let parent else { return }
        if let registered, registered.token == token, registered.profileID == parent.id {
            return
        }
        do {
            try await backend.registerDeviceToken(token, environment: environment)
            registered = (token, parent.id)
        } catch {
            // Offline, or refused. The next launch into parent mode tries again;
            // nothing else in the app depends on this having worked.
        }
    }
}
