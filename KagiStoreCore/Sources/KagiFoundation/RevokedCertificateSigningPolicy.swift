// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Persistable behavior for certificates whose live OCSP response is revoked.
public enum RevokedCertificateSigningPolicy: String, Codable, CaseIterable, Sendable {
    case warn
    case block
    case allow

    public enum Decision: Equatable, Sendable {
        case proceed
        case confirmationRequired
        case blocked
    }

    public func decision(for status: RevocationStatus, confirmed: Bool = false) -> Decision {
        guard case .revoked = status else { return .proceed }
        return switch self {
        case .block: .blocked
        case .warn: confirmed ? .proceed : .confirmationRequired
        case .allow: .proceed
        }
    }

    public func confirmationDetails(for status: RevocationStatus) -> String {
        guard case .revoked(let date, let reason) = status else {
            return "Revocation details are unavailable."
        }
        let dateText = date.map { ISO8601DateFormatter().string(from: $0) } ?? "Unknown date"
        let trimmedReason = reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let reasonText = trimmedReason.isEmpty ? "Not provided" : trimmedReason
        return "Revocation date: \(dateText). Reason: \(reasonText)."
    }

    public var explanation: String {
        switch self {
        case .warn: "Ask for confirmation before signing with an OCSP-revoked certificate."
        case .block: "Stop signing when OCSP reports that a certificate is revoked."
        case .allow: "Permit signing with a revoked certificate and record the risk in diagnostics."
        }
    }
}
