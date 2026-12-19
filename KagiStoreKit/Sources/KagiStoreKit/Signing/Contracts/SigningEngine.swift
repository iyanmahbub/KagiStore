import Foundation

/// The signing engine contract.
///
/// Three engines implement it — Core, Standard, and Native — each with
/// its own capability set and verification depth. Callers never reach
/// for a concrete engine directly: `AutomaticSelection` resolves the
/// request's required capabilities to an engine and fails closed when
/// none qualifies.
public protocol SigningEngine: Sendable {
    /// Which selection slot this engine occupies.
    var id: EngineSelection { get }
    /// Human-readable name for logs and UI.
    var displayName: String { get }
    /// What this engine can do; selection fails closed against it.
    var capabilities: SigningCapabilities { get }
    /// Runs the full resigning pipeline for one request.
    func sign(_ request: SigningRequest) async throws -> SigningResult
}

public extension SigningEngine {
    /// True when the engine declares every capability in `required`.
    func supports(_ required: SigningCapabilities) -> Bool {
        required.isSubset(of: capabilities)
    }
}
