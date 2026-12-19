import Foundation

/// Policy that governs how a signing run picks and runs its engine.
public struct SigningConfiguration: Sendable, Codable, Equatable {
    /// Which engine to use; `.automatic` walks the compatibility table.
    public var selection: EngineSelection
    /// When an explicitly selected engine fails, whether the run may
    /// fall back to the automatic choice instead of aborting.
    public var allowFallback: Bool
    /// Run post-sign verification before reporting success.
    public var verifyAfterSigning: Bool

    public init(selection: EngineSelection = .automatic,
                allowFallback: Bool = true,
                verifyAfterSigning: Bool = true) {
        self.selection = selection
        self.allowFallback = allowFallback
        self.verifyAfterSigning = verifyAfterSigning
    }

    public static let `default` = SigningConfiguration()
}
