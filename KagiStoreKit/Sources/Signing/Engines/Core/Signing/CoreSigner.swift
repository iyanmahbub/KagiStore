//
//  CoreSigner.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The composite Core selection currently executes Native directly. It does
/// not retry Standard after a Native runtime failure: both share signing,
/// authorization, and verification stages, so no production pre-signing
/// Native-only failure has been identified that Standard can safely recover.
/// Capability fallback is resolved before execution by `SignerSelector`.
public struct CoreSigner: CodeSigner {
    public let id = SigningBackendSelection.core
    public let displayName = "Core"
    /// The union of the flows it combines: Native's set already
    /// covers everything Standard declares.
    public let capabilities: SigningCapabilities = NativeSigner().capabilities

    public init() {}

    public func sign(_ request: SigningRequest) async throws -> SigningResult {
        #if canImport(Security)
            let native = NativeSigner()
            return try await native.sign(request).withExecutionBackend(
                id: native.id.rawValue, name: native.displayName)
        #else
            throw StoreError.signingFailed(
                "Signing requires the platform security framework.")
        #endif
    }
}
