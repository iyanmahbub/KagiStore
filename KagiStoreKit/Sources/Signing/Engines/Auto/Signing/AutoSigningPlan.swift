//
//  AutoSigningPlan.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The decision `Auto` makes before any bytes are written.
///
/// `Auto` is a router, not a fourth engine: it inspects the request, picks the backend
/// whose declared capabilities fit it best, and records why. The plan is a value, so the
/// choice can be tested without a package, printed in the signing console, and compared
/// between runs.
///
/// The rules are deliberately few and stated in the order they are applied:
///
/// 1. A request that carries tweak payloads needs the hook pipeline: **Core**.
/// 2. A request with nested targets that each need their own profile — extensions,
///    Watch apps, App Clips — needs per-target profile binding: **Core**.
/// 3. A request that needs neither, on a platform where Apple's own signing facilities
///    are available, takes the shortest path: **Native**.
/// 4. Everywhere else — no Security framework — the parser-and-CMS path: **Standard**.
///
/// The chain after the chosen backend is the fallback order. Fallback happens only
/// before a run starts: a backend that has begun writing is never silently replaced,
/// because a second writer on the same bundle is how signatures get corrupted.
public struct AutoSigningPlan: Sendable, Equatable {
    /// The backend this plan would run first.
    public let backend: SigningBackendSelection
    /// The chosen backend followed by the ones worth trying if it cannot start.
    public let chain: [SigningBackendSelection]
    /// What the request demands of whichever backend runs.
    public let required: SigningCapabilities
    /// Why this backend was chosen, in the order the rules were applied.
    public let reasons: [String]

    public init(
        backend: SigningBackendSelection,
        chain: [SigningBackendSelection],
        required: SigningCapabilities,
        reasons: [String]
    ) {
        self.backend = backend
        self.chain = chain
        self.required = required
        self.reasons = reasons
    }

    /// The fallback order used when the chosen backend cannot start.
    public static let fallbackOrder: [SigningBackendSelection] = [.core, .native, .standard]

    /// The two facts about a package that change the decision, and nothing else.
    ///
    /// Kept separate from `SigningRequest` so the rules can be tested without building
    /// a certificate and a profile: the choice is about shape, not about credentials.
    public struct Shape: Sendable, Equatable {
        /// The request carries tweak payloads that need the hook pipeline.
        public let hasPayloads: Bool
        /// The request has nested targets that each need their own profile.
        public let hasNestedTargets: Bool

        public init(hasPayloads: Bool, hasNestedTargets: Bool) {
            self.hasPayloads = hasPayloads
            self.hasNestedTargets = hasNestedTargets
        }
    }

    /// Decide for one request.
    public static func plan(for request: SigningRequest) -> AutoSigningPlan {
        let required = SigningCompatibility.required(for: request)
        let shape = Shape(
            hasPayloads: !request.injections.isEmpty
                || required.contains(.tweakInjection),
            hasNestedTargets: hasNestedTargets(
                profileAssignmentCount: request.profileAssignments.count,
                extensionProfileCount: request.extensionProfiles.count))
        return plan(for: shape, required: required)
    }

    /// A complete explicit assignment map includes the main app. One
    /// assignment therefore does not imply nested signing. Legacy requests
    /// without an assignment map still signal nested work through their
    /// additional profile set.
    static func hasNestedTargets(
        profileAssignmentCount: Int,
        extensionProfileCount: Int
    ) -> Bool {
        profileAssignmentCount > 1
            || (profileAssignmentCount == 0 && extensionProfileCount > 0)
    }

    /// Decide for one package shape.
    public static func plan(
        for shape: Shape,
        required: SigningCapabilities = .baseline
    ) -> AutoSigningPlan {
        var reasons: [String] = []

        let injectsPayloads = shape.hasPayloads
        let hasNestedTargets = shape.hasNestedTargets

        var chosen: SigningBackendSelection
        if injectsPayloads {
            chosen = .core
            reasons.append(
                "The request carries tweak payloads, so it needs the hook pipeline and "
                    + "a signature over the injected images.")
        } else if hasNestedTargets {
            chosen = .core
            reasons.append(
                "The request has nested targets with their own profiles, so it needs "
                    + "per-target profile binding.")
        } else {
            #if canImport(Security)
                chosen = .native
                reasons.append(
                    "No payload or nested target work is needed, so the backend that "
                        + "signs with the platform's own facilities is the shortest path.")
            #else
                chosen = .standard
                reasons.append(
                    "No payload or nested target work is needed, and the platform has no "
                        + "Security framework, so the parser-and-CMS path runs.")
            #endif
        }

        let chain = fallbackChain(after: chosen)
        if chain.count > 1 {
            reasons.append(
                "If \(chosen.displayName) cannot start, the order is "
                    + chain.dropFirst().map(\.displayName).joined(separator: " → ")
                    + "; a backend that has started is never replaced.")
        }
        return AutoSigningPlan(backend: chosen, chain: chain, required: required, reasons: reasons)
    }

    /// The chosen backend first, then the rest of the fallback order, each once.
    public static func fallbackChain(
        after backend: SigningBackendSelection
    ) -> [SigningBackendSelection] {
        var chain = [backend]
        for candidate in fallbackOrder where candidate != backend && !chain.contains(candidate) {
            chain.append(candidate)
        }
        return chain
    }

    /// One line per reason, for the signing console.
    public var summary: String {
        "Auto chose \(backend.displayName). " + reasons.joined(separator: " ")
    }
}
