//
//  AnisetteIdentityRotation.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Retrying an Apple sign-in against a fresh Anisette identity.
///
/// Apple answers a rejected machine identity with `-29004`, and a request whose
/// client headers were wrong with `-20970`. The two are different problems and
/// this type keeps them apart: `-29004` is worth another identity (up to the
/// documented budget per server), `-20970` needs the app's own headers fixed and
/// retrying identities would only hammer Apple, and anything else stops.
///
/// The policy is a pure function over the attempt ledger, so the retry loop
/// cannot drift into an unbounded one: the caller passes the budget it is
/// willing to spend and gets back the single next step.
public struct AnisetteIdentityRotation: Sendable, Equatable {
    /// Identities a server is asked to mint before the client moves on.
    public static let identitiesPerServer = 20
    /// Apple's answer for a machine identity it will not accept.
    public static let identityRejectedCode = -29004
    /// Apple's answer for a request whose client headers it does not recognise.
    public static let clientHeadersRequiredCode = -20970

    /// How much retrying the caller allows.
    public struct Budget: Sendable, Equatable {
        /// Identities per server. Defaults to the documented twenty.
        public let identitiesPerServer: Int
        /// How many servers may be tried in total.
        public let servers: Int

        public init(identitiesPerServer: Int = AnisetteIdentityRotation.identitiesPerServer, servers: Int = 1) {
            self.identitiesPerServer = max(1, identitiesPerServer)
            self.servers = max(1, servers)
        }
    }

    /// What has been spent so far.
    public struct Ledger: Sendable, Equatable {
        /// Zero-based index of the server in use.
        public let serverIndex: Int
        /// Identities already tried on this server, including the first.
        public let identitiesUsed: Int

        public init(serverIndex: Int = 0, identitiesUsed: Int = 1) {
            self.serverIndex = max(0, serverIndex)
            self.identitiesUsed = max(1, identitiesUsed)
        }

        public static let initial = Ledger()
    }

    /// What the response looked like.
    public enum Failure: Sendable, Equatable {
        /// `-29004`: the machine identity was refused.
        case identityRejected
        /// `-20970`: the client headers were refused.
        case clientHeadersRequired
        /// Any other status; the raw code is kept for the diagnostic.
        case other(code: Int?)

        /// Classify an Apple response code.
        public static func classify(code: Int?) -> Failure {
            guard let code else { return .other(code: nil) }
            // Compared as `Int`, not `Int?`: an optional pattern here would
            // depend on implicit injection that the compiler does not guarantee.
            switch code {
            case AnisetteIdentityRotation.identityRejectedCode: return .identityRejected
            case AnisetteIdentityRotation.clientHeadersRequiredCode: return .clientHeadersRequired
            default: return .other(code: code)
            }
        }
    }

    /// Why the caller must stop retrying.
    public enum Stop: Sendable, Equatable {
        /// Every identity this server will mint has been tried.
        case identitiesExhausted(serverIndex: Int)
        /// Every server in the budget has been tried.
        case serversExhausted
        /// The request itself has to change before another attempt is honest.
        case clientHeadersRequired
        /// Something else failed; retrying identities would not help.
        case unrecoverable(code: Int?)

        public var title: String {
            switch self {
            case .identitiesExhausted(let index):
                return "Anisette server \(index + 1) rejected every identity it issued"
            case .serversExhausted:
                return "Every configured Anisette server was tried"
            case .clientHeadersRequired:
                return "Apple refused the request headers, not the identity"
            case .unrecoverable(let code):
                return code.map { "Apple answered \($0); retrying identities would not help" }
                    ?? "The request failed for a reason retrying identities cannot fix"
            }
        }

        public var recovery: String {
            switch self {
            case .identitiesExhausted, .serversExhausted:
                return "Add another Anisette server, or reset the stored identity and try again."
            case .clientHeadersRequired:
                return "Send the client headers this request requires, then try once more."
            case .unrecoverable:
                return "Read the answer, correct the request, then try again."
            }
        }
    }

    /// The single next step.
    public enum Step: Sendable, Equatable {
        /// Mint a new identity on the current server and retry.
        case rotateIdentity(next: Int, serverIndex: Int)
        /// Keep the identity and move to the next configured server.
        case moveToServer(serverIndex: Int)
        /// Stop and explain.
        case stop(Stop)

        public var isRetry: Bool {
            switch self {
            case .rotateIdentity, .moveToServer: return true
            case .stop: return false
            }
        }
    }

    /// Decide what to do after one failed attempt.
    public static func next(
        after failure: Failure,
        ledger: Ledger = .initial,
        budget: Budget = Budget()
    ) -> Step {
        switch failure {
        case .clientHeadersRequired:
            // The identity was fine; another one would fail the same way.
            return .stop(.clientHeadersRequired)

        case .other(let code):
            return .stop(.unrecoverable(code: code))

        case .identityRejected:
            if ledger.identitiesUsed < budget.identitiesPerServer {
                return .rotateIdentity(
                    next: ledger.identitiesUsed + 1, serverIndex: ledger.serverIndex)
            }
            let nextServer = ledger.serverIndex + 1
            if nextServer < budget.servers {
                return .moveToServer(serverIndex: nextServer)
            }
            // The only server in the budget cannot mint another identity.
            if ledger.serverIndex == 0, budget.servers == 1 {
                return .stop(.identitiesExhausted(serverIndex: 0))
            }
            return .stop(.serversExhausted)
        }
    }

    /// The ledger after applying a step, so a caller can drive the loop with a
    /// single assignment per attempt.
    public static func advance(_ ledger: Ledger, step: Step) -> Ledger {
        switch step {
        case .rotateIdentity(_, let serverIndex):
            return Ledger(serverIndex: serverIndex, identitiesUsed: ledger.identitiesUsed + 1)
        case .moveToServer(let serverIndex):
            return Ledger(serverIndex: serverIndex, identitiesUsed: 1)
        case .stop:
            return ledger
        }
    }
}
