import Foundation
import Supabase

/// Maps transport and PostgREST failures, including the custom SQLSTATEs of
/// the database functions, to `ChoresBackendError`.
public enum SupabaseErrorMapping {

    public static func map(_ error: Error) -> ChoresBackendError {
        if let alreadyMapped = error as? ChoresBackendError { return alreadyMapped }

        if let postgrestError = error as? PostgrestError {
            switch postgrestError.code {
            case "P0001": return .unknownClaimCode
            case "P0002": return .claimCodeAlreadyUsed
            case "P0003": return .claimCodeExpired
            case "P0004": return .mustSignIn
            case "P0005": return .notPermitted
            case "P0006": return .tooManyClaimAttempts
            default:      return .underlying(postgrestError.message)
            }
        }

        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost,
                 .networkConnectionLost, .timedOut, .dnsLookupFailed,
                 .internationalRoamingOff, .dataNotAllowed:
                // Offline and a paused project look the same from here.
                return .projectUnavailable
            default:
                return .underlying(urlError.localizedDescription)
            }
        }

        return .underlying(error.localizedDescription)
    }
}
