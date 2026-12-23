//
//  OnDeviceSigner.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Resolves the signing backend for on-device runs through the same
/// fail-closed selector the install pipeline uses — one selection
/// policy everywhere.
public struct OnDeviceSigner: Sendable {
    private let selector: SignerSelector

    public init(selector: SignerSelector = SignerSelector()) {
        self.selector = selector
    }

    public func signer(for configuration: SigningConfiguration) throws
        -> any CodeSigner
    {
        try selector.select(
            required: .baseline,
            configuration: configuration)
    }

    public func signer(
        for configuration: SigningConfiguration,
        requiring capabilities: SigningCapabilities
    ) throws
        -> any CodeSigner
    {
        try selector.select(
            required: capabilities,
            configuration: configuration)
    }
}
