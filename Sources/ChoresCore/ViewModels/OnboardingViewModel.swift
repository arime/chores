import Foundation
import Observation

/// Why an onboarding step failed; the app target words it.
public enum OnboardingFailure: Equatable, Sendable {
    case bothNamesRequired
    case codeRequired
    case unknownClaimCode
    case claimCodeAlreadyUsed
    case claimCodeExpired
    case tooManyClaimAttempts
    case alreadyClaimed
    case projectUnavailable
    case sessionUnavailable
    case mustSignIn
    case notPermitted
    /// Anything else, shown as it arrives.
    case other(String)
}

/// Starting a family, or claiming a profile with a code.
@MainActor
@Observable
public final class OnboardingViewModel {

    private let backend: ChoresBackend

    public var familyName: String = ""
    public var parentName: String = ""
    public var code: String = ""
    public private(set) var failure: OnboardingFailure?
    public private(set) var isBusy: Bool = false

    public init(backend: ChoresBackend) {
        self.backend = backend
    }

    /// Returns true on success, so the view can tell the session to re-read itself.
    public func createFamily() async -> Bool {
        let family = familyName.trimmingCharacters(in: .whitespacesAndNewlines)
        let parent = parentName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !family.isEmpty, !parent.isEmpty else {
            failure = .bothNamesRequired
            return false
        }

        isBusy = true
        defer { isBusy = false }
        failure = nil

        do {
            _ = try await backend.createFamily(familyName: family, parentName: parent,
                                               timezone: TimeZone.current.identifier)
            return true
        } catch {
            failure = Self.failure(for: error)
            return false
        }
    }

    public func claim() async -> Bool {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !trimmed.isEmpty else {
            failure = .codeRequired
            return false
        }

        isBusy = true
        defer { isBusy = false }
        failure = nil

        do {
            // Keep an Apple sign-in; only a phone with no identity gets an
            // anonymous one.
            if try await backend.currentIdentity() == .none {
                try await backend.signInAnonymously()
            }
            _ = try await backend.claimProfile(code: trimmed)
            return true
        } catch {
            failure = Self.failure(for: error)
            return false
        }
    }

    /// One case per failure, so each keeps its own wording.
    private static func failure(for error: Error) -> OnboardingFailure {
        switch error as? ChoresBackendError {
        case .unknownClaimCode:       .unknownClaimCode
        case .claimCodeAlreadyUsed:   .claimCodeAlreadyUsed
        case .claimCodeExpired:       .claimCodeExpired
        case .tooManyClaimAttempts:   .tooManyClaimAttempts
        case .alreadyClaimed:         .alreadyClaimed
        case .projectUnavailable:     .projectUnavailable
        case .notAuthenticated:       .sessionUnavailable
        // Only `create_family` raises this. Joining with a code does not need
        // Apple, so the message behind this case must not say it does.
        case .mustSignIn:             .mustSignIn
        case .notPermitted:           .notPermitted
        case .underlying(let detail): .other(detail)
        case nil:                     .other(error.localizedDescription)
        }
    }
}
