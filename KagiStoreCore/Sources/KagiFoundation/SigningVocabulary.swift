// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Live Apple OCSP certificate revocation state.
public enum RevocationStatus: Codable, Equatable, Hashable, Sendable {
    case valid
    case revoked(date: Date?, reason: String?)
    case unknown
    case checkFailed

    public var isUsableForSigning: Bool {
        switch self {
        case .valid, .unknown, .checkFailed:
            true
        case .revoked:
            false
        }
    }

    public var displayTitle: String {
        switch self {
        case .valid:
            "Active"
        case .revoked:
            "Revoked"
        case .unknown:
            "Unknown"
        case .checkFailed:
            "Check Failed"
        }
    }
}

/// Distribution scope parsed from a provisioning profile.
public enum ProvisioningDistributionKind: String, Codable, Hashable, Sendable {
    case development
    case adHoc
    case appStore
    case enterprise
}
