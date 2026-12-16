// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreArchives
import SigningModels
import XCTest
@testable import Signing

final class AuthorizedAppGroupTests: XCTestCase {
    func testSelectedGroupsMergeOnlyProfileAuthorizedIdentifiers() throws {
        let profile = try makeProfile(
            applicationIdentifier: "TEAM123456.*",
            appGroups: ["group.example.shared", "group.example.widgets.*"]
        )
        let resolvedData = try SigningEntitlements.data(
            profileData: profile,
            bundleIdentifier: "com.example.reader",
            selectedAppGroups: ["group.example.shared", "group.example.widgets.extension"]
        )
        let resolved = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: resolvedData, format: nil) as? [String: Any]
        )
        XCTAssertEqual(
            resolved["com.apple.security.application-groups"] as? [String],
            ["group.example.shared", "group.example.widgets.extension"]
        )
    }

    func testCustomEntitlementsCannotReAddAnUnselectedOrUnauthorizedGroup() throws {
        let profile = try makeProfile(
            applicationIdentifier: "TEAM123456.*",
            appGroups: ["group.example.allowed"]
        )
        let custom = try plistXML([
            "com.apple.security.application-groups": ["group.example.allowed", "group.attacker.private"]
        ])

        XCTAssertThrowsError(try SigningEntitlements.data(
            profileData: profile,
            customEntitlementsXML: custom,
            bundleIdentifier: "com.example.reader",
            selectedAppGroups: ["group.example.allowed"]
        )) { error in
            XCTAssertEqual(error as? SigningEntitlements.ValidationError, .unauthorizedAppGroup("group.attacker.private"))
        }
    }

    func testUnauthorizedGroupsAndWildcardPatternsCannotBeSelectedAsConcreteGroups() throws {
        let profile = try makeProfile(
            applicationIdentifier: "TEAM123456.*",
            appGroups: ["group.example.allowed"]
        )
        for group in ["group.attacker.private", "group.example.*", "not-a-group"] {
            XCTAssertThrowsError(try SigningEntitlements.data(
                profileData: profile,
                bundleIdentifier: "com.example.reader",
                selectedAppGroups: [group]
            ))
        }
    }

    func testEmptySelectionRemovesProfileGroupsButNilPreservesProfileDefaults() throws {
        let profile = try makeProfile(
            applicationIdentifier: "TEAM123456.*",
            appGroups: ["group.example.shared"]
        )
        let selectedNone = try SigningEntitlements.data(
            profileData: profile,
            bundleIdentifier: "com.example.reader",
            selectedAppGroups: []
        )
        let inherited = try SigningEntitlements.data(
            profileData: profile,
            bundleIdentifier: "com.example.reader"
        )
        let withoutGroups = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: selectedNone, format: nil) as? [String: Any]
        )
        let withGroups = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: inherited, format: nil) as? [String: Any]
        )
        XCTAssertNil(withoutGroups["com.apple.security.application-groups"])
        XCTAssertEqual(withGroups["com.apple.security.application-groups"] as? [String], ["group.example.shared"])
    }

    func testProfileGroupParserValidatesIdentifiersAndWildcardAuthorization() throws {
        let profile = try makeProfile(
            applicationIdentifier: "TEAM123456.*",
            appGroups: ["group.example.shared", "group.example.widgets.*", "invalid.group"]
        )

        let authorized = try MobileProvisionParser.authorizedAppGroups(from: profile)
        XCTAssertEqual(authorized, ["group.example.shared", "group.example.widgets.*"])
        XCTAssertTrue(MobileProvisionParser.isAppGroupIdentifierAuthorized(
            "group.example.widgets.extension",
            by: authorized
        ))
        XCTAssertFalse(MobileProvisionParser.isAppGroupIdentifierAuthorized(
            "group.example.attacker",
            by: authorized
        ))
    }

    private func makeProfile(applicationIdentifier: String, appGroups: [String]) throws -> Data {
        let profile: [String: Any] = [
            "TeamIdentifier": ["TEAM123456"],
            "DeveloperCertificates": [Data([0x10, 0x20, 0x30])],
            "ProvisionedDevices": ["00008110-0011223344556677"],
            "ExpirationDate": Date(timeIntervalSince1970: 2_000_000_000),
            "Entitlements": [
                "application-identifier": applicationIdentifier,
                "com.apple.developer.team-identifier": "TEAM123456",
                "com.apple.security.application-groups": appGroups,
                "get-task-allow": true
            ]
        ]
        return try PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)
    }

    private func plistXML(_ value: [String: Any]) throws -> String {
        let data = try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0)
        return try XCTUnwrap(String(data: data, encoding: .utf8))
    }
}

