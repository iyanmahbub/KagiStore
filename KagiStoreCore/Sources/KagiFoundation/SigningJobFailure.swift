// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Structured HTTP status exposure for retry classification across signing transports.
public protocol HTTPStatusCodeProviding: Error, Sendable {
    var httpStatusCode: Int? { get }
}

/// Structured transient signing failures that can safely be retried by background jobs.
public enum SigningJobFailure: HTTPStatusCodeProviding, LocalizedError, Equatable {
    public var httpStatusCode: Int? {
        switch self {
        case .httpStatus(let status), .cooldownGated(let status): status
        case .networkTimeout, .deterministic: nil
        }
    }
    case networkTimeout
    case httpStatus(Int)
    case cooldownGated(Int)
    case deterministic(String)

    public var errorDescription: String? {
        switch self {
        case .networkTimeout: "The signing service request timed out."
        case .httpStatus(let status): "The signing service returned HTTP \(status)."
        case .cooldownGated(let status): "The signing service is cooldown-gated (HTTP \(status))."
        case .deterministic(let reason): reason
        }
    }
}
