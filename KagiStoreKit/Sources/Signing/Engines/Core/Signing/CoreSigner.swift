//
//  CoreSigner.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Core is the policy and execution coordinator for advanced signing.
///
/// It builds a deterministic package-specific plan and validates input,
/// output, identity, profile and injection boundaries before execution. The
/// current cryptographic execution adapter is NativeSigner; Standard is only
/// eligible after an explicit pre-execution capability rejection and opt-in
/// policy. Runtime, authorization, signing and verification failures are
/// terminal and never trigger a second signer.
public struct CoreSigner: CodeSigner {
    public let id = SigningBackendSelection.core
    public let displayName = "Core"
    /// The union of the flows it combines. Standard's capabilities currently
    /// overlap Native's, but keeping the union explicit prevents this selector
    /// from silently losing a Standard-only capability in future revisions.
    public let capabilities: SigningCapabilities =
        NativeSigner().capabilities
            .union(StandardSigner().capabilities)
            .union([.deterministicPlanning, .artifactBoundaryValidation])

    private let allowStandardFallback: Bool

    public init(allowStandardFallback: Bool = false) {
        self.allowStandardFallback = allowStandardFallback
    }

    public func sign(_ request: SigningRequest) async throws -> SigningResult {
        #if canImport(Security)
            // Core's own planning stage is completed before any signer starts.
            // A failed preflight therefore cannot leave a partially mutated IPA
            // or trigger a fallback against uncertain package state.
            let plan = try CoreSigningPlan.prepare(for: request)
            request.report(
                .backendSelection, 0.02,
                detail: "Core plan: \(plan.stages.count) stages · \(plan.injectionCount) injection(s) · \(plan.nestedProfileCount) nested profile(s)")
            request.report(
                .preparing, 0.08,
                detail: "Core preflight validated \(plan.bundleIdentifier) (\(plan.inputByteCount) bytes)")
            let native = NativeSigner()
            let standard = StandardSigner()
            return try await Self.runHybrid(
                required: SigningCompatibility.required(for: request),
                nativeCapabilities: native.capabilities,
                standardCapabilities: standard.capabilities,
                allowStandardFallback: allowStandardFallback,
                nativeOperation: { try await native.sign(request) },
                standardOperation: { try await standard.sign(request) })
        #else
            throw StoreError.signingFailed(
                "Signing requires the platform security framework.")
        #endif
    }

    /// Runs one compatible backend. Standard is transitioned to only after a
    /// pre-execution Native capability rejection; a thrown backend error never
    /// triggers a second signing attempt. Kept internal so the transition and
    /// reporting policy can be tested independently of cryptographic signing.
    static func runHybrid(
        required: SigningCapabilities,
        nativeCapabilities: SigningCapabilities,
        standardCapabilities: SigningCapabilities,
        allowStandardFallback: Bool,
        nativeOperation: @Sendable () async throws -> SigningResult,
        standardOperation: @Sendable () async throws -> SigningResult
    ) async throws -> SigningResult {
        if required.isSubset(of: nativeCapabilities) {
            do {
                return try await nativeOperation().withExecutionBackend(
                    id: SigningBackendSelection.native.rawValue,
                    name: SigningBackendSelection.native.displayName)
            } catch {
                if isCancellation(error) { throw CancellationError() }
                let causes = (error as? SigningRunFailure)?.failures
                    ?? [error.localizedDescription]
                throw SigningRunFailure(
                    attemptedBackends: [.core],
                    executedBackend: .native,
                    failures: causes.map { "Native failed: \($0)" })
            }
        }

        let nativeRejection = capabilityRejection(
            backend: .native, required: required, available: nativeCapabilities)
        guard allowStandardFallback else {
            throw SigningRunFailure(
                attemptedBackends: [.core],
                failures: [nativeRejection, "Standard fallback is disabled by signing policy."])
        }
        guard required.isSubset(of: standardCapabilities) else {
            throw SigningRunFailure(
                attemptedBackends: [.core],
                failures: [
                    nativeRejection,
                    capabilityRejection(
                        backend: .standard, required: required,
                        available: standardCapabilities),
                ])
        }

        // Capability fallback is a transition before execution, not a retry.
        // If the caller cancelled after selection, do not start Standard.
        try Task.checkCancellation()
        do {
            return try await standardOperation().withExecutionBackend(
                id: SigningBackendSelection.standard.rawValue,
                name: SigningBackendSelection.standard.displayName)
        } catch {
            if isCancellation(error) { throw CancellationError() }
            let causes = (error as? SigningRunFailure)?.failures
                ?? [error.localizedDescription]
            throw SigningRunFailure(
                attemptedBackends: [.core, .standard],
                executedBackend: .standard,
                failures: [nativeRejection] + causes.map { "Standard failed: \($0)" })
        }
    }

    private static func isCancellation(_ error: any Error) -> Bool {
        Task.isCancelled || error is CancellationError
            || (error as? StoreError) == .cancelled
    }

    private static func capabilityRejection(
        backend: SigningBackendSelection,
        required: SigningCapabilities,
        available: SigningCapabilities
    ) -> String {
        let missing = required.subtracting(available)
        return "\(backend.displayName) capability negotiation rejected the request (missing raw capability bits \(missing.rawValue))."
    }
}
