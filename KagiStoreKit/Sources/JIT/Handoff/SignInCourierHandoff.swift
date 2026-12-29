//
//  SignInCourierHandoff.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The notes one app hands to another so it does not have to sign in again.
///
/// SideStore, AltStore and LiveContainer all need the same things — which
/// account, which certificate, which profile, which Anisette identity — and the
/// safe way to pass them between apps on one device is to pass *references* to
/// them, never the values. A handoff therefore carries keychain item names,
/// certificate fingerprints and profile UUIDs: enough for the receiving app to
/// find the material it is already allowed to read, and nothing that would be
/// useful if the package were copied off the device.
public struct SignInCourierHandoff: Codable, Sendable, Equatable {
    /// Which app the notes are for.
    public enum Target: String, Codable, Sendable, Equatable, CaseIterable {
        case sideStore
        case altStore
        case liveContainer

        public var displayName: String {
            switch self {
            case .sideStore: return "SideStore"
            case .altStore: return "AltStore"
            case .liveContainer: return "LiveContainer"
            }
        }

        /// The scheme the target app answers on, when it has one.
        public var scheme: String? {
            switch self {
            case .sideStore: return "sidestore"
            case .altStore: return "altstore"
            case .liveContainer: return "livecontainer"
            }
        }
    }

    /// One reference the target app can resolve.
    public struct Entry: Codable, Sendable, Equatable, Hashable {
        public enum Kind: String, Codable, Sendable, Equatable, CaseIterable {
            /// A keychain item name holding the account token.
            case accountTokenReference
            /// A keychain item name holding the Anisette ADI blob.
            case anisetteIdentityReference
            /// The certificate's SHA-256, which is not a secret.
            case certificateFingerprint
            /// A provisioning profile's UUID.
            case profileUUID
            /// The account address, masked to domain and first character.
            case maskedAccount

            /// Whether the value may leave the app in a URL. Only the
            /// non-secret kinds may.
            public var isShareable: Bool {
                switch self {
                case .certificateFingerprint, .profileUUID: return true
                case .accountTokenReference, .anisetteIdentityReference, .maskedAccount: return false
                }
            }
        }

        public let kind: Kind
        public let value: String

        public init(kind: Kind, value: String) {
            self.kind = kind
            self.value = value
        }
    }

    public let target: Target
    public let entries: [Entry]
    public let createdAt: Date
    /// When the notes stop being useful: the same seven days a free profile lives.
    public let expiresAt: Date

    /// How long a handoff stays valid.
    public static let lifetime: TimeInterval = 7 * 24 * 60 * 60

    public init(target: Target, entries: [Entry], createdAt: Date) {
        self.target = target
        self.entries = entries
        self.createdAt = createdAt
        self.expiresAt = createdAt.addingTimeInterval(Self.lifetime)
    }

    public func hasExpired(at now: Date) -> Bool { now >= expiresAt }

    public func remaining(at now: Date) -> TimeInterval {
        max(0, expiresAt.timeIntervalSince(now))
    }

    /// A short, non-secret description for the sending screen.
    public var summary: String {
        "\(entries.count) reference(s) for \(target.displayName), valid for seven days."
    }

    /// The URL the target app is opened with. Only shareable entries are put in
    /// it; secret-adjacent ones stay behind and are read from the keychain by the
    /// receiver using the same references.
    public func url(at now: Date) -> URL? {
        guard !hasExpired(at: now), let scheme = target.scheme else { return nil }
        let shareable = entries.filter { $0.kind.isShareable }
        var components = URLComponents()
        components.scheme = scheme
        components.host = "handoff"
        components.queryItems =
            shareable.map { URLQueryItem(name: $0.kind.rawValue, value: $0.value) }
            + [URLQueryItem(name: "expires", value: String(Int(expiresAt.timeIntervalSince1970)))]
        return components.url
    }

    public enum Failure: Error, LocalizedError, Equatable {
        case noEntries
        case secretInLink(kind: Entry.Kind)
        case expired
        case unsupportedTarget(Target)

        public var errorDescription: String? {
            switch self {
            case .noEntries: return "There is nothing to hand over yet."
            case .secretInLink(let kind):
                return "\(kind.rawValue) must not travel in a URL; the receiving app reads it "
                    + "from the keychain."
            case .expired: return "This handoff expired after seven days."
            case .unsupportedTarget(let target):
                return "\(target.displayName) has no URL scheme, so it has to be opened by hand."
            }
        }
    }

    /// Validates what is about to be sent before it is sent.
    public func validate(at now: Date) throws {
        guard !entries.isEmpty else { throw Failure.noEntries }
        guard !hasExpired(at: now) else { throw Failure.expired }
        guard target.scheme != nil else { throw Failure.unsupportedTarget(target) }
    }
}

/// Keeps handoffs and deletes them when they stop being valid.
///
/// A handoff that outlives its profile is worse than no handoff: the receiving
/// app would find a certificate that no longer authorises anything. Cleanup is a
/// value operation, so it can run at launch and after any import.
public struct SignInCourierStore: Sendable, Equatable {
    public private(set) var handoffs: [SignInCourierHandoff]

    public init(handoffs: [SignInCourierHandoff] = []) {
        self.handoffs = handoffs
    }

    public var current: [SignInCourierHandoff] { handoffs }

    public mutating func add(_ handoff: SignInCourierHandoff, now: Date) {
        guard !handoff.hasExpired(at: now) else { return }
        handoffs.removeAll { $0.target == handoff.target }
        handoffs.append(handoff)
    }

    public mutating func remove(target: SignInCourierHandoff.Target) {
        handoffs.removeAll { $0.target == target }
    }

    /// Drops expired handoffs. Returns how many were removed so the caller can
    /// log it instead of guessing.
    @discardableResult
    public mutating func purgeExpired(now: Date) -> Int {
        let before = handoffs.count
        handoffs.removeAll { $0.hasExpired(at: now) }
        return before - handoffs.count
    }

    public func handoff(for target: SignInCourierHandoff.Target) -> SignInCourierHandoff? {
        handoffs.first { $0.target == target }
    }
}
