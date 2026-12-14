// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// User-selected behavior when a certificate is known to be revoked.
enum RevocationGuardrail: String, CaseIterable, Identifiable, Sendable {
    case blockSigning = "block"
    case warnBeforeSigning = "warn"
    case allow

    var id: String { rawValue }

    var title: String {
        switch self {
        case .blockSigning: "Block Signing"
        case .warnBeforeSigning: "Warn Before Signing"
        case .allow: "Allow"
        }
    }

    var explanation: String {
        switch self {
        case .blockSigning: "Stop signing when the selected certificate is revoked."
        case .warnBeforeSigning: "Require a one-time confirmation before signing with a revoked certificate."
        case .allow: "Allow the signing engine to proceed when technically possible."
        }
    }

    init(persistedValue: String) {
        switch persistedValue {
        case "block", "blockSigning": self = .blockSigning
        case "allow": self = .allow
        case "warn", "warnBeforeSigning": self = .warnBeforeSigning
        default: self = .warnBeforeSigning
        }
    }
}
