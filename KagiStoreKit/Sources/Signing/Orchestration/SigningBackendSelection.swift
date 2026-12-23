//
//  SigningBackendSelection.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The signer a signing configuration asks for.
public enum SigningBackendSelection: String, Codable, CaseIterable, Sendable {
    /// Resolve by capability compatibility, newest capable signer last.
    case automatic
    /// The original KagiStore pipeline.
    case core
    /// The staged resign flow with structural verification.
    case standard
    /// The deep-verification signer.
    case native

    public var displayName: String {
        switch self {
        case .automatic: return "Automatic"
        case .core: return "Core"
        case .standard: return "Standard"
        case .native: return "Native"
        }
    }

    /// Builds the concrete signer this selection names. `.automatic`
    /// resolves through `SignerSelector` instead.
    public func makeSigner() -> any CodeSigner {
        switch self {
        case .automatic:
            return CoreSigner()
        case .core:
            return CoreSigner()
        case .standard:
            return StandardSigner()
        case .native:
            return NativeSigner()
        }
    }
}
