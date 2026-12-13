// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Minimal certificate state shared between the app and its widgets.
public struct CertificateHealthSummary: Codable, Equatable, Sendable {
    /// App-group defaults key the app and widget extension agree on.
    public static let storageKey = "certificate-health-summary-v1"
    /// Widget kind reloaded whenever certificate health changes.
    public static let widgetKind = "CertificateHealthWidget"

    public let certificateName: String
    public let expirationDate: Date?
    public let revocationStatus: RevocationStatus
    public let updatedAt: Date

    public init(
        certificateName: String,
        expirationDate: Date?,
        revocationStatus: RevocationStatus,
        updatedAt: Date = .now
    ) {
        self.certificateName = certificateName
        self.expirationDate = expirationDate
        self.revocationStatus = revocationStatus
        self.updatedAt = updatedAt
    }

    public func daysRemaining(referenceDate: Date = .now) -> Int? {
        guard let expirationDate else { return nil }
        return max(0, Int(ceil(expirationDate.timeIntervalSince(referenceDate) / 86_400)))
    }
}
