import Foundation

/// Domain errors with user-facing recovery guidance.
public enum KagiError: LocalizedError {
    case unavailable(String)

    public var errorDescription: String? { "The requested operation is unavailable." }
    public var recoverySuggestion: String? { "Try again later or check the configuration." }
}

/// Asynchronous lifecycle contract shared by app services.
public protocol AppService: Sendable {
    func start() async throws
}
