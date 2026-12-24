//
//  SignerSelector.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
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

    /// Backends to attempt for `required`, in order: an explicit
    /// selection first, then the automatic preference walk — the walk
    /// joins only when the configuration allows falling back (or made
    /// no explicit choice), so a fail-closed run never drifts to a
    /// different backend than the one it picked.
    static func candidates(
        required: SigningCapabilities,
        configuration: SigningConfiguration
    )
        throws -> [SigningBackendSelection]
    {
        let requested = configuration.selection
        var ordered: [SigningBackendSelection] = []
        if requested != .automatic {
            if SigningCompatibility.supports(requested, required: required) {
                ordered.append(requested)
            } else {
                guard configuration.allowFallback else {
                    throw StoreError.noCompatibleSigner(
                        "\(requested.displayName) does not satisfy \(Self.describe(required))")
                }
            }
        }
        if requested == .automatic || configuration.allowFallback {
            for candidate in Self.preferenceOrder
            where !ordered.contains(candidate)
                && SigningCompatibility.supports(candidate, required: required)
            {
                ordered.append(candidate)
            }
        }
        guard !ordered.isEmpty else {
            throw StoreError.noCompatibleSigner(Self.describe(required))
        }
        return ordered
    }

    /// Runs `request` through the chosen backend and, when the
    /// configuration allows fallback, on to the next compatible
    /// candidate if a run fails. Returns the result together with a
    /// report naming the backend that finished and any fallback
    /// warnings collected on the way.
    public func run(
        for request: SigningRequest,
        configuration: SigningConfiguration
    ) async throws
        -> (result: SigningResult, report: SigningReport)
    {
        let ordered = try Self.candidates(
            required: SigningCompatibility.required(for: request),
            configuration: configuration)
        let started = Date()
        var warnings: [String] = []
        var attemptedBackends: [SigningBackendSelection] = []
        var failures: [String] = []
        for (index, backend) in ordered.enumerated() {
            attemptedBackends.append(backend)
            do {
                let result = try await backend.makeSigner().sign(request)
                let report = SigningReport(
                    backendID: backend.rawValue,
                    backendDisplayName: backend.displayName,
                    signedImages: result.signedImageCount,
                    durationSeconds: Date().timeIntervalSince(started),
                    warnings: warnings + result.warnings)
                let enriched = result.withMetadata(
                    displayName: nil, version: nil,
                    backendID: backend.rawValue,
                    backendName: backend.displayName,
                    certificateFingerprint: nil, certificateName: nil,
                    presetID: nil, presetName: nil,
                    warnings: report.warnings)
                return (enriched, report)
            } catch {
                // Cancellation is a caller decision, never a backend failure
                // eligible for fallback to another signing engine.
                if Task.isCancelled || error is CancellationError
                    || (error as? StoreError) == .cancelled
                {
                    throw CancellationError()
                }
                guard Self.permitsFallback(after: error),
                    let eligible = error as? EligibleSignerFallbackError
                else {
                    // Authorization, signing, verification, and unclassified
                    // failures are terminal; never probe another backend. If
                    // a prior startup fallback was attempted, retain both the
                    // original rationale and this terminal failure.
                    guard !failures.isEmpty else { throw error }
                    failures.append("\(backend.displayName) failed terminally: \(error.localizedDescription)")
                    throw SigningRunFailure(
                        attemptedBackends: attemptedBackends,
                        failures: failures)
                }
                let diagnostic = "\(backend.displayName) could not start signing: \(eligible.localizedDescription)"
                failures.append(diagnostic)
                guard configuration.allowFallback, index < ordered.count - 1 else {
                    throw eligible
                }
                warnings.append(diagnostic)
            }
        }
        throw StoreError.noCompatibleSigner(
            Self.describe(
                SigningCompatibility.required(for: request)))
    }

    static func permitsFallback(after error: Error) -> Bool {
        error is EligibleSignerFallbackError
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
