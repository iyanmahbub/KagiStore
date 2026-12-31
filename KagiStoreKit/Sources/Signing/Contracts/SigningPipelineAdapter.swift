//
//  SigningPipelineAdapter.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The signing pipelines this build can select between.
public enum SigningPipelineIdentifier: String, Codable, Sendable, Hashable, CaseIterable {
    /// The router: picks one of the pipelines below, per package.
    case auto
    /// The shared pipeline: preparation, matching, signing, verification, commit.
    case core
    /// The general-purpose backend.
    case standard
    /// The backend that works from the platform's own signing facilities.
    case native
}

/// A pipeline behind one contract, described by what it can do rather than by what it is.
///
/// Selection compares the capabilities a request requires against the capabilities an
/// backend declares, and refuses to substitute one for the other: a backend is never asked
/// to do work outside its declared set, and a fallback is only taken when the caller asked
/// for a fallback chain.
public protocol SigningPipelineAdapter: Sendable {
    var backend: SigningPipelineIdentifier { get }
    var capabilities: SigningCapabilities { get }
    /// Higher runs first when several backends can satisfy a request.
    var priority: Int { get }

    func sign(_ request: SigningRequest) async throws -> SigningResult
}

/// Why a routing attempt produced no signature.
public enum SigningPipelineRoutingError: Error, LocalizedError, Sendable, Equatable {
    /// No backend declares every capability the request requires.
    case noCapablePipeline(missing: SigningCapabilities)
    /// Every capable backend was tried and all of them failed, in order.
    case allBackendsFailed([String])

    public var errorDescription: String? {
        switch self {
        case let .noCapablePipeline(missing):
            "No signing backend declares the required capabilities "
                + "(raw mask \(missing.rawValue))."
        case let .allBackendsFailed(reasons):
            "Every capable signing backend failed: " + reasons.joined(separator: "; ")
        }
    }
}

/// Picks a backend by capability, then runs it — or runs the chain in order, only when
/// fallback was explicitly requested.
public struct SigningPipelineRouter: Sendable {
    public let adapters: [any SigningPipelineAdapter]

    public init(adapters: [any SigningPipelineAdapter]) {
        self.adapters = adapters
    }

    /// Backends that declare every required capability, best first.
    public func candidates(requiring required: SigningCapabilities) -> [any SigningPipelineAdapter] {
        adapters
            .filter { $0.capabilities.isSuperset(of: required) }
            .sorted { $0.priority > $1.priority }
    }

    /// Signs with the best capable backend. With `allowFallback`, a failure moves to the
    /// next capable backend and every reason is reported; without it, the first failure is
    /// the answer, because a silent switch is a different signature than the one asked for.
    public func sign(
        _ request: SigningRequest,
        requiring required: SigningCapabilities,
        allowFallback: Bool = false
    ) async throws -> SigningResult {
        let capable = candidates(requiring: required)
        guard let best = capable.first else {
            throw SigningPipelineRoutingError.noCapablePipeline(missing: required)
        }
        guard allowFallback else {
            return try await best.sign(request)
        }
        var failures: [String] = []
        for adapter in capable {
            try Task.checkCancellation()
            do {
                return try await adapter.sign(request)
            } catch {
                if Task.isCancelled || error is CancellationError
                    || (error as? StoreError) == .cancelled
                {
                    throw CancellationError()
                }
                // A second backend may only start when the first explicitly
                // reports a pre-execution capability rejection. A generic
                // error or an executed backend is terminal: its write state
                // is unknown or already mutated.
                guard let preflight = error as? SigningRunFailure,
                    preflight.executedBackend == nil
                else {
                    throw error
                }
                failures.append(
                    "\(adapter.backend.rawValue): " + preflight.failures.joined(separator: "; "))
            }
        }
        throw SigningPipelineRoutingError.allBackendsFailed(failures)
    }
}
