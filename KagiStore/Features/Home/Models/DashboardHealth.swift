// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Storage

/// Aggregate signing health computed from the certificate store.
public struct DashboardHealth: Sendable, Equatable {
    public struct CertificateState: Sendable, Equatable, Identifiable {
        public let id: UUID
        public let name: String
        public let expirationDate: Date?
        public let status: String
        public let isAppleIDManaged: Bool

        public var daysRemaining: Int? {
            guard let expirationDate else { return nil }
            return max(0, Int(ceil(expirationDate.timeIntervalSince(.now) / 86_400)))
        }
        public var isRevoked: Bool { status.localizedCaseInsensitiveContains("revoked") }
        public var isExpiringSoon: Bool { (daysRemaining ?? .max) <= 7 && !isRevoked }

        public init(
            id: UUID,
            name: String,
            expirationDate: Date?,
            status: String,
            isAppleIDManaged: Bool
        ) {
            self.id = id
            self.name = name
            self.expirationDate = expirationDate
            self.status = status
            self.isAppleIDManaged = isAppleIDManaged
        }
    }

    public var certificates: [CertificateState] = []

    public init(certificates: [CertificateState] = []) {
        self.certificates = certificates
    }

    public var expiringSoonCount: Int { certificates.filter(\.isExpiringSoon).count }
    public var revokedCount: Int { certificates.filter(\.isRevoked).count }
    public var hasAppleIDCertificate: Bool { certificates.contains(where: \.isAppleIDManaged) }

    public static func urgentApps(
        _ apps: [StoredLibraryApp],
        certificates: [StoredCertificate],
        asOf date: Date
    ) -> [HomeExpiringApp] {
        let revokedIDs = Set(certificates.compactMap { certificate -> UUID? in
            if case .revoked = certificate.revocationStatus { return certificate.id }
            return nil
        })
        let candidates = apps.filter { $0.originKind == "signed" }.map { app in
            HomeExpiringAppCandidate(
                id: app.id,
                name: app.name,
                expirationDate: app.expirationDate,
                certificateID: app.signedCertificateID
            )
        }
        return HomeExpiringApps.filter(candidates, revokedCertificateIDs: revokedIDs, asOf: date)
    }

    public func urgentCertificates(asOf date: Date) -> [CertificateState] {
        let expirationCutoff = date.addingTimeInterval(3 * 24 * 60 * 60)
        return certificates
            .filter { $0.isRevoked || ($0.expirationDate.map { $0 <= expirationCutoff } ?? false) }
            .sorted { lhs, rhs in
                if lhs.isRevoked != rhs.isRevoked { return lhs.isRevoked }
                return (lhs.expirationDate ?? .distantFuture) < (rhs.expirationDate ?? .distantFuture)
            }
    }

    public var headline: String {
        if certificates.isEmpty { return "Import a signing certificate to unlock signing." }
        if revokedCount > 0 {
            return "\(revokedCount) certificate\(revokedCount == 1 ? " is" : "s are") revoked. "
                + "Re-sign affected apps."
        }
        if expiringSoonCount > 0 {
            return "\(expiringSoonCount) certificate\(expiringSoonCount == 1 ? " expires" : "s expire") "
                + "within a week."
        }
        return "Signing certificates look healthy."
    }

    /// Earliest expiring certificate, used by the widget bridge.
    public var nextExpiration: CertificateState? {
        certificates
            .filter { !$0.isRevoked }
            .min { ($0.expirationDate ?? .distantFuture) < ($1.expirationDate ?? .distantFuture) }
    }
}
