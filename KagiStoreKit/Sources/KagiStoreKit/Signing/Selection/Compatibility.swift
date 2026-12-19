import Foundation

/// Capability tables used to decide which engine may run.
///
/// The table is the single source of truth for engine support: a
/// capability that no engine declares can never be satisfied, and a
/// request requiring it fails closed instead of degrading silently.
public enum EngineCompatibility {
    /// Capabilities declared by each concrete engine.
    public static func capabilities(of id: EngineSelection) -> SigningCapabilities {
        switch id {
        case .core:
            return CoreSigningEngine().capabilities
        case .standard:
            return StandardSigningEngine().capabilities
        case .native:
            return NativeSigningEngine().capabilities
        case .automatic:
            return []
        }
    }

    /// True when the named engine declares every required capability.
    public static func supports(_ id: EngineSelection,
                               required: SigningCapabilities) -> Bool {
        guard id != .automatic else { return false }
        return required.isSubset(of: capabilities(of: id))
    }

    /// The capabilities one request demands of an engine: the baseline
    /// plus whatever the request's own payload requires.
    public static func required(for request: SigningRequest) -> SigningCapabilities {
        var required = SigningCapabilities.baseline
        if request.edits != nil, !(request.edits?.isEmpty ?? true) {
            required.insert(.metadataEdits)
        }
        if !request.injections.isEmpty {
            required.insert(.tweakInjection)
        }
        return required
    }
}
