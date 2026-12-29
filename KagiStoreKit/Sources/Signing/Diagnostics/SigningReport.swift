//
//  SigningReport.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Outcome summary a signing run can print or attach to diagnostics:
/// which backend was selected, which backend actually executed, what it
/// signed, how long it took, and anything worth warning about.
public struct SigningReport: Codable, Equatable, Sendable {
    /// Policy-selected backend (Core, Standard, or Native).
    public let backendID: String
    public let backendDisplayName: String
    /// Concrete backend that performed the signature operations.
    public let executedBackendID: String?
    public let executedBackendDisplayName: String?
    public let signedImages: Int
    public let durationSeconds: TimeInterval
    public let warnings: [String]
    public let completedAt: Date

    public init(
        backendID: String, backendDisplayName: String,
        executedBackendID: String? = nil, executedBackendDisplayName: String? = nil,
        signedImages: Int, durationSeconds: TimeInterval,
        warnings: [String] = [],
        completedAt: Date = Date()
    ) {
        self.backendID = backendID
        self.backendDisplayName = backendDisplayName
        self.executedBackendID = executedBackendID
        self.executedBackendDisplayName = executedBackendDisplayName
        self.signedImages = signedImages
        self.durationSeconds = durationSeconds
        self.warnings = warnings
        self.completedAt = completedAt
    }

    /// One-line summary for logs and the activity list.
    public var summary: String {
        let executed = executedBackendDisplayName ?? backendDisplayName
        var line =
            "\(backendDisplayName) selected; \(executed) executed and signed \(signedImages) image(s) in "
            + String(format: "%.2fs", durationSeconds)
        if !warnings.isEmpty {
            line += " · \(warnings.count) warning(s)"
        }
        return line
    }
}
