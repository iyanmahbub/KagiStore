import Foundation

/// Resolves a signing configuration to a concrete engine.
///
/// Resolution order for `.automatic`: Core, then Standard, then Native —
/// the first engine that declares every required capability wins. An
/// explicit selection is honoured when it supports the request; with
/// `allowFallback` the automatic walk takes over, without it the run
/// fails closed. There is no permissive path: an engine never runs a
/// request whose capabilities it has not declared.
public struct AutomaticSelection: Sendable {
    /// Preference order used by the automatic walk.
    public static let preferenceOrder: [EngineSelection] = [.core, .standard, .native]

    public init() {}

    /// Picks an engine for `required` under `configuration`.
    public func select(required: SigningCapabilities,
                       configuration: SigningConfiguration) throws -> any SigningEngine {
        let requested = configuration.selection

        if requested != .automatic {
            if EngineCompatibility.supports(requested, required: required) {
                return requested.makeEngine()
            }
            guard configuration.allowFallback else {
                throw StoreError.noCompatibleEngine(
                    "\(requested.displayName) does not satisfy \(describe(required))")
            }
        }

        for candidate in Self.preferenceOrder
        where EngineCompatibility.supports(candidate, required: required) {
            return candidate.makeEngine()
        }
        throw StoreError.noCompatibleEngine(describe(required))
    }

    /// Picks an engine for a concrete request, deriving its
    /// requirements from the payload it carries.
    public func select(for request: SigningRequest,
                       configuration: SigningConfiguration) throws -> any SigningEngine {
        try select(required: EngineCompatibility.required(for: request),
                   configuration: configuration)
    }

    private func describe(_ capabilities: SigningCapabilities) -> String {
        let names: [(SigningCapabilities, String)] = [
            (.metadataEdits, "metadata edits"),
            (.tweakInjection, "tweak injection"),
            (.deepVerification, "deep verification"),
        ]
        let missing = names.filter { capabilities.contains($0.0) }.map(\.1)
        if missing.isEmpty {
            return "the baseline signing capabilities"
        }
        return missing.joined(separator: ", ")
    }
}
