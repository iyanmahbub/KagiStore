// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Lightweight Library app facts needed for the Home expiring-soon projection.
public struct HomeExpiringAppCandidate: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let name: String
    public let expirationDate: Date?
    public let certificateID: UUID?

    public init(id: UUID, name: String, expirationDate: Date?, certificateID: UUID?) {
        self.id = id
        self.name = name
        self.expirationDate = expirationDate
        self.certificateID = certificateID
    }
}

/// Filtered app projection shown for expiration and revoked-signing-identity warnings.
public struct HomeExpiringApp: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let name: String
    public let expirationDate: Date?
    public let isRevoked: Bool

    public var isExpired: Bool { expirationDate.map { $0 <= .now } ?? false }
}

/// Applies the dashboard's three-day boundary and revoked-first ordering consistently.
public enum HomeExpiringApps {
    public static let expirationWindow: TimeInterval = 3 * 24 * 60 * 60

    public static func filter(
        _ candidates: [HomeExpiringAppCandidate],
        revokedCertificateIDs: Set<UUID>,
        asOf date: Date
    ) -> [HomeExpiringApp] {
        candidates.compactMap { candidate in
            let isRevoked = candidate.certificateID.map(revokedCertificateIDs.contains) ?? false
            let expiresSoon = candidate.expirationDate.map {
                $0.timeIntervalSince(date) <= expirationWindow
            } ?? false
            guard isRevoked || expiresSoon else { return nil }
            return HomeExpiringApp(
                id: candidate.id,
                name: candidate.name,
                expirationDate: candidate.expirationDate,
                isRevoked: isRevoked
            )
        }
        .sorted { lhs, rhs in
            if lhs.isRevoked != rhs.isRevoked { return lhs.isRevoked }
            return (lhs.expirationDate ?? .distantFuture) < (rhs.expirationDate ?? .distantFuture)
        }
    }
}
