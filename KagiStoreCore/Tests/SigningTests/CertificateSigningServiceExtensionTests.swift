// Copyright (c) KagiStore. All rights reserved.

import Foundation
import SigningModels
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

    func testAuthorizedMainProfileFallbackPreservesAndSignsExtensionEvenWhenRemovalIsEnabled() throws {
        let root = try temporaryDirectory()
        let appBundle = try makeAppBundle(in: root, bundleIdentifier: "com.example.reader.widget")
        let mainProfile = try makeProfile(
            bundleIdentifier: "com.example.reader.*",
            appGroups: ["group.reader.main"]
        )
        let workDirectory = root.appendingPathComponent("work", isDirectory: true)
        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
        let executor = CapturingZsignExecutor()
        let service = CertificateSigningService(zsignExecutor: executor)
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

        let extensionURL = appBundle.appendingPathComponent("PlugIns/Widget.appex")
        XCTAssertTrue(FileManager.default.fileExists(atPath: extensionURL.path))
        XCTAssertEqual(executor.signCallCount, 1)
        let signedProfilePath = try XCTUnwrap(executor.recordedProvisionPath)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: signedProfilePath)), mainProfile)
        let entitlementsPath = try XCTUnwrap(executor.recordedEntitlementsPath)
        let signedEntitlements = try XCTUnwrap(
            PropertyListSerialization.propertyList(
                from: Data(contentsOf: URL(fileURLWithPath: entitlementsPath)),
                format: nil
            ) as? [String: Any]
        )
        XCTAssertEqual(
            signedEntitlements["application-identifier"] as? String,
            "TEAM123456.com.example.reader.widget"
        )
        XCTAssertEqual(
            signedEntitlements["com.apple.security.application-groups"] as? [String],
            ["group.reader.main"]
        )
    }

    func testPostconditionVerifierRejectsRemovalOfAnAuthorizedExtension() throws {
        let root = try temporaryDirectory()
        let appBundle = try makeAppBundle(in: root, bundleIdentifier: "com.example.reader.widget")
        let mainProfile = try makeProfile(bundleIdentifier: "com.example.reader*", appGroups: [])
        let rootInfo = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": "com.example.reader", "CFBundleExecutable": "ReaderBinary"],
            format: .xml,
            options: 0
        )
        try rootInfo.write(to: appBundle.appendingPathComponent("Info.plist"))
        try mainProfile.write(to: appBundle.appendingPathComponent("embedded.mobileprovision"))
        try writeSignedExecutable(
            in: appBundle,
            executableName: "ReaderBinary",
            profileData: mainProfile,
            bundleIdentifier: "com.example.reader"
        )
        let extensionBundle = appBundle.appendingPathComponent("PlugIns/Widget.appex")
        try mainProfile.write(to: extensionBundle.appendingPathComponent("embedded.mobileprovision"))
        try writeSignedExecutable(
            in: extensionBundle,
            executableName: "WidgetBinary",
            profileData: mainProfile,
            bundleIdentifier: "com.example.reader.widget"
        )
        let expected = try SignedBundlePostconditionVerifier.expectedRetainedExtensionIdentifiers(
            appBundleURL: appBundle,
            mainProfileData: mainProfile,
            extensionProfiles: [],
            strippedExtensionIdentifiers: [],
            removeUncoveredExtensions: true,
            originalBundleIdentifier: "com.example.reader",
            effectiveBundleIdentifier: "com.example.reader",
            deviceUDID: nil,
            signingCertificateDER: nil
        )
        XCTAssertEqual(expected, Set(["com.example.reader.widget"]))
        XCTAssertNoThrow(try SignedBundlePostconditionVerifier.verify(
            appBundleURL: appBundle,
            mainProfileData: mainProfile,
            expectedBundleIdentifier: "com.example.reader",
            expectedRetainedExtensionIdentifiers: expected,
            extensionProfiles: [],
            strippedExtensionIdentifiers: [],
            removeUncoveredExtensions: true,
            originalBundleIdentifier: "com.example.reader",
            effectiveBundleIdentifier: "com.example.reader",
            deviceUDID: nil,
            signingCertificateDER: nil
        ))
        try FileManager.default.removeItem(at: extensionBundle)

        XCTAssertThrowsError(try SignedBundlePostconditionVerifier.verify(
            appBundleURL: appBundle,
            mainProfileData: mainProfile,
            expectedBundleIdentifier: "com.example.reader",
            expectedRetainedExtensionIdentifiers: expected,
            extensionProfiles: [],
            strippedExtensionIdentifiers: [],
            removeUncoveredExtensions: true,
            originalBundleIdentifier: "com.example.reader",
            effectiveBundleIdentifier: "com.example.reader",
            deviceUDID: nil,
            signingCertificateDER: nil
        )) { error in
            XCTAssertTrue(error.localizedDescription.contains("preservation verification failed"))
        }
    }

    func testMissingExtensionProfileIsRemovedWhenPolicyAllowsIt() throws {
        let root = try temporaryDirectory()
        let appBundle = try makeAppBundle(in: root, bundleIdentifier: "com.example.reader.widget")
        let mainProfile = try makeProfile(
            bundleIdentifier: "com.example.other.*",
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
            bundleIdentifier: "com.example.other.*",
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
            fromPropertyList: ["CFBundleIdentifier": bundleIdentifier, "CFBundleExecutable": "WidgetBinary"],
            format: .xml,
            options: 0
        )
        try info.write(to: extensionBundle.appendingPathComponent("Info.plist"))
        return appBundle
    }

    private func writeSignedExecutable(
        in bundle: URL,
        executableName: String,
        profileData: Data,
        bundleIdentifier: String
    ) throws {
        let payload = try SigningEntitlements.encodedPair(
            profileData: profileData,
            bundleIdentifier: bundleIdentifier
        ).xml
        var superBlob = Data()
        appendBigEndian(0xFADE0CC0, to: &superBlob)
        appendBigEndian(UInt32(28 + payload.count), to: &superBlob)
        appendBigEndian(1, to: &superBlob)
        appendBigEndian(5, to: &superBlob)
        appendBigEndian(20, to: &superBlob)
        appendBigEndian(0xFADE7171, to: &superBlob)
        appendBigEndian(UInt32(8 + payload.count), to: &superBlob)
        superBlob.append(payload)

        var executable = Data([0xCF, 0xFA, 0xED, 0xFE])
        executable.append(Data(repeating: 0, count: 12))
        appendLittleEndian(1, to: &executable)
        appendLittleEndian(16, to: &executable)
        executable.append(Data(repeating: 0, count: 8))
        appendLittleEndian(0x1D, to: &executable)
        appendLittleEndian(16, to: &executable)
        appendLittleEndian(48, to: &executable)
        appendLittleEndian(UInt32(superBlob.count), to: &executable)
        executable.append(superBlob)
        try executable.write(to: bundle.appendingPathComponent(executableName))
    }

    private func appendBigEndian(_ value: UInt32, to data: inout Data) {
        data.append(contentsOf: [
            UInt8((value >> 24) & 0xFF), UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)
        ])
    }

    private func appendLittleEndian(_ value: UInt32, to data: inout Data) {
        data.append(contentsOf: [
            UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF),
            UInt8((value >> 16) & 0xFF), UInt8((value >> 24) & 0xFF)
        ])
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
    private var provisionPath: String?
    private var calls = 0

    var recordedProvisionPath: String? {
        lock.lock()
        defer { lock.unlock() }
        return provisionPath
    }

    var signCallCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }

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
        self.provisionPath = provisionPath
        calls += 1
        lock.unlock()
        return true
    }
}
