//
//  ArchiveTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class ArchiveTests: XCTestCase {
    // MARK: - CRC-32

    func testCRC32KnownVector() {
        // The standard check value for "123456789".
        XCTAssertEqual(CRC32.checksum(Data("123456789".utf8)), 0xCBF4_3926)
        XCTAssertEqual(CRC32.checksum(Data()), 0)
        XCTAssertEqual(CRC32.checksum(Data([0x00])), 0xD202_EF8D)
    }

    // MARK: - ZIP round trip

    func testRoundTripStoredEntries() throws {
        var writer = ZipArchiveWriter()
        try try writer.addFile(path: "hello.txt", data: Data("hello kagi".utf8))
        try writer.addFile(path: "zeros.bin", data: Data(repeating: 0x5A, count: 300))

        let archive = try ZipArchiveReader(data: writer.serialized())
        for entry in archive.allEntries { _ = try archive.extract(entry) }

        XCTAssertEqual(archive.allEntries.map(\.name).sorted(), ["hello.txt", "zeros.bin"])
        let hello = try XCTUnwrap(archive.entry(named: "hello.txt"))
        XCTAssertEqual(hello.uncompressedSize, Int64(Data("hello kagi".utf8).count))
        XCTAssertEqual(try archive.extract(hello), Data("hello kagi".utf8))
        XCTAssertEqual(CRC32.checksum(try archive.extract(hello)), hello.crc32)
    }

    func testRoundTripCompressibleEntry() throws {
        // Long repetitive content forces the deflate branch, exercising
        // DeflateEncoder against the reader's inflate.
        let text = Array(repeating: "KagiStore fixed huffman block. ", count: 400)
            .joined()
        let payload = Data(text.utf8)

        var writer = ZipArchiveWriter()
        try writer.addFile(path: "big.txt", data: payload)

        let archive = try ZipArchiveReader(data: writer.serialized())
        for entry in archive.allEntries { _ = try archive.extract(entry) }
        let entry = try XCTUnwrap(archive.entry(named: "big.txt"))
        XCTAssertLessThan(
            entry.compressedSize, entry.uncompressedSize,
            "compressible data should shrink")
        let decoded = try archive.extract(entry)
        XCTAssertEqual(decoded, payload)
        XCTAssertEqual(CRC32.checksum(decoded), entry.crc32)
    }

    func testExtractSkipsOtherPrefixes() throws {
        var writer = ZipArchiveWriter()
        try writer.addFile(path: "Payload/App.app/Info.plist", data: Data("app".utf8))
        try writer.addFile(path: "other.txt", data: Data("other".utf8))
        try writer.addFile(path: "Payload/App.app/", data: Data())

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("kagi-extract-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let archive = try ZipArchiveReader(data: writer.serialized())
        try archive.extract(prefix: "Payload/", to: root)

        let extracted = root.appendingPathComponent("App.app/Info.plist")
        XCTAssertEqual(try Data(contentsOf: extracted), Data("app".utf8))
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: root.appendingPathComponent("other.txt").path))
    }

    func testWriterDirectoryEntriesAndFormat() throws {
        var writer = ZipArchiveWriter()
        try writer.addFile(path: "Payload/", data: Data())
        try writer.addFile(path: "Payload/file.txt", data: Data("x".utf8))

        let names = try ZipArchiveReader(data: writer.serialized()).allEntries.map(\.name)
        XCTAssertTrue(names.contains("Payload/"))
        XCTAssertTrue(names.contains("Payload/file.txt"))
    }

    // MARK: - IPA inspection

    func testOnDemandDeepArchiveValidationStreamsAndCRCChecksMembers() throws {
        var writer = ZipArchiveWriter()
        try writer.addFile(path: "Payload/", data: Data())
        try writer.addFile(path: "Payload/Deep.app/Info.plist", data: Data(infoPlist().utf8))
        try writer.addFile(path: "Payload/Deep.app/resource.bin", data: Data(repeating: 0x5A, count: 128 * 1024))
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("deep-validation-\(UUID().uuidString).ipa")
        try writer.serialized().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let result = try IPAInspectionService().verifyArchiveIntegrity(at: url)
        XCTAssertEqual(result.verifiedEntryCount, 2)
        XCTAssertTrue(result.result.contains("CRC validation"))
    }

    func testInspectionReportExportsSafeMetadataAndDigest() throws {
        var writer = ZipArchiveWriter()
        try writer.addFile(path: "Payload/", data: Data())
        try writer.addFile(
            path: "Payload/Report.app/Info.plist",
            data: Data(infoPlist().utf8))
        try writer.addFile(path: "Payload/Report.app/Demo", data: Data([0x01, 0x02, 0x03]))
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("inspection-report-\(UUID().uuidString).ipa")
        try writer.serialized().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let report = try IPAInspectionService().inspect(url)
        XCTAssertEqual(report.bundleIdentifier, "com.example.demo")
        XCTAssertEqual(report.packageSHA256.count, 64)
        XCTAssertEqual(report.archiveEntryCount, 3)
        XCTAssertFalse(report.integrityScope.isEmpty)
        XCTAssertFalse(report.exportJSON.contains("privateKey"))
        XCTAssertFalse(report.exportJSON.contains("PKCS#12"))
    }

    func testInspectionIncludesBoundedDeclaredAppCapabilities() throws {
        var info: [String: Any] = [
            "CFBundleIdentifier": "com.example.capabilities",
            "CFBundleDisplayName": "Capabilities",
            "CFBundleExecutable": "Capabilities",
            "CFBundleShortVersionString": "2.1",
            "CFBundleVersion": "21",
            "MinimumOSVersion": "17.0",
            "DTSDKName": "iphoneos18.0",
            "DTXcode": "1600",
            "UIDeviceFamily": [1, 2],
            "UIBackgroundModes": (0..<80).map { "mode-\($0)" },
            "UIFileSharingEnabled": true,
            "CFBundleURLTypes": [["CFBundleURLSchemes": ["demo", "demo-app", "demo"]]],
            "NSCameraUsageDescription": String(repeating: "Camera reason. ", count: 300),
        ]
        for index in 0..<70 {
            info["NSCustom\(index)UsageDescription"] = "Custom access reason \(index)."
        }
        let infoData = try PropertyListSerialization.data(
            fromPropertyList: info, format: .xml, options: 0)
        var writer = ZipArchiveWriter()
        try writer.addFile(
            path: "Payload/Capabilities.app/Info.plist", data: infoData)
        try writer.addFile(
            path: "Payload/Capabilities.app/en.lproj/Localizable.strings",
            data: Data("\"hello\" = \"Hello\";".utf8))
        try writer.addFile(
            path: "Payload/Capabilities.app/fr.lproj/Localizable.strings",
            data: Data("\"hello\" = \"Bonjour\";".utf8))
        try writer.addFile(
            path: "Payload/Capabilities.app/Base.lproj/Localizable.strings",
            data: Data("\"hello\" = \"Hello\";".utf8))
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("declared-capabilities-\(UUID().uuidString).ipa")
        let packageData = try writer.serialized()
        try packageData.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let inspector = IPAInspector()
        let fileBackedInfo = try inspector.inspect(contentsOf: url)
        let inMemoryInfo = try inspector.inspect(packageData)
        XCTAssertEqual(
            fileBackedInfo.privacyUsageDescriptions, inMemoryInfo.privacyUsageDescriptions)
        XCTAssertEqual(fileBackedInfo.backgroundModes, inMemoryInfo.backgroundModes)
        XCTAssertEqual(fileBackedInfo.urlSchemes, inMemoryInfo.urlSchemes)
        let report = try IPAInspectionService().inspect(url)
        XCTAssertEqual(report.registeredURLSchemes, ["demo", "demo-app"])
        XCTAssertEqual(report.backgroundModes?.count, 64)
        XCTAssertEqual(report.supportedDeviceFamilies, ["iPad", "iPhone"])
        XCTAssertEqual(report.fileSharingEnabled, true)
        XCTAssertEqual(report.builtWithSDK, "iphoneos18.0")
        XCTAssertEqual(report.builtWithXcode, "1600")
        XCTAssertEqual(report.localizationIdentifiers, ["en", "fr"])
        let privacyUsages = try XCTUnwrap(report.privacyUsageDescriptions)
        XCTAssertEqual(privacyUsages.count, 64)
        XCTAssertTrue(privacyUsages.allSatisfy { $0.reason.count <= 2_048 })
        XCTAssertTrue(report.exportJSON.contains("NSCameraUsageDescription"))
        XCTAssertNil(report.embeddedProfile)

        var legacyExport = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(report.exportJSON.utf8)) as? [String: Any])
        for key in [
            "privacyUsageDescriptions", "backgroundModes", "registeredURLSchemes",
            "supportedDeviceFamilies", "localizationIdentifiers", "fileSharingEnabled",
            "builtWithSDK", "builtWithXcode",
        ] {
            legacyExport.removeValue(forKey: key)
        }
        let legacyData = try JSONSerialization.data(withJSONObject: legacyExport)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let legacyReport = try decoder.decode(IPAInspectionReport.self, from: legacyData)
        XCTAssertNil(legacyReport.privacyUsageDescriptions)
        XCTAssertNil(legacyReport.backgroundModes)
    }

    func testInspectorReportsExecutableHardeningAndTransportSecurity() throws {
        let info: [String: Any] = [
            "CFBundleIdentifier": "com.example.hardened",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1",
            "CFBundleExecutable": "Demo",
            "NSAppTransportSecurity": [
                "NSAllowsArbitraryLoads": true,
                "NSAllowsLocalNetworking": true,
                "NSExceptionDomains": [
                    "insecure.example.com": [
                        "NSExceptionAllowsInsecureHTTPLoads": true,
                    ],
                    "secure.example.com": [
                        "NSExceptionAllowsInsecureHTTPLoads": false,
                    ],
                ],
            ],
        ]
        let infoData = try PropertyListSerialization.data(
            fromPropertyList: info, format: .xml, options: 0)
        var writer = ZipArchiveWriter()
        try writer.addFile(
            path: "Payload/Hardened.app/Info.plist", data: infoData)
        try writer.addFile(
            path: "Payload/Hardened.app/Demo", data: Self.hardenedMachO())
        let packageData = try writer.serialized()
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("hardening-ats-\(UUID().uuidString).ipa")
        try packageData.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let inspector = IPAInspector()
        let fileBackedInfo = try inspector.inspect(contentsOf: url)
        let inMemoryInfo = try inspector.inspect(packageData)
        XCTAssertEqual(
            fileBackedInfo.appTransportSecurity, inMemoryInfo.appTransportSecurity)
        XCTAssertEqual(fileBackedInfo.is64BitExecutable, inMemoryInfo.is64BitExecutable)
        XCTAssertEqual(
            fileBackedInfo.isPositionIndependentExecutable,
            inMemoryInfo.isPositionIndependentExecutable)
        XCTAssertEqual(
            fileBackedInfo.hasStackCanarySymbol, inMemoryInfo.hasStackCanarySymbol)

        let transportSecurity = try XCTUnwrap(fileBackedInfo.appTransportSecurity)
        XCTAssertEqual(transportSecurity.allowsArbitraryLoads, true)
        XCTAssertEqual(transportSecurity.allowsLocalNetworking, true)
        XCTAssertEqual(
            transportSecurity.exceptionDomains,
            ["insecure.example.com", "secure.example.com"])
        XCTAssertEqual(
            transportSecurity.insecureExceptionDomains, ["insecure.example.com"])
        XCTAssertFalse(transportSecurity.isMalformed)

        XCTAssertEqual(fileBackedInfo.is64BitExecutable, true)
        XCTAssertEqual(fileBackedInfo.isPositionIndependentExecutable, true)
        XCTAssertEqual(fileBackedInfo.executableAllowsStackExecution, true)
        XCTAssertEqual(fileBackedInfo.executableHeaderFlags, 0x0022_0000)
        XCTAssertEqual(fileBackedInfo.executableMachOFileType, 2)
        XCTAssertEqual(fileBackedInfo.hasStackCanarySymbol, true)
        XCTAssertEqual(fileBackedInfo.hasObjectiveCRuntimeReleaseSymbol, true)

        let report = try IPAInspectionService().inspect(url)
        XCTAssertEqual(report.appTransportSecurity, transportSecurity)
        XCTAssertEqual(report.mainExecutableSecurity?.is64Bit, true)
        XCTAssertEqual(
            report.mainExecutableSecurity?.isPositionIndependentExecutable, true)
        XCTAssertEqual(report.mainExecutableSecurity?.allowsStackExecution, true)
        XCTAssertEqual(report.mainExecutableSecurity?.headerFlags, 0x0022_0000)
        XCTAssertEqual(report.mainExecutableSecurity?.machOFileType, 2)
        XCTAssertEqual(report.mainExecutableSecurity?.hasStackCanarySymbol, true)
        XCTAssertEqual(
            report.mainExecutableSecurity?.hasObjectiveCRuntimeReleaseSymbol, true)
        XCTAssertTrue(report.exportJSON.contains("insecure.example.com"))
        XCTAssertTrue(report.compatibilityFindings.contains {
            $0.id == "main-executable-stack-execution"
        })
        XCTAssertTrue(report.compatibilityFindings.contains {
            $0.id == "app-transport-security-arbitrary-loads"
        })
        XCTAssertTrue(report.compatibilityFindings.contains {
            $0.id == "app-transport-security-insecure-exceptions"
        })
        XCTAssertFalse(report.compatibilityFindings.contains {
            $0.id == "main-executable-not-pie"
        })
    }

    func testInspectionInventoriesWatchAppsAndAppClipsAsProvisionedTargets() throws {
        var writer = ZipArchiveWriter()
        try writer.addFile(
            path: "Payload/Demo.app/Info.plist", data: Data(infoPlist().utf8))
        for (path, identifier, executable) in [
            ("Watch/Demo Watch.app", "com.example.demo.watch", "WatchApp"),
            ("AppClips/Demo Clip.app", "com.example.demo.clip", "ClipApp"),
            ("PlugIns/Widget.appex", "com.example.demo.widget", "Widget"),
        ] {
            let info: [String: Any] = [
                "CFBundleIdentifier": identifier,
                "CFBundleExecutable": executable,
            ]
            let data = try PropertyListSerialization.data(
                fromPropertyList: info, format: .xml, options: 0)
            try writer.addFile(
                path: "Payload/Demo.app/\(path)/Info.plist", data: data)
        }

        let package = try writer.serialized()
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("nested-target-inventory-\(UUID().uuidString).ipa")
        try package.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let inspector = IPAInspector()
        let info = try inspector.inspect(package)
        let fileBackedInfo = try inspector.inspect(contentsOf: url)
        let expected = Set([
            "com.example.demo.watch",
            "com.example.demo.clip",
            "com.example.demo.widget",
        ])
        XCTAssertEqual(Set(info.extensions.map(\.bundleIdentifier)), expected)
        XCTAssertEqual(Set(fileBackedInfo.extensions.map(\.bundleIdentifier)), expected)
    }

    func testCompatibilityFindingsAlwaysCarryComponentEvidenceAndRemediation() throws {
        var writer = ZipArchiveWriter()
        try writer.addFile(
            path: "Payload/Demo.app/Info.plist",
            data: Data(infoPlist().utf8))
        let extensionInfo: [String: Any] = [
            "CFBundleIdentifier": "com.example.demo.widget",
            "CFBundleExecutable": "Widget",
            "CFBundlePackageType": "XPC!",
        ]
        let extensionInfoData = try PropertyListSerialization.data(
            fromPropertyList: extensionInfo, format: .xml, options: 0)
        try writer.addFile(
            path: "Payload/Demo.app/PlugIns/Widget.appex/Info.plist",
            data: extensionInfoData)
        try writer.addFile(
            path: "Payload/Demo.app/PlugIns/Widget.appex/Widget",
            data: Data("not a Mach-O".utf8))

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("compatibility-findings-\(UUID().uuidString).ipa")
        try writer.serialized().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let report = try IPAInspectionService().inspect(url)
        XCTAssertFalse(report.compatibilityFindings.isEmpty)
        for finding in report.compatibilityFindings {
            XCTAssertFalse(finding.component.isEmpty, finding.id)
            XCTAssertFalse(finding.evidence.isEmpty, finding.id)
            XCTAssertFalse(finding.recommendation.isEmpty, finding.id)
        }
        let extensionProfileFinding = try XCTUnwrap(
            report.compatibilityFindings.first { $0.id == "extension-profile-missing-com.example.demo.widget" })
        XCTAssertTrue(extensionProfileFinding.component.contains("Widget.appex"))
        XCTAssertTrue(extensionProfileFinding.evidence.contains("embedded.mobileprovision"))
        XCTAssertEqual(extensionProfileFinding.severity, .warning)
    }

    func testInspectorInventoriesFrameworkDylibAndEmbeddedExtension() throws {
        var writer = ZipArchiveWriter()
        try writer.addFile(
            path: "Payload/Demo.app/Info.plist",
            data: Data(infoPlist().utf8))
        let extensionInfo = try PropertyListSerialization.data(
            fromPropertyList: [
                "CFBundleIdentifier": "com.example.demo.widget",
                "CFBundleExecutable": "Widget",
                "CFBundlePackageType": "XPC!",
            ], format: .xml, options: 0)
        let frameworkInfo = try PropertyListSerialization.data(
            fromPropertyList: [
                "CFBundleIdentifier": "com.example.demo.framework",
                "CFBundleExecutable": "Example",
                "CFBundlePackageType": "FMWK",
            ], format: .xml, options: 0)
        try writer.addFile(
            path: "Payload/Demo.app/PlugIns/Widget.appex/Info.plist",
            data: extensionInfo)
        try writer.addFile(
            path: "Payload/Demo.app/PlugIns/Widget.appex/Widget",
            data: Self.minimalMachO())
        try writer.addFile(
            path: "Payload/Demo.app/Frameworks/Example.framework/Info.plist",
            data: frameworkInfo)
        try writer.addFile(
            path: "Payload/Demo.app/Frameworks/Example.framework/Example",
            data: Self.minimalMachO())
        try writer.addFile(
            path: "Payload/Demo.app/Frameworks/libExample.dylib",
            data: Self.minimalMachO())

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("nested-inventory-\(UUID().uuidString).ipa")
        try writer.serialized().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let info = try IPAInspector().inspect(contentsOf: url)
        XCTAssertEqual(info.extensions.map(\.bundleIdentifier), ["com.example.demo.widget"])
        let report = try IPAInspectionService().inspect(url)
        XCTAssertTrue(report.frameworkInventory.contains(
            "Payload/Demo.app/Frameworks/Example.framework"))
        XCTAssertTrue(report.dynamicLibraryInventory.contains(
            "Payload/Demo.app/Frameworks/libExample.dylib"))
        XCTAssertTrue(report.codeSignatureImages.contains {
            $0.imagePath == "Payload/Demo.app/PlugIns/Widget.appex/Widget"
                && $0.structureDetected == false
        })
    }

    func testSignatureInspectionReportsMalformedAndLimitOmittedNestedImages() throws {
        var writer = ZipArchiveWriter()
        try writer.addFile(
            path: "Payload/Demo.app/Info.plist",
            data: Data(infoPlist().utf8))
        try writer.addFile(path: "Payload/Demo.app/Demo", data: Self.minimalMachO())
        let brokenFrameworkInfo = try PropertyListSerialization.data(
            fromPropertyList: [
                "CFBundleIdentifier": "com.example.demo.broken",
                "CFBundleExecutable": "Broken",
                "CFBundlePackageType": "FMWK",
            ], format: .xml, options: 0)
        try writer.addFile(
            path: "Payload/Demo.app/Frameworks/Broken.framework/Info.plist",
            data: brokenFrameworkInfo)
        try writer.addFile(
            path: "Payload/Demo.app/Frameworks/Broken.framework/Broken",
            data: Data([0xCF, 0xFA, 0xED, 0xFE]))
        try writer.addFile(
            path: "Payload/Demo.app/Frameworks/libLarge.dylib",
            data: Data(repeating: 0x41, count: 96))
        try writer.addFile(
            path: "Payload/Demo.app/Frameworks/libOther.dylib",
            data: Data(repeating: 0x42, count: 64))

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("partial-signature-inspection-\(UUID().uuidString).ipa")
        try writer.serialized().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let limits = CodeSignatureInspectionLimits(
            maximumImageBytes: 32,
            maximumCandidateImages: 2,
            maximumAggregateImageBytes: 48,
            maximumSlicesPerImage: 4,
            maximumAdditionalDirectoryHashBytes: 1_024)
        let batch = try CodeSignatureInspectionService().inspect(url, limits: limits)
        XCTAssertTrue(batch.limitations.contains { $0.contains("omitted candidates are listed") })
        XCTAssertTrue(batch.images.contains {
            $0.diagnostic.contains("Partial inspection") && $0.diagnostic.contains("image-count limit")
        })
        XCTAssertTrue(batch.images.contains {
            $0.diagnostic.contains("per-image inspection limit")
        })
        XCTAssertTrue(batch.images.contains {
            $0.imagePath == "Payload/Demo.app/Frameworks/Broken.framework/Broken"
                && $0.diagnostic.localizedCaseInsensitiveContains("signature")
        })
    }

    func testInspectGeneratedBundle() throws {
        var writer = ZipArchiveWriter()
        try writer.addFile(path: "Payload/", data: Data())
        try writer.addFile(
            path: "Payload/Demo.app/Info.plist",
            data: Data(infoPlist().utf8))
        try writer.addFile(
            path: "Payload/Demo.app/Demo",
            data: Data([0xCF, 0xFA, 0xED, 0xFE]))  // truncated but valid magic
        try writer.addFile(
            path: "Payload/Demo.app/embedded.mobileprovision",
            data: Data("<plist></plist>".utf8))

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("demo-\(UUID().uuidString).ipa")
        try writer.serialized().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let info = try IPAInspector().inspect(contentsOf: url)
        XCTAssertEqual(info.bundleIdentifier, "com.example.demo")
        XCTAssertEqual(info.versionString, "2.1.0")
        XCTAssertEqual(info.displayName, "Demo App")
        XCTAssertEqual(info.executableName, "Demo")
        XCTAssertEqual(info.urlSchemes, ["demoapp"])
        XCTAssertTrue(info.hasEmbeddedProfile)
        XCTAssertTrue(info.extensions.isEmpty)
    }

    func testInspectRejectsMalformedExtensionInsteadOfSilentlyOmittingIt() throws {
        var writer = ZipArchiveWriter()
        try writer.addFile(
            path: "Payload/Demo.app/Info.plist",
            data: Data(infoPlist().utf8))
        try writer.addFile(
            path: "Payload/Demo.app/PlugIns/Widget.appex/Info.plist",
            data: Data("not a plist".utf8))
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("malformed-extension-\(UUID().uuidString).ipa")
        try writer.serialized().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        XCTAssertThrowsError(try IPAInspector().inspect(contentsOf: url)) { error in
            guard case IPAInspector.InspectError.malformedExtensionInfoPlist = error else {
                return XCTFail("expected malformed extension metadata to fail, got \(error)")
            }
        }
    }

    func testInspectRejectsMissingBundleIdentifier() throws {
        var writer = ZipArchiveWriter()
        try writer.addFile(
            path: "Payload/Broken.app/Info.plist",
            data: Data("<plist><dict></dict></plist>".utf8))
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("broken-\(UUID().uuidString).ipa")
        try writer.serialized().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        XCTAssertThrowsError(try IPAInspector().inspect(contentsOf: url))
    }

    // MARK: - Helpers

    private static func minimalMachO() -> Data {
        var data = Data([0xCF, 0xFA, 0xED, 0xFE])
        data.appendUInt32(0x0100000C) // arm64
        data.appendUInt32(0)
        data.appendUInt32(2) // MH_EXECUTE
        data.appendUInt32(1)
        data.appendUInt32(16)
        data.appendUInt32(0)
        data.appendUInt32(0)
        data.appendUInt32(0x1D) // LC_CODE_SIGNATURE
        data.appendUInt32(16)
        data.appendUInt32(48)
        data.appendUInt32(0) // zero-sized, intentionally missing signature blob
        return data
    }

    /// A 64-bit `MH_EXECUTE` image with `MH_PIE` and
    /// `MH_ALLOW_STACK_EXECUTION` set, plus an `LC_SYMTAB` whose string table
    /// references the stack-canary and Objective-C release runtime symbols.
    private static func hardenedMachO() -> Data {
        let stackCanaryName = [UInt8]("___stack_chk_fail".utf8)
        let objcReleaseName = [UInt8]("_objc_release".utf8)
        let stringTable =
            [0] + stackCanaryName + [0] + objcReleaseName + [0]
        let headerSize = 32
        let commandSize = 24
        let symbolCount = 2
        let symbolOffset = headerSize + commandSize
        let stringOffset = symbolOffset + symbolCount * 16

        var data = Data([0xCF, 0xFA, 0xED, 0xFE])
        data.appendUInt32(0x0100_000C) // arm64
        data.appendUInt32(0)
        data.appendUInt32(2) // MH_EXECUTE
        data.appendUInt32(1) // ncmds: LC_SYMTAB only
        data.appendUInt32(UInt32(commandSize))
        data.appendUInt32(0x0022_0000) // MH_PIE | MH_ALLOW_STACK_EXECUTION
        data.appendUInt32(0) // reserved

        data.appendUInt32(0x2) // LC_SYMTAB
        data.appendUInt32(UInt32(commandSize))
        data.appendUInt32(UInt32(symbolOffset))
        data.appendUInt32(UInt32(symbolCount))
        data.appendUInt32(UInt32(stringOffset))
        data.appendUInt32(UInt32(stringTable.count))

        // Two 64-bit nlist entries; the reader uses only `n_strx`.
        data.appendUInt32(1)
        data.append(Data(repeating: 0, count: 12))
        data.appendUInt32(UInt32(1 + stackCanaryName.count + 1))
        data.append(Data(repeating: 0, count: 12))
        data.append(Data(stringTable))
        return data
    }

    private func infoPlist() -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>CFBundleIdentifier</key><string>com.example.demo</string>
            <key>CFBundleName</key><string>Demo App</string>
            <key>CFBundleDisplayName</key><string>Demo App</string>
            <key>CFBundleShortVersionString</key><string>2.1.0</string>
            <key>CFBundleExecutable</key><string>Demo</string>
            <key>CFBundleURLTypes</key>
            <array>
                <dict>
                    <key>CFBundleURLSchemes</key>
                    <array><string>demoapp</string></array>
                </dict>
            </array>
        </dict>
        </plist>
        """
    }
}
