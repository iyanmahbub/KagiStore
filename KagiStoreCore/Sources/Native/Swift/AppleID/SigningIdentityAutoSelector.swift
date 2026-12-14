// Copyright (c) KagiStore. All rights reserved.

import Foundation

public enum SigningIdentityKind: String, Sendable, Equatable {
    case appleID
    case certificate
}

/// Lightweight, secret-free identity facts used to choose a signing account deterministically.
public struct SigningIdentityCandidate: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let kind: SigningIdentityKind
    public let isUsable: Bool
    public let supportsAdvancedEntitlements: Bool
    public let activeAppCount: Int
    public let availableAppSlots: Int
    public let expiresAt: Date?

    public init(
        id: UUID,
        kind: SigningIdentityKind,
        isUsable: Bool,
        supportsAdvancedEntitlements: Bool,
        activeAppCount: Int = 0,
        availableAppSlots: Int = 0,
        expiresAt: Date? = nil
    ) {
        self.id = id
        self.kind = kind
        self.isUsable = isUsable
        self.supportsAdvancedEntitlements = supportsAdvancedEntitlements
        self.activeAppCount = max(0, activeAppCount)
        self.availableAppSlots = max(0, availableAppSlots)
        self.expiresAt = expiresAt
    }
}

/// Data-preserving selection and free-team quota balancing, independent of SwiftUI or Keychain.
public enum SigningIdentityAutoSelector {
    public static func select(
        from candidates: [SigningIdentityCandidate],
        preferredID: UUID? = nil,
        requiresAdvancedEntitlements: Bool = false
    ) -> SigningIdentityCandidate? {
        let usable = candidates.filter(\.isUsable)
        let compatible = requiresAdvancedEntitlements
            ? usable.filter { $0.kind == .certificate && $0.supportsAdvancedEntitlements }
            : usable
        // Preserve the previous choice only when it is still eligible for this operation.
        // Free Apple ID teams with no remaining slots must not block a healthy fallback.
        if let preferredID, let previous = compatible.first(where: { candidate in
            candidate.id == preferredID
                && (candidate.kind != .appleID || candidate.availableAppSlots > 0)
        }) {
            return previous
        }
        if requiresAdvancedEntitlements {
            return compatible.sorted(by: healthierFirst).first
        }

        let availableFreeTeams = compatible
            .filter { $0.kind == .appleID && $0.availableAppSlots > 0 }
            .sorted {
                if $0.activeAppCount != $1.activeAppCount { return $0.activeAppCount < $1.activeAppCount }
                if $0.availableAppSlots != $1.availableAppSlots { return $0.availableAppSlots > $1.availableAppSlots }
                return healthierFirst($0, $1)
            }
        if let availableFreeTeam = availableFreeTeams.first { return availableFreeTeam }

        return usable.filter { $0.kind == .certificate }.sorted(by: healthierFirst).first
    }

    private static func healthierFirst(
        _ lhs: SigningIdentityCandidate,
        _ rhs: SigningIdentityCandidate
    ) -> Bool {
        switch (lhs.expiresAt, rhs.expiresAt) {
        case let (left?, right?): left > right
        case (_?, nil): true
        case (nil, _?): false
        case (nil, nil): lhs.id.uuidString < rhs.id.uuidString
        }
    }
}