final class ProfileRenewalValidatorTests: XCTestCase {
    func testReplacementProfilePreservesIdentityEntitlementsAndCertificate() throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let certificate = Data([0x01, 0x02, 0x03])
        let current = try makeProfile(expirationDate: now.addingTimeInterval(3 * 86_400), certificate: certificate)
        let replacement = try makeProfile(expirationDate: now.addingTimeInterval(10 * 86_400), certificate: certificate)

        XCTAssertNoThrow(try ProfileRenewalValidator.validate(
            currentProfileData: current,
            replacementProfileData: replacement,
            bundleIdentifier: "com.example.reader",
            deviceUDID: "00008110-0011223344556677",
            signingCertificate: certificate,
            evaluationDate: now
        ))
    }

    func testRenewalRequiresTheTargetDeviceUDID() throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let certificate = Data([0x01, 0x02, 0x03])
        let current = try makeProfile(expirationDate: now.addingTimeInterval(3 * 86_400), certificate: certificate)
        let replacement = try makeProfile(expirationDate: now.addingTimeInterval(10 * 86_400), certificate: certificate)

        XCTAssertThrowsError(try ProfileRenewalValidator.validate(
            currentProfileData: current,
            replacementProfileData: replacement,
            bundleIdentifier: "com.example.reader",
            deviceUDID: "  ",
            signingCertificate: certificate,
            evaluationDate: now
        )) { error in
            XCTAssertEqual(error as? ProfileRenewalValidator.ValidationError, .deviceNotProvisioned)
        }
    }

    func testReplacementMustKeepCertificateDeviceAndEntitlements() throws {
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let certificate = Data([0x01, 0x02, 0x03])
        let current = try makeProfile(expirationDate: now.addingTimeInterval(3 * 86_400), certificate: certificate)
        let wrongCertificate = try makeProfile(
            expirationDate: now.addingTimeInterval(10 * 86_400),
            certificate: Data([0x04, 0x05, 0x06])
        )
        let wrongDevice = try makeProfile(
            expirationDate: now.addingTimeInterval(10 * 86_400),
            certificate: certificate,
            deviceUDID: "00008110-9999999999999999"
        )
        let fewerGroups = try makeProfile(
            expirationDate: now.addingTimeInterval(10 * 86_400),
            certificate: certificate,
            appGroups: []
        )

        XCTAssertThrowsError(try ProfileRenewalValidator.validate(
            currentProfileData: current,
            replacementProfileData: wrongCertificate,
            bundleIdentifier: "com.example.reader",
            deviceUDID: "00008110-0011223344556677",
            signingCertificate: certificate,
            evaluationDate: now
        )) { error in
            XCTAssertEqual(error as? ProfileRenewalValidator.ValidationError, .certificateNotAuthorized)
        }
        XCTAssertThrowsError(try ProfileRenewalValidator.validate(
            currentProfileData: current,
            replacementProfileData: wrongDevice,
            bundleIdentifier: "com.example.reader",
            deviceUDID: "00008110-0011223344556677",
            signingCertificate: certificate,
            evaluationDate: now
        )) { error in
            XCTAssertEqual(error as? ProfileRenewalValidator.ValidationError, .deviceNotProvisioned)
        }
        XCTAssertThrowsError(try ProfileRenewalValidator.validate(
            currentProfileData: current,
            replacementProfileData: fewerGroups,
            bundleIdentifier: "com.example.reader",
            deviceUDID: "00008110-0011223344556677",
            signingCertificate: certificate,
            evaluationDate: now
        )) { error in
            XCTAssertEqual(
                error as? ProfileRenewalValidator.ValidationError,
                .entitlementRegression("com.apple.security.application-groups")
            )
        }
    }

    private func makeProfile(
        expirationDate: Date,
        certificate: Data,
        deviceUDID: String = "00008110-0011223344556677",
        appGroups: [String] = ["group.example.shared"],
        bundleIdentifier: String = "com.example.reader"
    ) throws -> Data {
        let profile: [String: Any] = [
            "UUID": UUID().uuidString,
            "TeamIdentifier": ["TEAM123456"],
            "DeveloperCertificates": [certificate],
            "ProvisionedDevices": [deviceUDID],
            "ExpirationDate": expirationDate,
            "Entitlements": [
                "application-identifier": "TEAM123456.\(bundleIdentifier)",
                "com.apple.developer.team-identifier": "TEAM123456",
                "com.apple.security.application-groups": appGroups,
                "get-task-allow": true
            ]
        ]
        return try PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)
    }
}

