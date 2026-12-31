//
//  AutoSigner.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The default backend: a router that decides which of the three engines signs.
/// Fallback is allowed only for a typed failure that proves no backend began
/// execution. An unclassified error is terminal: its execution boundary is
/// unknown, so starting another writer could corrupt a partially signed bundle.
public struct AutoSigner: CodeSigner {
    public let id = SigningBackendSelection.auto
    public let displayName = "Auto"
    public var capabilities: SigningCapabilities = CoreSigner().capabilities

    public init() {}

    public func sign(_ request: SigningRequest) async throws -> SigningResult {
        let plan = AutoSigningPlan.plan(for: request)
        request.progressHandler?(
            SigningProgress(stage: .backendSelection, fraction: 0, detail: plan.summary))

        let execution = try await Self.execute(plan: plan) { backend in
            try await backend.makeSigner(allowFallback: false).sign(request)
        }
        // A composite backend may report a more concrete inner executor.
        // Preserve that provenance instead of overwriting it with the outer
        // Auto candidate selected by the router.
        let executedBackendID =
            execution.result.executedBackendID
            ?? execution.backend.rawValue
        let executedBackendName =
            execution.result.executedBackendName
            ?? execution.backend.displayName
        return execution.result.withMetadata(
            displayName: nil,
            version: nil,
            backendID: SigningBackendSelection.auto.rawValue,
            backendName: displayName,
            certificateFingerprint: nil,
            certificateName: nil,
            presetID: nil,
            presetName: nil,
            warnings: execution.result.warnings + plan.reasons,
            executedBackendID: executedBackendID,
            executedBackendName: executedBackendName)
    }

    /// Runs the precomputed chain. Only a SigningRunFailure with no executed
    /// backend is evidence that capability negotiation rejected a candidate
    /// before it touched the package. Generic errors are treated conservatively.
    static func execute(
        plan: AutoSigningPlan,
        operation: @Sendable (SigningBackendSelection) async throws -> SigningResult
    ) async throws -> (result: SigningResult, backend: SigningBackendSelection) {
        var attempted: [SigningBackendSelection] = []
        var failures: [String] = []

        for backend in plan.chain {
            try Task.checkCancellation()
            let available = SigningCompatibility.capabilities(of: backend)
            guard plan.required.isSubset(of: available) else {
                failures.append(
                    "\(backend.displayName) cannot start: missing capability bits "
                        + "\(plan.required.subtracting(available).rawValue).")
                continue
            }

            attempted.append(backend)
            do {
                let result = try await operation(backend)
                return (result, backend)
            } catch {
                if Task.isCancelled || error is CancellationError
                    || (error as? StoreError) == .cancelled
                {
                    throw CancellationError()
                }

                if let preflight = error as? SigningRunFailure,
                    preflight.executedBackend == nil
                {
                    failures.append(
                        contentsOf: preflight.failures.map {
                            "\(backend.displayName): \($0)"
                        })
                    continue
                }

                // Once execution may have begun, never hand the same staged
                // package to another backend. Preserve the most precise identity.
                let failure = error as? SigningRunFailure
                let executed = failure?.executedBackend ?? backend
                let causes = failure?.failures ?? [error.localizedDescription]
                throw SigningRunFailure(
                    attemptedBackends: [SigningBackendSelection.auto] + attempted,
                    executedBackend: executed,
                    failures: causes.map { "\(backend.displayName): \($0)" })
            }
        }

        throw SigningRunFailure(
            attemptedBackends: [SigningBackendSelection.auto] + attempted,
            failures: failures.isEmpty
                ? ["No backend could start for this request."]
                : failures)
    }
}
