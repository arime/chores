import Foundation

/// Which APNs gateway a token belongs to: sandbox for Debug, production otherwise.
public enum PushEnvironment: String, Codable, Sendable {
    case development
    case production
}
