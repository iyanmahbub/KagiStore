//
//  SignerSelector.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Resolves a signing configuration to one concrete signer before execution.
///
/// Resolution order for `.automatic`: Core, then Standard, then Native —
/// the first signer that declares every required capability wins. An
/// unsupported explicit choice may use the same order when capability
/// fallback is enabled. Runtime fallback is disabled: once signing starts,
/// every failure is terminal so authorization and verification errors cannot
/// be masked by a second backend.
public struct SignerSelector: Sendable {
    /// Preference order used by the automatic walk.
    public static let preferenceOrder: [SigningBackendSelection] = [.core, .standard, .native]

    public init() {}

    /// Picks a signer for `required` under `configuration`.
    public func select(
        required: SigningCapabilities,
        configuration: SigningConfiguration
    ) throws -> any CodeSigner {
        let requested = configuration.selection

        if requested != .automatic {
            if SigningCompatibility.supports(requested, required: required) {
                return requested.makeSigner()
            }
            guard configuration.allowFallback else {
                throw StoreError.noCompatibleSigner(
                    "\(requested.displayName) does not satisfy \(Self.describe(required))")
            }
        }

        for candidate in Self.preferenceOrder
        where SigningCompatibility.supports(candidate, required: required) {
            return candidate.makeSigner()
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
        if requested != .automatic,
            SigningCompatibility.supports(requested, required: required)
        {
            return [requested]
        }
        if requested != .automatic, !configuration.allowFallback {
            throw StoreError.noCompatibleSigner(
                "\(requested.displayName) does not satisfy \(Self.describe(required))")
        }
        guard let selected = Self.preferenceOrder.first(where: {
            SigningCompatibility.supports($0, required: required)
        }) else {
            throw StoreError.noCompatibleSigner(Self.describe(required))
        }
        return [selected]
    }

    /// Runs `request` through the one backend resolved before execution.
    /// A runtime failure is reported with its attempted and concrete engine;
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
        do {
            let result = try await backend.makeSigner().sign(request)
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
