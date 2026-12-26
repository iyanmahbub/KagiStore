//
//  SigningTestFixtures.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
@testable import KagiStoreKit

/// Provisioning-profile fixtures for validation tests.
///
/// These are constructed profiles, not captured ones: every field is stated here so a test
/// that passes or fails does so for the reason it names.
enum SigningTestFixtures {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func profile(
        team: String = "TEAM123456",
        bundle: String = "com.example.app",
        deviceUDID: String? = nil,
        provisionsAllDevices: Bool = false,
        certificates: [Data] = [Data(repeating: 0x30, count: 64)],
        expiresIn: TimeInterval = 86_400 * 90,
        getTaskAllow: Bool? = true,
        signatureVerified: Bool = true,
        extraEntitlements: [String: Any] = [:],
        uuid: String = UUID().uuidString
    ) -> ProvisioningProfile {
        var entitlements: [String: Any] = [
            "application-identifier": "\(team).\(bundle)",
            "com.apple.developer.team-identifier": team,
        ]
        if let getTaskAllow {
            entitlements["get-task-allow"] = getTaskAllow
        }
        for (key, value) in extraEntitlements {
            entitlements[key] = value
        }
        let entitlementData =
            (try? PropertyListSerialization.data(
                fromPropertyList: entitlements, format: .binary, options: 0))
            ?? Data()
        return ProvisioningProfile(
            name: "Fixture \(uuid)",
            uuid: uuid,
            teamName: "Example Team",
            teamIdentifiers: [team],
            applicationIdentifierPrefixes: [team],
            appName: "Example",
            creationDate: now.addingTimeInterval(-86_400),
            expirationDate: now.addingTimeInterval(expiresIn),
            entitlementsData: entitlementData,
            developerCertificates: certificates,
            provisionedDevices: deviceUDID.map { [$0] },
            provisionsAllDevices: provisionsAllDevices,
            rawData: Data("fixture-\(uuid)".utf8),
            signatureVerified: signatureVerified)
    }
}
