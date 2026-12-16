// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreArchives
import SigningModels
import Storage
import XCTest
import Signing
@testable import KagiStoreMachO
@testable import Signing

final class SigningEngineTests: XCTestCase {
    func testUncoveredExtensionRemovalIsOptInByDefault() {
        XCTAssertFalse(SigningConfiguration().removeUncoveredExtensions)
    }

    func testAnisetteGeneratorDerivesStableIdentifiers() {
        let identifier = Data(repeating: 0xAB, count: 16)
        XCTAssertEqual(AnisetteGenerator.deviceIdentifier(from: identifier).count, 36)
        XCTAssertEqual(AnisetteGenerator.localUserID(from: identifier).count, 64)
        XCTAssertEqual(AnisetteGenerator.routingInfo(from: ["X-Apple-I-MD-RINFO": NSNumber(value: 17_106_176)]), "17106176")
        XCTAssertEqual(AnisetteGenerator.routingInfo(from: [:]), AnisetteGenerator.defaultRoutingInfo)
    }

    func testFairPlayInspectorReadsEncryptedAndCleanSlices() throws {
        let inspector = FairPlayInspector()
        let encrypted = try inspector.inspect(data: Self.makeThin64MachO(cryptID: 1))
        XCTAssertTrue(encrypted.isFairPlayEncrypted)
        XCTAssertEqual(encrypted.encryptedCount, 1)

        let clean = try inspector.inspect(data: Self.makeThin64MachO(cryptID: 0))
        XCTAssertFalse(clean.isFairPlayEncrypted)
    }

    func testAppClonerPlansSanitizedSuffixAndPPQToken() throws {
        let cloner = AppCloner()
        let plan = try cloner.plan(originalBundleIdentifier: "com.example.app", suffix: "Work Profile!", enablePPQProtection: true)
        XCTAssertEqual(plan.suffix, "work-profile")
        XCTAssertTrue(plan.cloneBundleIdentifier.hasPrefix("com.example.app.clone.work-profile"))
        XCTAssertNotNil(plan.ppqToken)
        XCTAssertThrowsError(try cloner.plan(originalBundleIdentifier: "com.example.app", suffix: "   "))
    }

    func testBatchSigningCoordinatorRunsSeriallyAndRetriesFailures() async {
        let coordinator = BatchSigningCoordinator()
        let first = URL(fileURLWithPath: "/tmp/First.ipa")
        let second = URL(fileURLWithPath: "/tmp/Second.ipa")
        _ = await coordinator.enqueue(archiveURL: first)
        _ = await coordinator.enqueue(archiveURL: second)

        let configuration = SigningConfiguration()
        let summary = await coordinator.run(configuration: configuration) { url, _ in
            if url.lastPathComponent == "Second.ipa" {
                throw KagiError.invalidInput("Synthetic failure")
            }
            return SignedArchiveArtifact(
                signedIPAURL: url,
                bundleIdentifier: "com.example.app",
                displayName: url.lastPathComponent,
                version: "1.0",
                signingIdentityName: "Unit Test"
            )
        }
        XCTAssertEqual(summary.succeeded.count, 1)
        XCTAssertEqual(summary.failed.count, 1)
        let retried = await coordinator.retryFailed()
        XCTAssertEqual(retried.count, 1)
    }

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

    func testPreSignValidatorRejectsInvalidBundleIdentifierAndMalformedMainBinary() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("KagiInvalidPreflight-\(UUID().uuidString)", isDirectory: true)
        let appURL = root.appendingPathComponent("Invalid.app", isDirectory: true)
        try fileManager.createDirectory(at: appURL, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }

        let info: [String: Any] = [
            "CFBundleIdentifier": "not-a-bundle-id",
            "CFBundleExecutable": "Invalid"
        ]
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plist.write(to: appURL.appendingPathComponent("Info.plist"))
        try Data("not a Mach-O executable".utf8).write(to: appURL.appendingPathComponent("Invalid"))

        let report = try PreSignValidator().validate(appBundleURL: appURL, hostOSVersion: "18.0")
        let codes = Set(report.issues.map(\.code))

