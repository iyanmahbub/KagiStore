// Copyright (c) KagiStore. All rights reserved.

import CoreDomain
import CoreInfrastructure
import Foundation
import XCTest
@testable import SigningEngine

final class SigningEngineTests: XCTestCase {
    func testIPASlimmerPathFilteringAndAppClonerRewriting() throws {
        let slimmer = IPASlimmer()
        let options = IPASlimmingOptions(
            stripWatchApps: true,
            stripUnusedLocalizations: true,
            retainedLocalizations: ["Base", "en"],
            cloneSuffix: "Work Profile",
            enablePPQProtection: true,
            ppqToken: "ppq99a"
        )

        XCTAssertTrue(slimmer.shouldRemoveRelativePath("Watch/Companion.app/Info.plist", options: options))
        XCTAssertTrue(slimmer.shouldRemoveRelativePath("_WatchKitStub/WK", options: options))
        XCTAssertTrue(slimmer.shouldRemoveRelativePath("fr.lproj/Localizable.strings", options: options))
        XCTAssertTrue(slimmer.shouldRemoveRelativePath("Frameworks/UI.framework/ja.lproj/Strings.strings", options: options))
        XCTAssertFalse(slimmer.shouldRemoveRelativePath("Base.lproj/Main.storyboardc", options: options))
        XCTAssertFalse(slimmer.shouldRemoveRelativePath("en.lproj/Localizable.strings", options: options))
        XCTAssertFalse(slimmer.shouldRemoveRelativePath("Assets.car", options: options))

        let resolved = slimmer.resolveBundleIdentifier(
            originalBundleIdentifier: "com.example.reader",
            customBundleIdentifier: nil,
            options: options
        )
        XCTAssertEqual(resolved, "com.example.reader.clone.work-profile.ppq99a")

        // Verify on-disk slimming and nested PlugIns bundle ID update
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("KagiSlimmerTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempDir) }
        let appURL = tempDir.appendingPathComponent("Demo.app", isDirectory: true)
        try fm.createDirectory(at: appURL, withIntermediateDirectories: true)

        let rootInfo: [String: Any] = ["CFBundleIdentifier": "com.example.reader", "CFBundleExecutable": "Demo"]
        try PropertyListSerialization.data(fromPropertyList: rootInfo, format: .xml, options: 0)
            .write(to: appURL.appendingPathComponent("Info.plist"))

        let watchDir = appURL.appendingPathComponent("Watch/WatchApp.app", isDirectory: true)
        try fm.createDirectory(at: watchDir, withIntermediateDirectories: true)
        try Data(repeating: 0xAA, count: 512).write(to: watchDir.appendingPathComponent("WatchBin"))

        let frDir = appURL.appendingPathComponent("fr.lproj", isDirectory: true)
        try fm.createDirectory(at: frDir, withIntermediateDirectories: true)
        try Data("bonjour".utf8).write(to: frDir.appendingPathComponent("Localizable.strings"))

        let enDir = appURL.appendingPathComponent("en.lproj", isDirectory: true)
        try fm.createDirectory(at: enDir, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: enDir.appendingPathComponent("Localizable.strings"))

        let pluginDir = appURL.appendingPathComponent("PlugIns/ShareExt.appex", isDirectory: true)
        try fm.createDirectory(at: pluginDir, withIntermediateDirectories: true)
        let pluginInfo: [String: Any] = ["CFBundleIdentifier": "com.example.reader.ShareExt"]
        try PropertyListSerialization.data(fromPropertyList: pluginInfo, format: .xml, options: 0)
            .write(to: pluginDir.appendingPathComponent("Info.plist"))

        let report = try slimmer.apply(to: appURL, options: options, fileManager: fm)
        XCTAssertEqual(report.effectiveBundleIdentifier, "com.example.reader.clone.work-profile.ppq99a")
        XCTAssertGreaterThan(report.reclaimedBytes, 500)
        XCTAssertFalse(fm.fileExists(atPath: appURL.appendingPathComponent("Watch").path))
        XCTAssertFalse(fm.fileExists(atPath: frDir.path))
        XCTAssertTrue(fm.fileExists(atPath: enDir.path))

        let updatedPluginData = try Data(contentsOf: pluginDir.appendingPathComponent("Info.plist"))
        let updatedPlugin = try PropertyListSerialization.propertyList(from: updatedPluginData, format: nil) as? [String: Any]
        XCTAssertEqual(updatedPlugin?["CFBundleIdentifier"] as? String, "com.example.reader.clone.work-profile.ppq99a.ShareExt")
    }

    func testPreSignValidatorDetectsMinimumOSFairPlayAndUDIDMismatch() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("KagiPreSign-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempDir) }

        let appURL = tempDir.appendingPathComponent("EncryptedApp.app", isDirectory: true)
        try fm.createDirectory(at: appURL, withIntermediateDirectories: true)

        let info: [String: Any] = [
            "CFBundleIdentifier": "com.example.encrypted",
            "CFBundleDisplayName": "EncryptedApp",
            "CFBundleShortVersionString": "2.1.0",
            "MinimumOSVersion": "18.2",
            "CFBundleExecutable": "EncryptedApp"
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: appURL.appendingPathComponent("Info.plist"))

        // Synthetic 64-bit Mach-O with LC_ENCRYPTION_INFO_64 (cryptid = 1)
        let encryptedMachO = Self.makeThin64MachO(cryptID: 1)
        try encryptedMachO.write(to: appURL.appendingPathComponent("EncryptedApp"))

        let profileDict: [String: Any] = [
            "Name": "Dev Profile",
            "TeamIdentifier": ["TEAM123456"],
            "ProvisionedDevices": ["00008110-0011223344556677"],
            "ExpirationDate": Date().addingTimeInterval(86_400 * 5),
            "Entitlements": [
                "application-identifier": "TEAM123456.com.example.encrypted",
                "get-task-allow": true
            ]
        ]
        let profileXML = try PropertyListSerialization.data(fromPropertyList: profileDict, format: .xml, options: 0)
        let mobileProvision = Data([0x30, 0x80]) + profileXML

        let validator = PreSignValidator()
        let report = try validator.validate(
            appBundleURL: appURL,
            hostOSVersion: "17.5",
            deviceUDID: "00008110-9999999999999999",
            mobileProvisionData: mobileProvision,
            revocationStatus: .revoked(date: .now, reason: "Superseded")
        )

        XCTAssertFalse(report.canProceed)
        XCTAssertTrue(report.isFairPlayEncrypted)
        let codes = Set(report.issues.map(\.code))
        XCTAssertTrue(codes.contains(.minimumOSIncompatible))
        XCTAssertTrue(codes.contains(.fairPlayEncrypted))
        XCTAssertTrue(codes.contains(.deviceUDIDMissing))
        XCTAssertTrue(codes.contains(.revokedCertificate))
    }

    func testAppleIDSigningServiceGeneratesLocalKeypairCSRAndPKCS12() throws {
        let service = AppleIDSigningService()
        let rsaMaterial = try service.generateLocalKeypairAndCSR(
            commonName: "Development Unit Test",
            emailAddress: "dev@example.com",
            kind: .rsa2048
        )
        XCTAssertTrue(rsaMaterial.csrPEM.contains("BEGIN CERTIFICATE REQUEST"))
        XCTAssertFalse(rsaMaterial.privateKeyPEM.isEmpty)
        XCTAssertFalse(rsaMaterial.publicKeyDER.isEmpty)

        let ecMaterial = try service.generateLocalKeypairAndCSR(
            commonName: "Development EC Test",
            emailAddress: "ec@example.com",
            kind: .ecP256
        )
        XCTAssertTrue(ecMaterial.csrPEM.contains("BEGIN CERTIFICATE REQUEST"))
    }

    func testCertificateSigningServiceEndToEndWithMockZsignExecutor() async throws {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("KagiCertSignTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: work) }

        let stage = work.appendingPathComponent("stage", isDirectory: true)
        let appURL = stage.appendingPathComponent("Payload/Sample.app", isDirectory: true)
        try fm.createDirectory(at: appURL, withIntermediateDirectories: true)

        let info: [String: Any] = [
            "CFBundleIdentifier": "com.example.sample",
            "CFBundleDisplayName": "Sample",
            "CFBundleShortVersionString": "1.0.0",
            "MinimumOSVersion": "17.0",
            "CFBundleExecutable": "Sample"
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: appURL.appendingPathComponent("Info.plist"))
        try Self.makeThin64MachO(cryptID: 0).write(to: appURL.appendingPathComponent("Sample"))

        let ipaURL = work.appendingPathComponent("Sample.ipa")
        try ZipArchiveService.createArchive(from: stage, to: ipaURL, fileManager: fm)

        let profileDict: [String: Any] = [
            "Name": "Test Profile",
            "TeamIdentifier": ["TEAMABC123"],
            "TeamName": "Unit Test Team",
            "ProvisionedDevices": ["00008130-0011223344556677"],
            "ExpirationDate": Date().addingTimeInterval(86_400 * 30),
            "Entitlements": ["application-identifier": "TEAMABC123.*"]
        ]
        let provData = try PropertyListSerialization.data(fromPropertyList: profileDict, format: .xml, options: 0)

        let signer = CertificateSigningService(zsignExecutor: MockZsignExecutor())
        let config = SigningConfiguration(
            customDisplayName: "Sample Pro",
            appearanceOverride: .dark,
            enableFilesAccess: true,
            enableLiquidGlassCompatibility: true,
            slimmingOptions: IPASlimmingOptions(cloneSuffix: "alt")
        )

        let artifact = try await signer.signIPA(
            archiveURL: ipaURL,
            p12Data: Data("mock-p12".utf8),
            p12Password: "pass",
            mobileProvisionData: provData,
            configuration: config,
            hostOSVersion: "18.0",
            deviceUDID: "00008130-0011223344556677",
            revocationStatus: .valid,
            outputDirectory: work
        )

        XCTAssertEqual(artifact.bundleIdentifier, "com.example.sample.clone.alt")
        XCTAssertTrue(fm.fileExists(atPath: artifact.signedIPAURL.path))
    }

    // MARK: - Helpers

    private struct MockZsignExecutor: ZsignExecuting {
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
            let infoURL = URL(fileURLWithPath: appPath).appendingPathComponent("Info.plist")
            if !customDisplayName.isEmpty,
               let data = try? Data(contentsOf: infoURL),
               var plist = (try? PropertyListSerialization.propertyList(from: data, options: [.mutableContainersAndLeaves], format: nil)) as? [String: Any] {
                plist["CFBundleDisplayName"] = customDisplayName
                if let encoded = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
                    try? encoded.write(to: infoURL)
                }
            }
            return true
        }
    }

