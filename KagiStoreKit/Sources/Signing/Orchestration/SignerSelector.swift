//
//  SignerSelector.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Resolves a signing configuration to one concrete signer before execution.
///
/// Auto is the default. An unsupported explicit choice may use the
/// Core, Standard, Native preference order only when capability fallback
/// is explicitly enabled. Runtime fallback is disabled: once signing starts,
/// every failure is terminal so authorization and verification errors cannot
/// be masked by a second backend.
public struct SignerSelector: Sendable {
    /// Preference order used only for opt-in fallback from an explicit engine.
    public static let preferenceOrder: [SigningBackendSelection] = [.core, .standard, .native]

    public init() {}

    /// Picks a signer for `required` under `configuration`.
    public func select(
        required: SigningCapabilities,
        configuration: SigningConfiguration
    ) throws -> any CodeSigner {
        let requested = configuration.selection

        if SigningCompatibility.supports(
            requested, required: required, allowFallback: configuration.allowFallback)
        {
            return requested.makeSigner(allowFallback: configuration.allowFallback)
        }
        guard configuration.allowFallback else {
            throw StoreError.noCompatibleSigner(
                "\(requested.displayName) does not satisfy \(Self.describe(required))")
        }

        for candidate in Self.preferenceOrder
        where SigningCompatibility.supports(
            candidate, required: required, allowFallback: configuration.allowFallback)
        {
            return candidate.makeSigner(allowFallback: configuration.allowFallback)
        }
        throw StoreError.noCompatibleSigner(Self.describe(required))
    }

    /// Picks a signer for a concrete request, deriving its
    /// requirements from the payload it carries.
    public func select(
        for request: SigningRequest,
        configuration: SigningConfiguration
    ) throws -> any CodeSigner {
        try select(
            required: SigningCompatibility.required(for: request),
            configuration: configuration)
    }

    /// Selects exactly one backend before execution. This list is intentionally
    /// never a retry plan: fallback is only a pre-execution capability choice.
    static func candidates(
        required: SigningCapabilities,
        configuration: SigningConfiguration
    )
        throws -> [SigningBackendSelection]
    {
        let requested = configuration.selection
        if SigningCompatibility.supports(
            requested, required: required, allowFallback: configuration.allowFallback)
        {
            return [requested]
        }
        if !configuration.allowFallback {
            throw StoreError.noCompatibleSigner(
                "\(requested.displayName) does not satisfy \(Self.describe(required))")
        }
        guard
            let selected = Self.preferenceOrder.first(where: {
                SigningCompatibility.supports(
                    $0, required: required, allowFallback: configuration.allowFallback)
            })
        else {
            throw StoreError.noCompatibleSigner(Self.describe(required))
        }
        return [selected]
    }

    /// Runs `request` through the one backend resolved before execution.
    /// A runtime failure is reported with its attempted and concrete backend;
    /// it is never retried through another signer.
    public func run(
        for request: SigningRequest,
        configuration: SigningConfiguration
    ) async throws
        -> (result: SigningResult, report: SigningReport)
    {
        let ordered = try Self.candidates(
            required: SigningCompatibility.required(for: request),
            configuration: configuration)
        guard let backend = ordered.first else {
            throw StoreError.noCompatibleSigner(
                Self.describe(SigningCompatibility.required(for: request)))
        }
        let started = Date()
        let signer: any CodeSigner
        if backend == .core {
            signer = CoreSigner(
                allowStandardFallback: configuration.allowFallback)
        } else {
            signer = backend.makeSigner()
        }
        do {
            let result = try await signer.sign(request)
            let executedBackendID = result.executedBackendID ?? backend.rawValue
            let executedBackendName = result.executedBackendName ?? backend.displayName
            let report = SigningReport(
                backendID: backend.rawValue,
                backendDisplayName: backend.displayName,
                executedBackendID: executedBackendID,
                executedBackendDisplayName: executedBackendName,
                signedImages: result.signedImageCount,
                durationSeconds: Date().timeIntervalSince(started),
                warnings: result.warnings)
            let enriched = result.withMetadata(
                displayName: nil, version: nil,
                backendID: backend.rawValue,
                backendName: backend.displayName,
                certificateFingerprint: nil, certificateName: nil,
                presetID: nil, presetName: nil,
                warnings: report.warnings,
                executedBackendID: executedBackendID,
                executedBackendName: executedBackendName)
            return (enriched, report)
        } catch {
            if Task.isCancelled || error is CancellationError
                || (error as? StoreError) == .cancelled
            {
                throw CancellationError()
            }
            if let failure = error as? SigningRunFailure {
                // Core reports its actual inner backend and preserves both
                // capability-transition diagnostics and terminal causes.
                throw failure
            }
            let executedBackend: SigningBackendSelection?
            #if canImport(Security)
                executedBackend = backend == .core ? .native : backend
            #else
                executedBackend = nil
            #endif
            throw SigningRunFailure(
                attemptedBackends: [backend],
                executedBackend: executedBackend,
                failures: ["\(backend.displayName) failed: \(error.localizedDescription)"])
        }
    }

    private static func describe(_ capabilities: SigningCapabilities) -> String {
        let names: [(SigningCapabilities, String)] = [
            (.bundleStaging, "bundle staging"),
            (.metadataEdits, "metadata edits"),
            (.tweakInjection, "tweak injection"),
            (.entitlementsRewrite, "entitlement rewriting"),
            (.profileEmbedding, "profile embedding"),
            (.multiImageSigning, "multi-image signing"),
            (.structuralVerification, "structural verification"),
            (.deepVerification, "deep verification"),
            (.deterministicPlanning, "deterministic planning"),
            (.artifactBoundaryValidation, "artifact boundary validation"),
        ]
        let described = names.filter { capabilities.contains($0.0) }.map(\.1)
        let known = names.reduce(into: SigningCapabilities(rawValue: 0)) {
            $0.insert($1.0)
        }
        let unknownBits = capabilities.rawValue & ~known.rawValue
        var details = described
        if unknownBits != 0 {
            details.append("unknown capability bits 0x\(String(unknownBits, radix: 16))")
        }
        return details.isEmpty
            ? "the baseline signing capabilities"
            : details.joined(separator: ", ")
    }
}
