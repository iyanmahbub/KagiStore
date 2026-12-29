//
//  CoreSigner.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The composite Core selection runs Native first. It may use Standard only
/// when Native's declared capabilities reject the request before either
/// backend starts; runtime, authorization, signing, and verification failures
/// are terminal. Capability fallback is also governed by the caller's
/// `SigningConfiguration.allowFallback` policy.
public struct CoreSigner: CodeSigner {
    public let id = SigningBackendSelection.core
    public let displayName = "Core"
    /// The union of the flows it combines. Standard's capabilities currently
    /// overlap Native's, but keeping the union explicit prevents this selector
    /// from silently losing a Standard-only capability in future revisions.
    public let capabilities: SigningCapabilities =
        NativeSigner().capabilities.union(StandardSigner().capabilities)

    private let allowStandardFallback: Bool

    public init(allowStandardFallback: Bool = false) {
        self.allowStandardFallback = allowStandardFallback
    }

    public func sign(_ request: SigningRequest) async throws -> SigningResult {
        #if canImport(Security)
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
