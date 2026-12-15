// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import Signing

final class CertificateSigningServiceExtensionTests: XCTestCase {
    func testExtensionUsesOnlyItsAssignedProfileAppGroups() throws {
        let root = try temporaryDirectory()
        let appBundle = try makeAppBundle(in: root, bundleIdentifier: "com.example.reader.widget")
        let mainProfile = try makeProfile(
            bundleIdentifier: "com.example.reader.*",
            appGroups: ["group.reader.main"]
        )
        let extensionProfile = try makeProfile(
            bundleIdentifier: "com.example.reader.widget",
            appGroups: ["group.reader.widget"]
        )
        let extensionProfileURL = root.appendingPathComponent("widget.mobileprovision")
        try extensionProfile.write(to: extensionProfileURL)
        let workDirectory = root.appendingPathComponent("work", isDirectory: true)
        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
        let executor = CapturingZsignExecutor()
        let service = CertificateSigningService(zsignExecutor: executor)
        let context = ExtensionSigningContext(
            p12URL: root.appendingPathComponent("identity.p12"),
            p12Password: "test",
            mainProvisionData: mainProfile,
            extensionProfiles: [ExtensionProvisioningAssignment(
                extensionIdentifier: "com.example.reader.widget",
                mobileProvisionURL: extensionProfileURL
            )],
            strippedExtensionIdentifiers: [],
            removeUncoveredExtensions: false,
            originalBundleIdentifier: "com.example.reader",
            effectiveBundleIdentifier: "com.example.reader",
            deviceUDID: nil,
            p12Certificates: nil,
            workDirectory: workDirectory,
            fileManager: .default
        )

        try service.signOrFilterAppExtensions(in: appBundle, context: context)

        let signedEntitlementsPath = try XCTUnwrap(executor.recordedEntitlementsPath)
        let signedEntitlements = try XCTUnwrap(
            PropertyListSerialization.propertyList(
                from: Data(contentsOf: URL(fileURLWithPath: signedEntitlementsPath)),
                format: nil
            ) as? [String: Any]
        )
        XCTAssertEqual(
            signedEntitlements["com.apple.security.application-groups"] as? [String],
            ["group.reader.widget"]
        )
        XCTAssertFalse(
            (signedEntitlements["com.apple.security.application-groups"] as? [String] ?? [])
                .contains("group.reader.main")
        )
    }

    func testMissingExtensionProfileIsRemovedWhenPolicyAllowsIt() throws {
        let root = try temporaryDirectory()
        let appBundle = try makeAppBundle(in: root, bundleIdentifier: "com.example.reader.widget")
        let mainProfile = try makeProfile(
            bundleIdentifier: "com.example.reader.*",
            appGroups: ["group.reader.main"]
        )
        let workDirectory = root.appendingPathComponent("work", isDirectory: true)
        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
        let service = CertificateSigningService(zsignExecutor: CapturingZsignExecutor())
        let context = ExtensionSigningContext(
            p12URL: root.appendingPathComponent("identity.p12"),
            p12Password: "test",
            mainProvisionData: mainProfile,
            extensionProfiles: [],
            strippedExtensionIdentifiers: [],
            removeUncoveredExtensions: true,
            originalBundleIdentifier: "com.example.reader",
            effectiveBundleIdentifier: "com.example.reader",
            deviceUDID: nil,
            p12Certificates: nil,
            workDirectory: workDirectory,
            fileManager: .default
        )

        try service.signOrFilterAppExtensions(in: appBundle, context: context)

        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: appBundle.appendingPathComponent("PlugIns/Widget.appex").path
            )
        )
    }

    func testMissingExtensionProfileFailsWhenRemovalIsDisabled() throws {
        let root = try temporaryDirectory()
        let appBundle = try makeAppBundle(in: root, bundleIdentifier: "com.example.reader.widget")
        let mainProfile = try makeProfile(
            bundleIdentifier: "com.example.reader.*",
            appGroups: ["group.reader.main"]
        )
        let workDirectory = root.appendingPathComponent("work", isDirectory: true)
        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
        let service = CertificateSigningService(zsignExecutor: CapturingZsignExecutor())
        let context = ExtensionSigningContext(
            p12URL: root.appendingPathComponent("identity.p12"),
            p12Password: "test",
            mainProvisionData: mainProfile,
            extensionProfiles: [],
            strippedExtensionIdentifiers: [],
            removeUncoveredExtensions: false,
            originalBundleIdentifier: "com.example.reader",
            effectiveBundleIdentifier: "com.example.reader",
            deviceUDID: nil,
            p12Certificates: nil,
            workDirectory: workDirectory,
            fileManager: .default
        )

        XCTAssertThrowsError(try service.signOrFilterAppExtensions(in: appBundle, context: context)) { error in
            XCTAssertEqual(
                error as? SigningEntitlements.ValidationError,
                .missingOrInvalidExtensionProfile(bundleID: "com.example.reader.widget")
            )
        }
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiExtensionSigning-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.path
        addTeardownBlock { try? FileManager.default.removeItem(atPath: path) }
        return directory
    }

    private func makeAppBundle(in root: URL, bundleIdentifier: String) throws -> URL {
        let appBundle = root.appendingPathComponent("Reader.app", isDirectory: true)
        let extensionBundle = appBundle.appendingPathComponent("PlugIns/Widget.appex", isDirectory: true)
        try FileManager.default.createDirectory(at: extensionBundle, withIntermediateDirectories: true)
        let info = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": bundleIdentifier],
            format: .xml,
            options: 0
        )
        try info.write(to: extensionBundle.appendingPathComponent("Info.plist"))
        return appBundle
    }

    private func makeProfile(bundleIdentifier: String, appGroups: [String]) throws -> Data {
        let team = "TEAM123456"
        let profile: [String: Any] = [
            "TeamIdentifier": [team],
            "ExpirationDate": Date(timeIntervalSince1970: 2_000_000_000),
            "Entitlements": [
                "application-identifier": "\(team).\(bundleIdentifier)",
                "com.apple.developer.team-identifier": team,
                "com.apple.security.application-groups": appGroups
            ]
        ]
        return try PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)
    }
}

private final class CapturingZsignExecutor: ZsignExecuting, @unchecked Sendable {
    private let lock = NSLock()
    private var entitlementsPath: String?

    var recordedEntitlementsPath: String? {
        lock.lock()
        defer { lock.unlock() }
        return entitlementsPath
    }

    func signBundle(
        appPath: String,
        provisionPath: String,
        p12Path: String,
        p12Password: String,
        entitlementsPath: String,
        customIdentifier: String,
        customDisplayName: String,
        customVersion: String,
        adhoc: Bool,
        removeProvision: Bool
    ) -> Bool {
        lock.lock()
        self.entitlementsPath = entitlementsPath
        lock.unlock()
        return true
    }
}
