//
//  SigningPipelineAdapter.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The signing pipelines this build can select between.
public enum SigningPipelineIdentifier: String, Codable, Sendable, Hashable, CaseIterable {
    /// The shared pipeline: preparation, matching, signing, verification, commit.
    case core
    /// The general-purpose engine.
    case standard
    /// The engine that works from the platform's own signing facilities.
    case native
}

/// A pipeline behind one contract, described by what it can do rather than by what it is.
///
/// Selection compares the capabilities a request requires against the capabilities an
/// engine declares, and refuses to substitute one for the other: an engine is never asked
/// to do work outside its declared set, and a fallback is only taken when the caller asked
/// for a fallback chain.
public protocol SigningPipelineAdapter: Sendable {
    var engine: SigningPipelineIdentifier { get }
    var capabilities: SigningCapabilities { get }
    /// Higher runs first when several engines can satisfy a request.
    var priority: Int { get }

    func sign(_ request: SigningRequest) async throws -> SigningResult
}

/// Why a routing attempt produced no signature.
public enum SigningPipelineRoutingError: Error, LocalizedError, Sendable, Equatable {
    /// No engine declares every capability the request requires.
    case noCapablePipeline(missing: SigningCapabilities)
    /// Every capable engine was tried and all of them failed, in order.
    case allEnginesFailed([String])

    public var errorDescription: String? {
        switch self {
        case let .noCapablePipeline(missing):
            "No signing engine declares the required capabilities "
                + "(raw mask \(missing.rawValue))."
        case let .allEnginesFailed(reasons):
            "Every capable signing engine failed: " + reasons.joined(separator: "; ")
        }
    }
}

/// Picks an engine by capability, then runs it — or runs the chain in order, only when
/// fallback was explicitly requested.
public struct SigningPipelineRouter: Sendable {
    public let adapters: [any SigningPipelineAdapter]

    public init(adapters: [any SigningPipelineAdapter]) {
        self.adapters = adapters
    }

    /// Engines that declare every required capability, best first.
    public func candidates(requiring required: SigningCapabilities) -> [any SigningPipelineAdapter] {
        adapters
            .filter { $0.capabilities.isSuperset(of: required) }
            .sorted { $0.priority > $1.priority }
    }

    /// Signs with the best capable engine. With `allowFallback`, a failure moves to the
    /// next capable engine and every reason is reported; without it, the first failure is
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
            do {
                return try await adapter.sign(request)
            } catch {
                failures.append("\(adapter.engine.rawValue): \(error.localizedDescription)")
            }
        }
        throw SigningPipelineRoutingError.allEnginesFailed(failures)
    }
}
