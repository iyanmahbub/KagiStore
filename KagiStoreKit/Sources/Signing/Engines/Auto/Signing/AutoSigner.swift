//
//  AutoSigner.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The default backend: a router that decides which of the three engines signs.
///
/// It owns no signing code. `AutoSigningPlan` decides, this type runs the decision,
/// and the result records both facts — that `Auto` was selected and which engine
/// actually wrote the signature. A reader looking at a signing history sees
/// `Auto → Core`, never a mystery.
///
/// Fallback is a *start* decision, not a retry: a backend that threw after it began is
/// reported as a failure with the stages it reached. Trying a second writer on a
/// half-signed bundle would produce a package that verifies nowhere.
public struct AutoSigner: CodeSigner {
    public let id = SigningBackendSelection.auto
    public let displayName = "Auto"

    /// The union of what the three engines can do. `Auto` can satisfy anything one of
    /// them can satisfy; it refuses only when the request needs a capability no engine
    /// declares, and the selector's capability negotiation catches that first.
    public var capabilities: SigningCapabilities = CoreSigner().capabilities

    public init() {}

    public func sign(_ request: SigningRequest) async throws -> SigningResult {
        let plan = AutoSigningPlan.plan(for: request)
        report(plan, to: request.progressHandler)

        var attempted: [SigningBackendSelection] = []
        var failures: [String] = []

        for backend in plan.chain {
            try Task.checkCancellation()
            let available = SigningCompatibility.capabilities(of: backend)
            guard plan.required.isSubset(of: available) else {
                failures.append(
                    "\(backend.displayName) declares none of the remaining capabilities "
                        + "this request needs (missing raw bits \(plan.required.subtracting(available).rawValue)).")
                continue
            }
            attempted.append(backend)
            do {
                let result = try await backend.makeSigner(allowFallback: false).sign(request)
                return result
                    .withMetadata(
                        displayName: nil,
                        version: nil,
                        backendID: SigningBackendSelection.auto.rawValue,
                        backendName: displayName,
                        certificateFingerprint: nil,
                        certificateName: nil,
                        presetID: nil,
                        presetName: nil,
                        warnings: result.warnings + plan.reasons,
                        executedBackendID: backend.rawValue,
                        executedBackendName: backend.displayName)
            } catch {
                if Task.isCancelled || error is CancellationError { throw CancellationError() }
                let causes = (error as? SigningRunFailure)?.failures ?? [error.localizedDescription]
                failures.append(contentsOf: causes.map { "\(backend.displayName): \($0)" })
                // A backend that started and failed is terminal: report it rather than
                // handing the same bundle to a second writer.
                if (error as? SigningRunFailure)?.executedBackend != nil {
                    break
                }
            }
        }

        throw SigningRunFailure(
            attemptedBackends: [SigningBackendSelection.auto] + attempted,
            failures: failures.isEmpty
                ? ["No backend could start for this request."]
                : failures)
    }

    /// Tell the console what was chosen and why, before the first byte is written.
    private func report(
        _ plan: AutoSigningPlan,
        to handler: (@Sendable (SigningProgress) -> Void)?
    ) {
        guard let handler else { return }
        handler(SigningProgress(stage: .backendSelection, fraction: 0, detail: plan.summary))
    }
}
