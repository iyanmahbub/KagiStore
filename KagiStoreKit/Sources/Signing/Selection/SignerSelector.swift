import Foundation

/// Resolves a signing configuration to a concrete signer.
///
/// Resolution order for `.automatic`: Core, then Standard, then Native —
/// the first signer that declares every required capability wins. An
/// explicit selection is honoured when it supports the request; with
/// `allowFallback` the automatic walk takes over, without it the run
/// fails closed. There is no permissive path: a signer never runs a
/// request whose capabilities it has not declared.
public struct SignerSelector: Sendable {
    /// Preference order used by the automatic walk.
    public static let preferenceOrder: [SigningBackendSelection] = [.core, .standard, .native]

    public init() {}

    /// Picks a signer for `required` under `configuration`.
    public func select(required: SigningCapabilities,
                       configuration: SigningConfiguration) throws -> any CodeSigner {
        let requested = configuration.selection

        if requested != .automatic {
            if SigningCompatibility.supports(requested, required: required) {
                return requested.makeSigner()
            }
            guard configuration.allowFallback else {
                throw StoreError.noCompatibleSigner(
                    "\(requested.displayName) does not satisfy \(describe(required))")
            }
        }

        for candidate in Self.preferenceOrder
        where SigningCompatibility.supports(candidate, required: required) {
            return candidate.makeSigner()
        }
        throw StoreError.noCompatibleSigner(describe(required))
    }

    /// Picks a signer for a concrete request, deriving its
    /// requirements from the payload it carries.
    public func select(for request: SigningRequest,
                       configuration: SigningConfiguration) throws -> any CodeSigner {
        try select(required: SigningCompatibility.required(for: request),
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
