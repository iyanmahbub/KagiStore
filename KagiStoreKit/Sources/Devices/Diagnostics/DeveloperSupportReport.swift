//
//  DeveloperSupportReport.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// A deliberately small, privacy-preserving report for support and developer
/// troubleshooting. It contains public runtime facts and already-redacted
/// diagnostic lines; it never accepts pairing records, account credentials,
/// device UDIDs, serial numbers, or filesystem paths.
public struct DeveloperSupportReport: Codable, Equatable, Sendable {
    public struct Device: Codable, Equatable, Sendable {
        public let hardwareModel: String
        public let architecture: String
        public let operatingSystem: String
        public let processorCount: Int
        public let physicalMemoryBytes: UInt64
    }

    public struct Application: Codable, Equatable, Sendable {
        public let version: String
        public let bundleIdentifier: String
    }

    public let schemaVersion: Int
    public let generatedAt: Date
    public let device: Device
    public let application: Application
    public let diagnosticLines: [String]
    public let omittedDiagnosticLineCount: Int

    public static let maximumDiagnosticLines = 200
    public static let maximumDiagnosticLineCharacters = 2_048
    public static let maximumEncodedBytes = 1_048_576

    public init(
        device: DeviceDiagnosticsSnapshot,
        appVersion: String,
        bundleIdentifier: String,
        diagnosticLines: [String],
        generatedAt: Date = .now
    ) {
        let redactor = LogRedactor()
        let selected = diagnosticLines.suffix(Self.maximumDiagnosticLines)
        self.schemaVersion = 1
        self.generatedAt = generatedAt
        self.device = Device(
            hardwareModel: Self.safeText(device.hardwareIdentifier, limit: 128),
            architecture: Self.safeText(device.processArchitecture, limit: 32),
            operatingSystem: Self.safeText(device.operatingSystem, limit: 128),
            processorCount: max(0, device.processorCount),
            physicalMemoryBytes: device.physicalMemoryBytes)
        self.application = Application(
            version: Self.safeText(appVersion, limit: 128),
            bundleIdentifier: Self.safeText(bundleIdentifier, limit: 255))
        self.diagnosticLines = selected.map {
            let bounded = Self.safeText($0, limit: Self.maximumDiagnosticLineCharacters)
            return redactor.redact(bounded)
        }
        self.omittedDiagnosticLineCount = max(0, diagnosticLines.count - selected.count)
    }

    /// Encodes a deterministic, bounded JSON report suitable for Share Sheet.
    /// Oversized output is refused rather than silently truncated into invalid JSON.
    public func encodedData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        guard data.count <= Self.maximumEncodedBytes else {
            throw EncodingError.invalidValue(
                data.count,
                .init(codingPath: [], debugDescription: "Support report exceeds the 1 MiB export limit."))
        }
        return data
    }

    private static func safeText(_ value: String, limit: Int) -> String {
        var result = ""
        var count = 0
        for scalar in value.unicodeScalars {
            if CharacterSet.controlCharacters.contains(scalar) { continue }
            if count >= limit { break }
            result.unicodeScalars.append(scalar)
            count += 1
        }
        return result
    }
}
