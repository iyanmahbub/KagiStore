//
//  SigningCompatibility.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Capability tables used to decide which signer may run.
///
/// The table is the single source of truth for signer support: a
/// capability that no signer declares can never be satisfied, and a
/// request requiring it fails closed instead of degrading silently.
public enum SigningCompatibility {
    /// Capabilities declared by each concrete signer.
    public static func capabilities(of id: SigningBackendSelection) -> SigningCapabilities {
        switch id {
        case .auto:
            // The router can reach anything one of the three engines can do.
            return AutoSigner().capabilities
        case .core:
            return CoreSigner().capabilities
        case .standard:
            return StandardSigner().capabilities
        case .native:
            return NativeSigner().capabilities
        }
    }

    /// True when the named signer declares every required capability. Core
    /// can negotiate Standard-only capabilities only when fallback is explicit.
    public static func supports(
        _ id: SigningBackendSelection,
        required: SigningCapabilities,
        allowFallback: Bool = false
    ) -> Bool {
        if id == .core {
            let coreCapabilities = CoreSigner().capabilities
            if required.isSubset(of: coreCapabilities) { return true }
            // Standard is eligible only when the user enabled the explicit
            // pre-execution capability fallback policy.
            return allowFallback
                && required.isSubset(of: StandardSigner().capabilities)
        }
        if id == .auto {
            // Auto is satisfied when *some* engine is: it will run that one.
            return [SigningBackendSelection.core, .native, .standard].contains {
                required.isSubset(of: capabilities(of: $0))
            }
        }
        return required.isSubset(of: capabilities(of: id))
    }

    /// The capabilities one request demands of a signer: the baseline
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