    private static func makeThin64MachO(cryptID: UInt32) -> Data {
        var bytes = [UInt8](repeating: 0, count: 4096)
        // mach_header_64: magic=0xFEEDFACF, cputype=ARM64(0x0100000C), cpusubtype=0, filetype=MH_EXECUTE(2), ncmds=2, sizeofcmds=56
        writeU32(&bytes, 0, 0xFEEDFACF)
        writeU32(&bytes, 4, 0x0100000C)
        writeU32(&bytes, 8, 0)
        writeU32(&bytes, 12, 2)
        writeU32(&bytes, 16, 2)
        writeU32(&bytes, 20, 48)
        writeU32(&bytes, 24, 0)
        writeU32(&bytes, 28, 0)

        // Command 0 at 32: LC_ENCRYPTION_INFO_64 (0x2C), cmdsize=24
        writeU32(&bytes, 32, 0x0000002C)
        writeU32(&bytes, 36, 24)
        writeU32(&bytes, 40, 512)
        writeU32(&bytes, 44, 256)
        writeU32(&bytes, 48, cryptID)
        writeU32(&bytes, 52, 0)

        // Command 1 at 56: LC_BUILD_VERSION (0x32), cmdsize=24
        writeU32(&bytes, 56, 0x00000032)
        writeU32(&bytes, 60, 24)
        writeU32(&bytes, 64, 2) // PLATFORM_IOS
        writeU32(&bytes, 68, 0x00110000)
        writeU32(&bytes, 72, 0x00120000)
        writeU32(&bytes, 76, 0)
        return Data(bytes)
    }

    private static func writeU32(_ buf: inout [UInt8], _ offset: Int, _ val: UInt32) {
        buf[offset] = UInt8(val & 0xFF)
        buf[offset + 1] = UInt8((val >> 8) & 0xFF)
        buf[offset + 2] = UInt8((val >> 16) & 0xFF)
        buf[offset + 3] = UInt8((val >> 24) & 0xFF)
    }
}
