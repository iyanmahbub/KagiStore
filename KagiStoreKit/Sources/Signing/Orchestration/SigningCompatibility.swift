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
        if id == .core, !allowFallback {
            return required.isSubset(of: NativeSigner().capabilities)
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
