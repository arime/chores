import Foundation
import Observation

public enum SessionState: Equatable, Sendable {
    case loading
    /// No identity at all.
    case signedOut
    /// Signed in with Apple, but bound to no profile.
    case parentWithoutFamily
    /// An anonymous device that has not yet claimed a code.
    case unclaimed
    case parent(Profile)
    case child(Profile)
    /// The backend could not be reached. Not `.unclaimed`, which would ask for a code.
    case unreachable
    /// The backend was reached and refused; the message is the diagnosis.
    case failed(String)
}

/// Decides which of the two modes the app shows, once, at launch.
@MainActor
@Observable
public final class SessionViewModel {

    private let backend: ChoresBackend
    public private(set) var state: SessionState = .loading
    /// The identity behind `state`, which decides Manage's ways out.
    public private(set) var identity: DeviceIdentity = .none

    public init(backend: ChoresBackend) {
        self.backend = backend
    }

    public func start() async {
        state = .loading
        await refresh()
    }

    /// Re-reads identity and profile without resetting to `.loading`.
    public func refresh() async {
        do {
            try await load()
        } catch {
            state = Self.failure(for: error)
        }
    }

    private func load() async throws {
        identity = try await backend.currentIdentity()
        guard identity != .none else {
            state = .signedOut
            return
        }
        guard let profile = try await backend.currentProfile() else {
            state = identity == .signedIn ? .parentWithoutFamily : .unclaimed
            return
        }
        state = profile.role == .parent ? .parent(profile) : .child(profile)
    }

    /// Only connectivity gets the "check your connection" screen.
    private static func failure(for error: Error) -> SessionState {
        switch error as? ChoresBackendError {
        case .projectUnavailable:
            return .unreachable
        case .underlying(let detail):
            return .failed(detail)
        case .some(let known):
            return .failed(String(describing: known))
        case nil:
            return .failed(error.localizedDescription)
        }
    }
}