final class ExtensionProfileSigningTests: XCTestCase {
    func testEachExtensionUsesItsOwnProfileAndEntitlementsInTheSigningSlots() async throws {
        let fileManager = FileManager.default
        let work = fileManager.temporaryDirectory.appendingPathComponent("KagiExtensionProfile-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: work) }
        let payload = work.appendingPathComponent("stage/Payload/Reader.app", isDirectory: true)
        let extensionBundle = payload.appendingPathComponent("PlugIns/Share.appex", isDirectory: true)
        try fileManager.createDirectory(at: extensionBundle, withIntermediateDirectories: true)
        try writePlist(
            ["CFBundleIdentifier": "com.example.reader", "CFBundleExecutable": "Reader"],
            to: payload.appendingPathComponent("Info.plist")
        )
        try Self.makeSigningMachO().write(to: payload.appendingPathComponent("Reader"))
        try writePlist(
            [
                "CFBundleIdentifier": "com.example.reader.Share",
                "CFBundleExecutable": "Share"
            ],
            to: extensionBundle.appendingPathComponent("Info.plist")
        )
        try Self.makeSigningMachO().write(to: extensionBundle.appendingPathComponent("Share"))

        let mainProfile = try makeProfile(
            applicationIdentifier: "TEAM123456.*",
            appGroups: ["group.example.main"]
        )
        let extensionProfile = try makeProfile(
            applicationIdentifier: "TEAM123456.com.example.reader.Share",
            appGroups: ["group.example.extension"]
        )
        let extensionProfileURL = work.appendingPathComponent("Share.mobileprovision")
        try extensionProfile.write(to: extensionProfileURL)
        try mainProfile.write(to: payload.appendingPathComponent("embedded.mobileprovision"))
        try extensionProfile.write(to: extensionBundle.appendingPathComponent("embedded.mobileprovision"))
        let archiveURL = work.appendingPathComponent("Reader.ipa")
        try ZipArchiveService.createArchive(from: work.appendingPathComponent("stage"), to: archiveURL, fileManager: fileManager)

        XCTAssertEqual(
            try EmbeddedProvisioningProfileReader.extensionBundleIdentifiers(in: archiveURL),
            ["com.example.reader.Share"]
        )
        let embeddedProfiles = try EmbeddedProvisioningProfileReader.read(from: archiveURL)
        XCTAssertEqual(
            Set(embeddedProfiles.map(\.bundleIdentifier)),
            Set(["com.example.reader", "com.example.reader.Share"])
        )

        let recorder = ZsignCallRecorder()
        let service = CertificateSigningService(zsignExecutor: RecordingZsignExecutor(recorder: recorder))
        _ = try await service.signIPA(
            archiveURL: archiveURL,
            p12Data: Data("test-p12".utf8),
            p12Password: "test-password",
            mobileProvisionData: mainProfile,
            configuration: SigningConfiguration(
                extensionProfiles: [ExtensionProvisioningAssignment(
                    extensionIdentifier: "com.example.reader.Share",
                    mobileProvisionURL: extensionProfileURL
                )]
            ),
            hostOSVersion: "18.0",
            outputDirectory: work
        )

        let calls = recorder.calls
        let extensionCall = try XCTUnwrap(calls.first { $0.appPath.hasSuffix("Share.appex") })
        let extensionEntitlements = try plist(extensionCall.entitlementsData)
        XCTAssertEqual(extensionCall.profileData, extensionProfile)
        XCTAssertEqual(extensionEntitlements["application-identifier"] as? String, "TEAM123456.com.example.reader.Share")
        XCTAssertEqual(
            extensionEntitlements["com.apple.security.application-groups"] as? [String],
            ["group.example.extension"]
        )

        let mainCall = try XCTUnwrap(calls.first { $0.appPath.hasSuffix("Reader.app") })
        let mainEntitlements = try plist(mainCall.entitlementsData)
        XCTAssertEqual(mainCall.profileData, mainProfile)
        XCTAssertEqual(mainEntitlements["com.apple.security.application-groups"] as? [String], ["group.example.main"])
    }

    private static func makeSigningMachO() -> Data {
        var bytes = [UInt8](repeating: 0, count: 4_096)
        writeUInt32(&bytes, offset: 0, value: 0xFEEDFACF)
        writeUInt32(&bytes, offset: 4, value: 0x0100000C)
        writeUInt32(&bytes, offset: 12, value: 2)
        writeUInt32(&bytes, offset: 16, value: 3)
        writeUInt32(&bytes, offset: 20, value: 64)
        writeUInt32(&bytes, offset: 32, value: 0x0000002C)
        writeUInt32(&bytes, offset: 36, value: 24)
        writeUInt32(&bytes, offset: 40, value: 256)
        writeUInt32(&bytes, offset: 44, value: 128)
        writeUInt32(&bytes, offset: 48, value: 0)
        writeUInt32(&bytes, offset: 56, value: 0x00000032)
        writeUInt32(&bytes, offset: 60, value: 24)
        writeUInt32(&bytes, offset: 64, value: 2)
        writeUInt32(&bytes, offset: 68, value: 0x00110200)
        writeUInt32(&bytes, offset: 72, value: 0x00120000)
        writeUInt32(&bytes, offset: 80, value: 0x0000001D)
        writeUInt32(&bytes, offset: 84, value: 16)
        writeUInt32(&bytes, offset: 88, value: 96)
        let signatureCapacity = UInt32(bytes.count - 96)
        writeUInt32(&bytes, offset: 92, value: signatureCapacity)
        return Data(bytes)
    }

    private static func writeUInt32(_ bytes: inout [UInt8], offset: Int, value: UInt32) {
        for byte in 0..<4 {
            bytes[offset + byte] = UInt8((value >> (byte * 8)) & 0xFF)
        }
    }

    private func makeProfile(applicationIdentifier: String, appGroups: [String]) throws -> Data {
        let profile: [String: Any] = [
            "TeamIdentifier": ["TEAM123456"],
            "DeveloperCertificates": [Data([0x10, 0x20, 0x30])],
            "ProvisionedDevices": ["00008110-0011223344556677"],
            "ExpirationDate": Date(timeIntervalSince1970: 2_000_000_000),
            "Entitlements": [
                "application-identifier": applicationIdentifier,
                "com.apple.developer.team-identifier": "TEAM123456",
                "com.apple.security.application-groups": appGroups
            ]
        ]
        return try PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)
    }

