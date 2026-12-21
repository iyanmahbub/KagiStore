//
//  SigningReport.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Outcome summary a signing run can print or attach to diagnostics:
/// which backend ran, what it signed, how long it took, and anything
/// worth warning about.
public struct SigningReport: Codable, Equatable, Sendable {
    public let backendID: String
    public let backendDisplayName: String
    public let signedImages: Int
    public let durationSeconds: TimeInterval
    public let warnings: [String]
    public let completedAt: Date

    public init(
        backendID: String, backendDisplayName: String,
        signedImages: Int, durationSeconds: TimeInterval,
        warnings: [String] = [],
        completedAt: Date = Date()
    ) {
        self.backendID = backendID
        self.backendDisplayName = backendDisplayName
        self.signedImages = signedImages
        self.durationSeconds = durationSeconds
        self.warnings = warnings
        self.completedAt = completedAt
    }

    /// One-line summary for logs and the activity list.
    public var summary: String {
        var line =
            "\(backendDisplayName) signed \(signedImages) image(s) in "
            + String(format: "%.2fs", durationSeconds)
        if !warnings.isEmpty {
            line += " · \(warnings.count) warning(s)"
        }
        return line
    }
}
