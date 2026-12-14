// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Distinguishes device-confirmed installs from handoffs whose completion is not observable.
public enum InstallVerificationState: String, Codable, Sendable, Equatable {
    case confirmed
    case unverified
    case failed
    case cancelled

    public var canDeleteSignedCopy: Bool { self == .confirmed }

    public var userMessage: String {
        switch self {
        case .confirmed: "Installation confirmed."
        case .unverified: "Finished — check Home Screen"
        case .failed: "Installation failed; the signed copy was kept."
        case .cancelled: "Installation was cancelled; the signed copy was kept."
        }
    }
}
