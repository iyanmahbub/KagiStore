//
//  SigningPreset.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// A named, storable signing configuration: which backend, whether
/// fallback is allowed, and whether verification runs afterwards.
public struct SigningPreset: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public var name: String
    public var selection: SigningBackendSelection
    public var allowFallback: Bool
    public var verifyAfterSigning: Bool

    public init(
        id: UUID = UUID(), name: String,
        selection: SigningBackendSelection = .automatic,
        allowFallback: Bool = true,
        verifyAfterSigning: Bool = true
    ) {
        self.id = id
        self.name = name
        self.selection = selection
        self.allowFallback = allowFallback
        self.verifyAfterSigning = verifyAfterSigning
    }

    /// The configuration this preset stands for.
    public var configuration: SigningConfiguration {
        SigningConfiguration(
            selection: selection,
            allowFallback: allowFallback,
            verifyAfterSigning: verifyAfterSigning)
    }
}
