//
//  CoreSigner.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Core is KagiStore's advanced, independently orchestrated signing engine.
///
/// It creates a deterministic request plan, validates artifact and credential
/// boundaries, reconciles explicit per-bundle profile assignments, and runs
/// its own staged executor over KagiStore's shared Mach-O/CMS primitives.
/// Standard is considered only after a pre-execution Core capability rejection
/// and explicit policy opt-in. Runtime, authorization, signing and verification
/// failures are terminal and never trigger a second signer.
public struct CoreSigner: CodeSigner {
    public let id = SigningBackendSelection.core
    public let displayName = "Core"

    /// Core's own planning and artifact-safety capabilities plus the complete
    /// staged signing feature set implemented by CoreSigningExecutor.
    public let capabilities: SigningCapabilities = [
        .bundleStaging, .metadataEdits, .tweakInjection, .entitlementsRewrite,
        .profileEmbedding, .multiImageSigning, .structuralVerification,
        .deepVerification, .deterministicPlanning, .artifactBoundaryValidation,
    ]

    private let allowStandardFallback: Bool

    public init(allowStandardFallback: Bool = false) {
        self.allowStandardFallback = allowStandardFallback
    }

    public func sign(_ request: SigningRequest) async throws -> SigningResult {
        #if canImport(Security)
            let plan = try CoreSigningPlan.prepare(for: request)
            request.report(
                .backendSelection, 0.02,
                detail: "Core plan: \(plan.stages.count) stages · "
                    + "\(plan.profileAssignments.count) explicit profile assignment(s) · "
                    + "\(plan.injectionCount) injection(s)")
            request.report(
                .preparing, 0.08,
                detail: "Core preflight validated \(plan.bundleIdentifier) "
                    + "(\(plan.inputByteCount) bytes)")

            let executor = CoreSigningExecutor()
            let standard = StandardSigner()
            return try await Self.runCorePipeline(
                required: plan.requiredCapabilities,
                coreCapabilities: capabilities,
                standardCapabilities: standard.capabilities,
                allowStandardFallback: allowStandardFallback,
                coreOperation: { try await executor.sign(request, plan: plan) },
                standardOperation: { try await standard.sign(request) })
        #else
            throw StoreError.signingFailed(
                "Signing requires the platform security framework.")
        #endif
    }

    /// Runs Core when its declared capabilities satisfy the request. Standard
    /// can start only after Core rejects the request before execution and only
    /// when the user explicitly enabled capability fallback.
    static func runCorePipeline(
        required: SigningCapabilities,
        coreCapabilities: SigningCapabilities,
        standardCapabilities: SigningCapabilities,
        allowStandardFallback: Bool,
        coreOperation: @Sendable () async throws -> SigningResult,
        standardOperation: @Sendable () async throws -> SigningResult
    ) async throws -> SigningResult {
        if required.isSubset(of: coreCapabilities) {
            do {
                return try await coreOperation().withExecutionBackend(
                    id: SigningBackendSelection.core.rawValue,
                    name: SigningBackendSelection.core.displayName)
            } catch {
                if isCancellation(error) { throw CancellationError() }
                let causes =
                    (error as? SigningRunFailure)?.failures
                    ?? [error.localizedDescription]
                throw SigningRunFailure(
                    attemptedBackends: [.core],
                    executedBackend: .core,
                    failures: causes.map { "Core failed: \($0)" })
            }
        }

        let coreRejection = capabilityRejection(
            backend: .core, required: required, available: coreCapabilities)
        guard allowStandardFallback else {
            throw SigningRunFailure(
                attemptedBackends: [.core],
                failures: [
                    coreRejection,
                    "Standard fallback is disabled by signing policy.",
                ])
        }
        guard required.isSubset(of: standardCapabilities) else {
            throw SigningRunFailure(
                attemptedBackends: [.core],
                failures: [
                    coreRejection,
                    capabilityRejection(
                        backend: .standard, required: required,
                        available: standardCapabilities),
                ])
        }

        try Task.checkCancellation()
        do {
            return try await standardOperation().withExecutionBackend(
                id: SigningBackendSelection.standard.rawValue,
                name: SigningBackendSelection.standard.displayName)
        } catch {
            if isCancellation(error) { throw CancellationError() }
            let causes =
                (error as? SigningRunFailure)?.failures
                ?? [error.localizedDescription]
            throw SigningRunFailure(
                attemptedBackends: [.core, .standard],
                executedBackend: .standard,
                failures: [coreRejection] + causes.map { "Standard failed: \($0)" })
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
        return "\(backend.displayName) capability negotiation rejected the request "
            + "(missing raw capability bits \(missing.rawValue))."
    }
}