    private func writePlist(_ value: [String: Any], to url: URL) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0)
        try data.write(to: url)
    }

    private func plist(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }
}

private struct CapturedZsignCall: Sendable {
    let appPath: String
    let profileData: Data
    let entitlementsData: Data
}

private final class ZsignCallRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [CapturedZsignCall] = []

    var calls: [CapturedZsignCall] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func append(_ call: CapturedZsignCall) {
        lock.lock()
        defer { lock.unlock() }
        storage.append(call)
    }
}

private struct RecordingZsignExecutor: ZsignExecuting {
    let recorder: ZsignCallRecorder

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
        guard let profileData = try? Data(contentsOf: URL(fileURLWithPath: provisionPath)),
              let entitlementsData = try? Data(contentsOf: URL(fileURLWithPath: entitlementsPath)) else {
            return false
        }
        do {
            try SigningTestCodeSigner.signBundle(
                at: URL(fileURLWithPath: appPath),
                provisionData: profileData,
                entitlementsData: entitlementsData,
                customIdentifier: customIdentifier,
                customDisplayName: customDisplayName
            )
            recorder.append(CapturedZsignCall(
                appPath: appPath,
                profileData: profileData,
                entitlementsData: entitlementsData
            ))
            return true
        } catch {
            return false
        }
    }
}