        XCTAssertFalse(report.canProceed)
        XCTAssertTrue(codes.contains(.invalidBundleIdentifier))
        XCTAssertTrue(codes.contains(.malformedMachO))
    }

    func testPreSignValidatorAuditsExtensionProfilesAndExplicitStripping() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("KagiExtensionPreflight-\(UUID().uuidString)", isDirectory: true)
        let appURL = root.appendingPathComponent("Audit.app", isDirectory: true)
        let extensionURL = appURL.appendingPathComponent("PlugIns/Share.appex", isDirectory: true)
        try fileManager.createDirectory(at: extensionURL, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }

        let appIdentifier = "com.example.extensionaudit"
        let extensionIdentifier = "\(appIdentifier).Share"
        let appInfo: [String: Any] = [
            "CFBundleIdentifier": appIdentifier,
            "CFBundleExecutable": "Audit",
            "MinimumOSVersion": "17.0"
        ]
        let extensionInfo: [String: Any] = [
            "CFBundleIdentifier": extensionIdentifier,
            "CFBundleExecutable": "Share"
        ]
        try PropertyListSerialization.data(fromPropertyList: appInfo, format: .xml, options: 0)
            .write(to: appURL.appendingPathComponent("Info.plist"))
        try PropertyListSerialization.data(fromPropertyList: extensionInfo, format: .xml, options: 0)
            .write(to: extensionURL.appendingPathComponent("Info.plist"))
        try Self.makeThin64MachO(cryptID: 0).write(to: appURL.appendingPathComponent("Audit"))

        let extensionExecutableURL = extensionURL.appendingPathComponent("Share")
        try Self.makeThin64MachO(cryptID: 0).write(to: extensionExecutableURL)

        let profile: [String: Any] = [
            "TeamIdentifier": ["TEAM123456"],
            "ExpirationDate": Date().addingTimeInterval(86_400),
            "Entitlements": ["application-identifier": "TEAM123456.\(appIdentifier)"]
        ]
        let profileXML = try PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)
        let profileData = Data([0x30, 0x80]) + profileXML
        let validator = PreSignValidator()
        let extensionProfile: [String: Any] = [
            "TeamIdentifier": ["TEAM123456"],
            "ExpirationDate": Date().addingTimeInterval(86_400),
            "Entitlements": ["application-identifier": "TEAM123456.\(extensionIdentifier)"]
        ]
        let extensionProfileXML = try PropertyListSerialization.data(
            fromPropertyList: extensionProfile,
            format: .xml,
            options: 0
        )
        let extensionProfileData = Data([0x30, 0x80]) + extensionProfileXML
        let assigned = try validator.validate(
            appBundleURL: appURL,
            hostOSVersion: "18.0",
            mobileProvisionData: profileData,
            extensionProfileData: [extensionIdentifier: extensionProfileData]
        )
        XCTAssertTrue(assigned.canProceed)
        XCTAssertFalse(assigned.issues.contains { $0.code == .extensionProfileMissing })

        let wildcardMainProfile: [String: Any] = [
            "TeamIdentifier": ["TEAM123456"],
            "ExpirationDate": Date().addingTimeInterval(86_400),
            "Entitlements": ["application-identifier": "TEAM123456.com.example.*"]
        ]
        let wildcardMainXML = try PropertyListSerialization.data(
            fromPropertyList: wildcardMainProfile,
            format: .xml,
            options: 0
        )
        let wildcardMainData = Data([0x30, 0x80]) + wildcardMainXML
        let parentProfileFallback = try validator.validate(
            appBundleURL: appURL,
            hostOSVersion: "18.0",
            mobileProvisionData: wildcardMainData
        )
        XCTAssertTrue(parentProfileFallback.canProceed)
        XCTAssertTrue(parentProfileFallback.issues.contains {
            $0.code == .extensionProfileFallback && $0.severity == .warning
        })
        XCTAssertFalse(parentProfileFallback.issues.contains { $0.code == .extensionProfileMissing })

        var x86Bytes = Array(Self.makeThin64MachO(cryptID: 0))
        Self.writeU32(&x86Bytes, 4, 0x01000007)
        try Data(x86Bytes).write(to: extensionExecutableURL)
        let unstripped = try validator.validate(
            appBundleURL: appURL,
            hostOSVersion: "18.0",
            mobileProvisionData: profileData
        )

        XCTAssertFalse(unstripped.canProceed)
        XCTAssertEqual(unstripped.auditedExtensionCount, 1)
        XCTAssertTrue(unstripped.issues.contains { $0.code == .unsupportedArchitecture })
        XCTAssertTrue(unstripped.issues.contains { $0.code == .extensionProfileMissing })

        let automaticallyRemoved = try validator.validate(
            appBundleURL: appURL,
            hostOSVersion: "18.0",
            mobileProvisionData: profileData,
            removeUncoveredExtensions: true
        )
        XCTAssertTrue(automaticallyRemoved.canProceed)
        XCTAssertTrue(automaticallyRemoved.issues.contains {
            $0.code == .unsupportedArchitecture && $0.severity == .warning
        })
        XCTAssertTrue(automaticallyRemoved.issues.contains {
            $0.code == .extensionProfileMissing && $0.severity == .warning
        })

        let stripped = try validator.validate(
            appBundleURL: appURL,
            hostOSVersion: "18.0",
            mobileProvisionData: profileData,
            strippedExtensionIdentifiers: [extensionIdentifier]
        )

        XCTAssertTrue(stripped.canProceed)
        XCTAssertTrue(stripped.issues.contains {
            $0.code == .unsupportedArchitecture && $0.severity == .warning
        })
    }

    func testPreSignValidatorHonoursMinimumOSOverride() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("KagiMinOS-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempDir) }

        let appURL = tempDir.appendingPathComponent("FutureApp.app", isDirectory: true)
        try fm.createDirectory(at: appURL, withIntermediateDirectories: true)
        let info: [String: Any] = [
            "CFBundleIdentifier": "com.example.future",
            "CFBundleDisplayName": "FutureApp",
            "CFBundleShortVersionString": "1.0",
            "MinimumOSVersion": "19.0",
            "CFBundleExecutable": "FutureApp"
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: appURL.appendingPathComponent("Info.plist"))
        try Self.makeThin64MachO(cryptID: 0).write(to: appURL.appendingPathComponent("FutureApp"))

        let validator = PreSignValidator()
        let blocked = try validator.validate(appBundleURL: appURL, hostOSVersion: "17.5")
        XCTAssertTrue(blocked.issues.contains { $0.code == .minimumOSIncompatible })
        XCTAssertTrue(blocked.issues.contains {
            $0.code == .minimumOSIncompatible
                && $0.message.contains("requires iOS 19.0 or newer")
                && $0.message.contains("current device runs iOS 17.5")
        })
        let compatibleHost = try validator.validate(appBundleURL: appURL, hostOSVersion: "19.0")
        XCTAssertFalse(compatibleHost.issues.contains { $0.code == .minimumOSIncompatible })

        // A deliberate downgrade replaces the floor, so the same bundle now passes step 1.
        let patched = try validator.validate(
            appBundleURL: appURL,
            hostOSVersion: "17.5",
            minimumOSVersionOverride: "15.0"
        )
        XCTAssertFalse(patched.issues.contains { $0.code == .minimumOSIncompatible })

        // Malformed overrides are ignored rather than written into the plist.
        let malformed = try validator.validate(
            appBundleURL: appURL,
            hostOSVersion: "17.5",
            minimumOSVersionOverride: "fifteen"
        )
        XCTAssertTrue(malformed.issues.contains { $0.code == .minimumOSIncompatible })
    }

    func testVersionNumberValidationRejectsMalformedOverrides() {
        XCTAssertTrue(CertificateSigningService.isValidVersionNumber("15"))
        XCTAssertTrue(CertificateSigningService.isValidVersionNumber("15.0"))
        XCTAssertTrue(CertificateSigningService.isValidVersionNumber("16.4.1"))
        XCTAssertFalse(CertificateSigningService.isValidVersionNumber(""))
        XCTAssertFalse(CertificateSigningService.isValidVersionNumber("15."))
        XCTAssertFalse(CertificateSigningService.isValidVersionNumber("15.0.0.1"))
        XCTAssertFalse(CertificateSigningService.isValidVersionNumber("iOS 15"))
        XCTAssertFalse(CertificateSigningService.isValidVersionNumber("15-beta"))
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

        let extensionURL = appURL.appendingPathComponent("PlugIns/ShareExt.appex", isDirectory: true)
        try fm.createDirectory(at: extensionURL, withIntermediateDirectories: true)
        let extensionInfo: [String: Any] = [
            "CFBundleIdentifier": "com.example.sample.ShareExt",
            "CFBundleExecutable": "ShareExt"
        ]
        try PropertyListSerialization.data(fromPropertyList: extensionInfo, format: .xml, options: 0)
            .write(to: extensionURL.appendingPathComponent("Info.plist"))
        try Self.makeThin64MachO(cryptID: 0).write(to: extensionURL.appendingPathComponent("ShareExt"))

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
        let extensionProfileDict: [String: Any] = [
            "Name": "Extension Test Profile",
            "TeamIdentifier": ["TEAMABC123"],
            "TeamName": "Unit Test Team",
            "ProvisionedDevices": ["00008130-0011223344556677"],
            "ExpirationDate": Date().addingTimeInterval(86_400 * 30),
            "Entitlements": [
                "application-identifier": "TEAMABC123.com.example.sample.clone.alt.ShareExt"
            ]
        ]
        let extensionProfileURL = work.appendingPathComponent("ShareExt.mobileprovision")
        try PropertyListSerialization.data(fromPropertyList: extensionProfileDict, format: .xml, options: 0)
            .write(to: extensionProfileURL)

        let config = SigningConfiguration(
            customDisplayName: "Sample Pro",
            appearanceOverride: .dark,
            enableFilesAccess: true,
            enableLiquidGlassCompatibility: true,
            slimmingOptions: IPASlimmingOptions(cloneSuffix: "alt"),
            extensionProfiles: [ExtensionProvisioningAssignment(
                extensionIdentifier: "com.example.sample.clone.alt.ShareExt",
                mobileProvisionURL: extensionProfileURL
            )]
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

        let failingSigner = CertificateSigningService(zsignExecutor: MockZsignExecutor(
            failingBundleIdentifier: "com.example.sample.clone.alt.ShareExt"
        ))
        do {
            _ = try await failingSigner.signIPA(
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
            XCTFail("A failed wildcard extension signing operation must stop the IPA signing pipeline.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Failed to sign extension"))
        }
    }

    // MARK: - Helpers

    private struct MockZsignExecutor: ZsignExecuting {
        let failingBundleIdentifier: String?

        init(failingBundleIdentifier: String? = nil) {
            self.failingBundleIdentifier = failingBundleIdentifier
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
            guard customIdentifier != failingBundleIdentifier,
                  let profileData = try? Data(contentsOf: URL(fileURLWithPath: provisionPath)),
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
                return true
            } catch {
                return false
            }
        }
    }

    private static func makeThin64MachO(cryptID: UInt32) -> Data {
        var bytes = [UInt8](repeating: 0, count: 4096)
        // mach_header_64 with encryption, build-version, and reserved signature load commands.
        writeU32(&bytes, 0, 0xFEEDFACF)
        writeU32(&bytes, 4, 0x0100000C)
        writeU32(&bytes, 8, 0)
        writeU32(&bytes, 12, 2)
        writeU32(&bytes, 16, 3)
        writeU32(&bytes, 20, 64)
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

        // Command 2 at 80: LC_CODE_SIGNATURE with a file-tail reservation for the test signer.
        writeU32(&bytes, 80, 0x0000001D)
        writeU32(&bytes, 84, 16)
        writeU32(&bytes, 88, 96)
        let signatureCapacity = UInt32(bytes.count - 96)
        writeU32(&bytes, 92, signatureCapacity)
        return Data(bytes)
    }

    private static func writeU32(_ buf: inout [UInt8], _ offset: Int, _ val: UInt32) {
        buf[offset] = UInt8(val & 0xFF)
        buf[offset + 1] = UInt8((val >> 8) & 0xFF)
        buf[offset + 2] = UInt8((val >> 16) & 0xFF)
        buf[offset + 3] = UInt8((val >> 24) & 0xFF)
    }
}
