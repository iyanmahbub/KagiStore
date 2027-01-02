//
//  SigningTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class SigningTests: XCTestCase {
    // MARK: - DER

    func testDERBuilderReaderRoundTrip() throws {
        var builder = DERBuilder()
        let octetContent = Data([0xDE, 0xAD, 0xBE, 0xEF])
        builder.appendTLV(tag: 0x04, content: octetContent)  // OCTET STRING
        builder.appendOID("1.2.840.113549.1.7.1")  // data content type
        builder.appendInteger(UInt64(42))
        let wrapped = DERBuilder.wrapped(tag: 0x30, content: builder.data)

        var reader = DERReader(data: wrapped)
        let sequence = try XCTUnwrap(reader.next())
        XCTAssertTrue(sequence.isSequence)

        var nested = reader.nested(sequence)
        let octet = try XCTUnwrap(nested.next())
        XCTAssertTrue(octet.isOctetString)
        XCTAssertEqual(octet.content(in: wrapped), octetContent)

        let oid = try XCTUnwrap(nested.next())
        XCTAssertTrue(oid.isOID)
        XCTAssertEqual(DERReader.oidString(oid, in: wrapped), "1.2.840.113549.1.7.1")

        let integer = try XCTUnwrap(nested.next())
        XCTAssertTrue(integer.isInteger)
        XCTAssertNil(try nested.next(), "exactly three elements")

        // `all()` walks the whole document without hanging.
        var full = DERReader(data: wrapped)
        let all = try full.all()
        XCTAssertEqual(all.count, 1, "top level holds one sequence")
    }

    func testDERRejectsTruncation() {
        let truncated = Data([0x30, 0x82, 0x01, 0x00, 0x02])  // claims 256 bytes
        var reader = DERReader(data: truncated)
        XCTAssertThrowsError(try reader.next())
    }

    func testCodeSignatureStructuresUseNetworkByteOrderAndCMSBlobWrapper() throws {
        func bigEndianUInt32(_ data: Data, at offset: Int) -> UInt32 {
            UInt32(data[offset]) << 24
                | UInt32(data[offset + 1]) << 16
                | UInt32(data[offset + 2]) << 8
                | UInt32(data[offset + 3])
        }

        let codeDirectory = CodeSignatureBuilder.codeDirectory(
            .init(
                identifier: "com.example.app", teamIdentifier: "TEAM123", flags: 0,
                codeLimit: 4, pageHashes: [Data(repeating: 0xA5, count: 32)],
                specialHashes: [:]))
        let requirements = CodeSignatureBuilder.requirementsBlob(identifier: "com.example.app")
        let cms = Data([0x30, 0x00])
        let signature = CodeSignatureBuilder.embed(
            codeDirectory: codeDirectory,
            requirements: requirements,
            entitlements: nil,
            cms: cms)

        XCTAssertEqual(Array(codeDirectory.prefix(4)), [0xFA, 0xDE, 0x0C, 0x02])
        XCTAssertEqual(bigEndianUInt32(codeDirectory, at: 8), CodeSignatureBuilder.codeDirectoryVersion)
        XCTAssertEqual(bigEndianUInt32(codeDirectory, at: 32), 4)
        XCTAssertEqual(Array(requirements.prefix(4)), [0xFA, 0xDE, 0x0C, 0x01])
        XCTAssertEqual(Array(signature.prefix(4)), [0xFA, 0xDE, 0x0C, 0xC0])
        XCTAssertEqual(bigEndianUInt32(signature, at: 4), UInt32(signature.count))

        let memberCount = Int(bigEndianUInt32(signature, at: 8))
        var cmsWrapper: Data?
        for index in 0..<memberCount {
            let row = 12 + index * 8
            let slot = Int(bigEndianUInt32(signature, at: row))
            let memberOffset = Int(bigEndianUInt32(signature, at: row + 4))
            if slot == CodeSignatureBuilder.slotSignature {
                cmsWrapper = Data(signature[memberOffset...])
            }
        }
        let wrapper = try XCTUnwrap(cmsWrapper)
        XCTAssertEqual(Array(wrapper.prefix(4)), [0xFA, 0xDE, 0x0B, 0x01])
        XCTAssertEqual(bigEndianUInt32(wrapper, at: 4), 10)
        XCTAssertEqual(Data(wrapper[8..<10]), cms)
        XCTAssertEqual(
            CodeSignatureBuilder.embeddedSize(
                codeDirectory: codeDirectory.count,
                requirements: requirements.count,
                entitlements: nil,
                cms: cms.count),
            signature.count)
    }

    // MARK: - Signing preflight regressions

    func testStructuralVerifierRejectsMissingOrMismatchedExtensionProfiles() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("extension-profile-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let mainInfo = Data(
            """
            <?xml version="1.0" encoding="UTF-8"?>
            <plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.example.app</string></dict></plist>
            """.utf8)
        let extensionInfo = Data(
            """
            <?xml version="1.0" encoding="UTF-8"?>
            <plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.example.app.widget</string></dict></plist>
            """.utf8)
        let mainProfileData = Data("main-profile".utf8)
        let selectedProfiles = [
            "com.example.app": mainProfileData,
            "com.example.app.widget": Data("selected-extension-profile".utf8),
        ]

        let profileCases: [Data?] = [nil, Data("wrong-extension-profile".utf8)]
        for embeddedExtensionProfile in profileCases {
            var writer = ZipArchiveWriter()
            try writer.addFile(path: "Payload/Demo.app/Info.plist", data: mainInfo)
            try writer.addFile(
                path: "Payload/Demo.app/embedded.mobileprovision",
                data: mainProfileData)
            try writer.addFile(
                path: "Payload/Demo.app/PlugIns/Widget.appex/Info.plist",
                data: extensionInfo)
            if let embeddedExtensionProfile {
                try writer.addFile(
                    path: "Payload/Demo.app/PlugIns/Widget.appex/embedded.mobileprovision",
                    data: embeddedExtensionProfile)
            }
            let output = directory.appendingPathComponent("staged-\(UUID().uuidString).ipa")
            try writer.write(to: output)
            XCTAssertThrowsError(
                try StructuralVerifier.verify(
                    outputURL: output,
                    expectedIdentifier: "com.example.app",
                    expectedImageCount: 0,
                    expectedNestedBundleIdentifiers: ["com.example.app.widget"],
                    expectedEmbeddedProfiles: selectedProfiles))
        }
    }

    func testBundleIdentifierPolicyRejectsMalformedAndWildcardIdentifiers() {
        XCTAssertTrue(BundleIdentifierPolicy.isValid("com.example.app"))
        XCTAssertTrue(BundleIdentifierPolicy.isValid("org.example-2.widget"))
        XCTAssertFalse(BundleIdentifierPolicy.isValid("com..example"))
        XCTAssertFalse(BundleIdentifierPolicy.isValid("com.example.*"))
        XCTAssertFalse(BundleIdentifierPolicy.isValid("single"))
        XCTAssertFalse(BundleIdentifierPolicy.isValid("com.example.app/child"))
    }

    func testCodeDirectoryIdentifiersFollowNestedBundleMetadata() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("code-directory-identity-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        func info(identifier: String, executable: String) throws -> Data {
            try PropertyListSerialization.data(
                fromPropertyList: [
                    "CFBundleIdentifier": identifier,
                    "CFBundleExecutable": executable,
                ],
                format: .xml, options: 0)
        }
        var writer = ZipArchiveWriter()
        try writer.addFile(
            path: "Payload/Demo.app/Info.plist",
            data: try info(identifier: "com.example.app", executable: "Demo"))
        try writer.addFile(
            path: "Payload/Demo.app/Frameworks/Kit.framework/Info.plist",
            data: try info(identifier: "com.example.app.kit", executable: "Kit"))
        try writer.addFile(
            path: "Payload/Demo.app/PlugIns/Widget.appex/Info.plist",
            data: try info(identifier: "com.example.app.widget", executable: "Widget"))
        let archiveURL = directory.appendingPathComponent("identity.ipa")
        try writer.write(to: archiveURL)
        let archive = try ZipArchiveReader(contentsOf: archiveURL)

        XCTAssertEqual(
            try SignatureVerifier.expectedCodeDirectoryIdentifier(
                for: "Payload/Demo.app/Demo", archive: archive),
            "com.example.app")
        XCTAssertEqual(
            try SignatureVerifier.expectedCodeDirectoryIdentifier(
                for: "Payload/Demo.app/Frameworks/Kit.framework/Kit", archive: archive),
            "com.example.app.kit")
        XCTAssertEqual(
            try SignatureVerifier.expectedCodeDirectoryIdentifier(
                for: "Payload/Demo.app/PlugIns/Widget.appex/Widget", archive: archive),
            "com.example.app.widget")
    }

    func testNestedAppDiscoveryIncludesWatchAppClipAndExtensions() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("nested-app-discovery-\(UUID().uuidString).app", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let expected = [
            "Watch/Demo Watch.app",
            "AppClips/Demo Clip.app",
            "PlugIns/Share.appex",
        ]
        for relativePath in expected {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent(relativePath, isDirectory: true),
                withIntermediateDirectories: true)
        }

        let found = try BundleSigningSupport.nestedAppBundles(in: root)
            .map { String($0.path.dropFirst(root.path.count + 1)) }
        XCTAssertEqual(found, expected.sorted())
    }

    func testNestedAppBundleRequiresDeclaredExecutable() throws {
        let app = FileManager.default.temporaryDirectory
            .appendingPathComponent("missing-nested-executable-\(UUID().uuidString).app", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: app) }
        try Data(
            """
            <?xml version="1.0" encoding="UTF-8"?>
            <plist version="1.0"><dict>
              <key>CFBundleIdentifier</key><string>com.example.missing</string>
              <key>CFBundleExecutable</key><string>MissingBinary</string>
            </dict></plist>
            """.utf8
        ).write(to: app.appendingPathComponent("Info.plist"))

        XCTAssertThrowsError(
            try BundleSigningSupport.validateCodeBundleMetadata(
                in: app, signedIdentifier: "com.example.missing")
        ) { error in
            XCTAssertTrue(error.localizedDescription.contains("executable"))
        }
    }

    func testNestedCodeMetadataRejectsDuplicatesAndMalformedBundleIDs() throws {
        let app = FileManager.default.temporaryDirectory
            .appendingPathComponent("nested-code-metadata-\(UUID().uuidString).app", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: app) }

        func writeInfo(_ path: String, identifier: String, executable: String) throws {
            let url = app.appendingPathComponent(path, isDirectory: true)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(
                fromPropertyList: [
                    "CFBundleIdentifier": identifier,
                    "CFBundleExecutable": executable,
                ],
                format: .xml, options: 0)
            try data.write(to: url)
            try Data([0xCF, 0xFA, 0xED, 0xFE]).write(
                to: url.deletingLastPathComponent().appendingPathComponent(executable))
        }

        try writeInfo("Info.plist", identifier: "com.example.app", executable: "Demo")
        try writeInfo(
            "Watch/Demo Watch.app/Info.plist",
            identifier: "com.example.app.watch", executable: "WatchApp")
        try writeInfo(
            "Frameworks/Kit.framework/Info.plist",
            identifier: "com.example.app.watch", executable: "Kit")
        XCTAssertThrowsError(
            try BundleSigningSupport.validateCodeBundleMetadata(
                in: app, signedIdentifier: "com.example.app"),
            "duplicate IDs across Watch and frameworks must be refused")

        try FileManager.default.removeItem(at: app.appendingPathComponent("Frameworks"))
        try writeInfo(
            "Watch/Demo Watch.app/Info.plist",
            identifier: "com..invalid", executable: "WatchApp")
        XCTAssertThrowsError(
            try BundleSigningSupport.validateCodeBundleMetadata(
                in: app, signedIdentifier: "com.example.app"),
            "malformed nested bundle IDs must be refused")
    }

    func testNestedBundleDiscoveryRejectsMalformedAndDuplicateIdentifiers() throws {
        let appDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("extension-scan-\(UUID().uuidString).app", isDirectory: true)
        let plugins = appDirectory.appendingPathComponent("PlugIns", isDirectory: true)
        try FileManager.default.createDirectory(at: plugins, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: appDirectory) }

        func writeExtension(_ name: String, identifier: String?) throws {
            let directory = plugins.appendingPathComponent("\(name).appex", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let identifierEntry =
                identifier.map {
                    "<key>CFBundleIdentifier</key><string>\($0)</string>"
                } ?? ""
            try Data(
                """
                <?xml version="1.0" encoding="UTF-8"?>
                <plist version="1.0"><dict>\(identifierEntry)</dict></plist>
                """.utf8
            ).write(to: directory.appendingPathComponent("Info.plist"))
        }

        try writeExtension("Widget", identifier: "com.example.app.widget")
        XCTAssertEqual(
            try BundleSigningSupport.nestedAppBundleIdentifiers(in: appDirectory),
            ["com.example.app.widget"])

        try writeExtension("Share", identifier: "com.example.app.widget")
        XCTAssertThrowsError(
            try BundleSigningSupport.nestedAppBundleIdentifiers(in: appDirectory),
            "duplicate nested identifiers must not be silently collapsed")

        try FileManager.default.removeItem(at: plugins.appendingPathComponent("Share.appex"))
        try FileManager.default.removeItem(at: plugins.appendingPathComponent("Widget.appex"))
        try writeExtension("Malformed", identifier: nil)
        XCTAssertThrowsError(
            try BundleSigningSupport.nestedAppBundleIdentifiers(in: appDirectory),
            "missing bundle IDs must fail signing preflight")
    }

    func testStagedVerificationRejectsInspectableButUnauthenticatedProfile() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("untrusted-profile-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let profileData = Self.makeProfileData()
        var writer = ZipArchiveWriter()
        try writer.addFile(
            path: "Payload/Demo.app/Info.plist",
            data: Data(
                """
                <?xml version="1.0" encoding="UTF-8"?>
                <plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.example.app</string></dict></plist>
                """.utf8))
        try writer.addFile(
            path: "Payload/Demo.app/embedded.mobileprovision", data: profileData)
        let output = directory.appendingPathComponent("candidate.ipa")
        try writer.write(to: output)

        XCTAssertThrowsError(
            try StructuralVerifier.verify(
                outputURL: output,
                expectedIdentifier: "com.example.app",
                expectedImageCount: 0,
                expectedEmbeddedProfiles: ["com.example.app": profileData],
                expectedIdentityCertificateDER: Data("fixture-certificate".utf8),
                expectedTeamIdentifier: "TEAM123",
                expectedDeviceUDID: "device-udid-1")
        ) { error in
            XCTAssertEqual(
                error as? StoreError,
                .signingFailed(
                    "Post-sign verification: selected profile for com.example.app has no verified CMS signature and Apple trust chain"))
        }
    }

    func testCodeDirectoryIdentifierOverrideMustMatchBundleMetadata() throws {
        try BundleIdentifierPolicy.validateCodeDirectoryOverride(
            nil, bundleIdentifier: "com.example.app")
        try BundleIdentifierPolicy.validateCodeDirectoryOverride(
            "com.example.app", bundleIdentifier: "com.example.app")

        XCTAssertThrowsError(
            try BundleIdentifierPolicy.validateCodeDirectoryOverride(
                "com.example.other", bundleIdentifier: "com.example.app"))
        XCTAssertThrowsError(
            try BundleIdentifierPolicy.validateCodeDirectoryOverride(
                "com.example.*", bundleIdentifier: "com.example.app"))
    }

    #if canImport(Security)
        func testProductionEnginesFailClosedForInvalidInputsAndCoreDoesNotRetry() async throws {
            let fixtureURL = try TestFixtures.pkcs12URL(in: Bundle(for: Self.self))
            let identity = try PKCS12Identity.importFrom(
                Data(contentsOf: fixtureURL), password: TestFixtures.pkcs12Password)
            defer { try? KeychainPrivateKeyStore.deleteKey(for: identity.certificateDER) }
            let profileData = try PropertyListSerialization.data(
                fromPropertyList: [
                    "Name": "Untrusted test profile",
                    "UUID": "00000000-0000-0000-0000-000000000099",
                    "ExpirationDate": Date().addingTimeInterval(86_400),
                    "Entitlements": [
                        "application-identifier": "TEAM123.com.example.app",
                        "team-identifier": "TEAM123",
                    ],
                ],
                format: .xml,
                options: 0)
            let profile = try ProvisioningProfile.parse(profileData)
            XCTAssertFalse(profile.signatureVerified)
            let request = SigningRequest(
                inputURL: FileManager.default.temporaryDirectory
                    .appendingPathComponent("missing-signing-input.ipa"),
                outputURL: FileManager.default.temporaryDirectory
                    .appendingPathComponent("must-not-publish.ipa"),
                identity: identity,
                profile: profile)
            defer { try? FileManager.default.removeItem(at: request.outputURL) }

            do {
                _ = try await StandardSigner().sign(request)
                XCTFail("Standard must reject invalid signing inputs")
            } catch {
                XCTAssertFalse(FileManager.default.fileExists(atPath: request.outputURL.path))
            }
            do {
                _ = try await NativeSigner().sign(request)
                XCTFail("Native must reject invalid signing inputs")
            } catch {
                XCTAssertFalse(FileManager.default.fileExists(atPath: request.outputURL.path))
            }
            do {
                _ = try await SignerSelector().run(
                    for: request,
                    configuration: SigningConfiguration(selection: .core, allowFallback: true))
                XCTFail("Core must fail closed rather than retrying Standard")
            } catch let failure as SigningRunFailure {
                XCTAssertEqual(failure.attemptedBackends, [.core])
                XCTAssertEqual(failure.executedBackend, .native)
                XCTAssertEqual(failure.failures.count, 1)
                XCTAssertTrue(failure.failures[0].contains("Native failed:"))
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: request.outputURL.path))
        }

        func testProductionImageSignerBuildsVerifiableMachOCodeSignature() throws {
            let fixtureURL = try TestFixtures.pkcs12URL(in: Bundle(for: Self.self))
            let identity = try PKCS12Identity.importFrom(
                Data(contentsOf: fixtureURL), password: TestFixtures.pkcs12Password)
            defer { try? KeychainPrivateKeyStore.deleteKey(for: identity.certificateDER) }

            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("production-image-signing-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let appDirectory = directory.appendingPathComponent("Payload/Demo.app", isDirectory: true)
            try FileManager.default.createDirectory(at: appDirectory, withIntermediateDirectories: true)
            let executableURL = appDirectory.appendingPathComponent("Demo")
            let originalImage = Self.makeMachOWithCodeBytes()
            try originalImage.write(to: executableURL)

            let info: [String: Any] = [
                "CFBundleIdentifier": "com.example.app",
                "CFBundleExecutable": "Demo",
            ]
            let infoData = try PropertyListSerialization.data(
                fromPropertyList: info, format: .xml, options: 0)
            let entitlements: [String: Any] = [
                "application-identifier": "TEAM123.com.example.app",
                "team-identifier": "TEAM123",
            ]
            let inputURL = directory.appendingPathComponent("source.ipa")
            var sourceWriter = ZipArchiveWriter()
            try sourceWriter.addFile(path: "Payload/Demo.app/Info.plist", data: infoData)
            try sourceWriter.addFile(path: "Payload/Demo.app/Demo", data: originalImage)
            try sourceWriter.write(to: inputURL)
            let originalInput = try Data(contentsOf: inputURL)
            let context = BundleSigningSupport.ImageContext(
                identifier: "com.example.app",
                entitlements: try EntitlementsPolicy.encode(entitlements),
                derEntitlements: try EntitlementsPolicy.encodeDER(entitlements),
                infoPlist: infoData,
                resourcesHash: nil,
                taskUnrestricted: false,
                isMainBinary: true)
            let request = SigningRequest(
                inputURL: inputURL,
                outputURL: directory.appendingPathComponent("result.ipa"),
                identity: identity,
                profile: try ProvisioningProfile.parse(Self.makeProfileData()))

            // Exercise the same production image writer used by all three
            // signing paths; the input image and request remain unmodified.
            try BundleSigningSupport.signImage(
                at: executableURL, context: context, request: request)
            let signedImage = try Data(contentsOf: executableURL)
            let parsedImage = try MachOImage(data: signedImage)
            XCTAssertGreaterThan(parsedImage.signatureDataSize ?? 0, 0)
            XCTAssertEqual(try Data(contentsOf: inputURL), originalInput)

            var writer = ZipArchiveWriter()
            try writer.addFile(path: "Payload/Demo.app/Info.plist", data: infoData)
            try writer.addFile(path: "Payload/Demo.app/Demo", data: signedImage)
            let packageURL = directory.appendingPathComponent("generated.ipa")
            try writer.write(to: packageURL)

            let report = try SignatureVerifier.inspect(packageURL: packageURL)
            let imageReport = try XCTUnwrap(report.images.first)
            XCTAssertEqual(imageReport.codeDirectoryIdentifier, "com.example.app")
            XCTAssertEqual(imageReport.pageHashesVerified, true)
            XCTAssertEqual(imageReport.specialSlotsVerified, true)
            XCTAssertEqual(imageReport.cmsSignatureVerified, true)
            XCTAssertEqual(imageReport.cmsToCodeDirectoryBindingVerified, true)

            var tampered = signedImage
            // Flip an ARM64 instruction byte in the signed content region;
            // leave the header and LC_CODE_SIGNATURE command untouched.
            tampered[48] ^= 0x01
            var tamperedWriter = ZipArchiveWriter()
            try tamperedWriter.addFile(path: "Payload/Demo.app/Info.plist", data: infoData)
            try tamperedWriter.addFile(path: "Payload/Demo.app/Demo", data: tampered)
            let tamperedURL = directory.appendingPathComponent("tampered.ipa")
            try tamperedWriter.write(to: tamperedURL)
            let tamperedReport = try XCTUnwrap(
                SignatureVerifier.inspect(packageURL: tamperedURL).images.first)
            XCTAssertTrue(tamperedReport.diagnostic.contains("does not match its recorded hash"))
        }

        func testDetachedCodeSignatureCMSVerifiesAgainstSelectedIdentity() throws {
            let fixtureURL = try TestFixtures.pkcs12URL(in: Bundle(for: Self.self))
            let identity = try PKCS12Identity.importFrom(
                Data(contentsOf: fixtureURL), password: TestFixtures.pkcs12Password)
            defer { try? KeychainPrivateKeyStore.deleteKey(for: identity.certificateDER) }

            let codeDirectory = Data("test CodeDirectory bytes".utf8)
            let cms = try CMSSigner.sign(content: codeDirectory, identity: identity)
            XCTAssertNoThrow(
                try SignatureVerifier.verifyDetachedCodeSignatureCMS(
                    cms, codeDirectory: codeDirectory,
                    expectedCertificateDER: identity.certificateDER,
                    path: "Payload/Demo.app/Demo"))

            var changedCMS = cms
            changedCMS[changedCMS.count - 1] ^= 0x01
            XCTAssertThrowsError(
                try SignatureVerifier.verifyDetachedCodeSignatureCMS(
                    changedCMS, codeDirectory: codeDirectory,
                    expectedCertificateDER: identity.certificateDER,
                    path: "Payload/Demo.app/Demo"))

            XCTAssertThrowsError(
                try SignatureVerifier.verifyDetachedCodeSignatureCMS(
                    cms, codeDirectory: codeDirectory,
                    expectedCertificateDER: Data("different certificate".utf8),
                    path: "Payload/Demo.app/Demo"))
            XCTAssertThrowsError(
                try SignatureVerifier.verifyDetachedCodeSignatureCMS(
                    Data([0x30, 0x82, 0xFF]),
                    codeDirectory: codeDirectory,
                    expectedCertificateDER: identity.certificateDER,
                    path: "Payload/Demo.app/Demo"))
        }
    #endif

    func testSigningOutputReplacesDestinationOnlyAtCommit() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("signing-output-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("result.ipa")
        let staged = SigningOutput.stagingURL(for: destination)
        try Data("previous-valid-output".utf8).write(to: destination)
        try Data("verified-new-output".utf8).write(to: staged)

        XCTAssertEqual(try Data(contentsOf: destination), Data("previous-valid-output".utf8))
        try SigningOutput.commit(staged, to: destination)
        XCTAssertEqual(try Data(contentsOf: destination), Data("verified-new-output".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.path))
    }

    func testStagedOutputPreservesDestinationAcrossVerificationAndReplacementFailures() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("signing-transaction-failures-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("result.ipa")
        let priorBytes = Data("known-good-destination".utf8)

        for boundary in ["verification", "replacement"] {
            try priorBytes.write(to: destination)
            do {
                try await SigningOutput.stageAndCommit(to: destination) { staged in
                    try Data("candidate-output".utf8).write(to: staged)
                    if boundary == "verification" {
                        throw StoreError.signingFailed("injected verification failure")
                    }
                } replace: { staged, destination in
                    XCTAssertTrue(FileManager.default.fileExists(atPath: staged.path))
                    let afterFailure = try Data(contentsOf: destination)
                    XCTAssertEqual(afterFailure, priorBytes)
                    throw StoreError.signingFailed("injected replacement failure")
                }
                XCTFail("expected injected \(boundary) failure")
            } catch let error as StoreError {
                let expectedMessage =
                    boundary == "verification"
                    ? "injected verification failure"
                    : "injected replacement failure"
                XCTAssertEqual(error, .signingFailed(expectedMessage))
            }
            XCTAssertEqual(try Data(contentsOf: destination), priorBytes)
            // `contentsOfDirectory(atPath:)` throws, and an assertion's boolean
            // autoclosure cannot, so the listing happens first.
            let leftovers = try FileManager.default.contentsOfDirectory(
                atPath: directory.path)
            XCTAssertFalse(
                leftovers.contains(where: { $0.hasPrefix(".kagistore-signed-") }),
                "failed staged output should be cleaned up")
        }
    }

    func testStagingCleanupFailurePreservesAndIdentifiesRecoveryArtifact() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("signing-cleanup-recovery-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("result.ipa")
        let priorBytes = Data("known-good-destination".utf8)
        try priorBytes.write(to: destination)
        var stagedURL: URL?

        do {
            try await SigningOutput.stageAndCommit(
                to: destination,
                produceAndVerify: { staged in
                    stagedURL = staged
                    try Data("recoverable-candidate".utf8).write(to: staged)
                    throw StoreError.signingFailed("verification stopped")
                },
                removeStaged: { _ in
                    throw StoreError.signingFailed("simulated cleanup failure")
                })
            XCTFail("cleanup failure must be surfaced")
        } catch let error as SigningOutput.TransactionError {
            XCTAssertEqual(error.recoveryArtifactURL, stagedURL)
            XCTAssertTrue(error.localizedDescription.contains("Recoverable staged artifact remains"))
        }
        let recoveryURL = try XCTUnwrap(stagedURL)
        XCTAssertEqual(try Data(contentsOf: destination), priorBytes)
        XCTAssertEqual(try Data(contentsOf: recoveryURL), Data("recoverable-candidate".utf8))
    }

    func testCancellationBeforeReplacementPreservesDestinationAndCleansStage() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("signing-cancellation-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("result.ipa")
        let priorBytes = Data("known-good-destination".utf8)
        try priorBytes.write(to: destination)
        let gate = SigningAsyncGate()

        let task = Task<Void, Error> {
            try await SigningOutput.stageAndCommit(to: destination) { staged in
                try Data("candidate-output".utf8).write(to: staged)
                await gate.pause()
            }
        }
        await gate.waitUntilPaused()
        task.cancel()
        await gate.openGate()
        do {
            try await task.value
            XCTFail("cancellation must prevent the destination replacement")
        } catch is CancellationError {
            // Expected: cancellation is observed after staging and before commit.
        }
        XCTAssertEqual(try Data(contentsOf: destination), priorBytes)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertFalse(
            leftovers.contains(where: { $0.hasPrefix(".kagistore-signed-") }))
    }

    func testStagedOutputSurfacesCleanupFailureWithoutReplacingDestination() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("signing-cleanup-failure-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("result.ipa")
        let priorBytes = Data("known-good-destination".utf8)
        try priorBytes.write(to: destination)

        do {
            try await SigningOutput.stageAndCommit(to: destination) { staged in
                try Data("candidate-output".utf8).write(to: staged)
                throw StoreError.signingFailed("injected verification failure")
            } removeStaged: { _ in
                throw StoreError.signingFailed("injected cleanup failure")
            }
            XCTFail("expected cleanup error")
        } catch let error as SigningOutput.TransactionError {
            guard case .stagingCleanupFailed = error else {
                return XCTFail("unexpected transaction error: \(error)")
            }
        }
        XCTAssertEqual(try Data(contentsOf: destination), priorBytes)
    }

    func testSigningOutputPreservesPriorDestinationWhenCommitSourceIsMissing() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("signing-output-failure-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("result.ipa")
        let absentStage = directory.appendingPathComponent("missing-stage.ipa")
        let priorBytes = Data("previous-verified-package".utf8)
        try priorBytes.write(to: destination)

        XCTAssertThrowsError(try SigningOutput.commit(absentStage, to: destination))
        XCTAssertEqual(try Data(contentsOf: destination), priorBytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: absentStage.path))
    }

    // MARK: - Provisioning profiles

    func testParseProfileFields() throws {
        let expiry = Date().addingTimeInterval(30 * 86_400)
        let data = Self.makeProfileData(
            applicationIdentifier: "TEAM123.com.example.app",
            expiration: expiry)
        let profile = try ProvisioningProfile.parse(data)

        XCTAssertEqual(profile.name, "Test Profile")
        XCTAssertEqual(profile.uuid, "00000000-0000-0000-0000-000000000001")
        XCTAssertEqual(profile.teamIdentifiers, ["TEAM123"])
        XCTAssertEqual(profile.applicationIdentifier, "TEAM123.com.example.app")
        XCTAssertEqual(profile.entitlements["get-task-allow"] as? Bool, true)
        XCTAssertEqual(profile.provisionedDevices, ["device1"])
        XCTAssertFalse(profile.provisionsAllDevices)
        XCTAssertFalse(
            profile.signatureVerified,
            "a plain plist is inspectable but cannot authorize signing")
        XCTAssertFalse(profile.isValid())
        XCTAssertEqual(profile.covers(bundleIdentifier: "com.example.app"), true)
        XCTAssertEqual(profile.covers(bundleIdentifier: "com.other.app"), false)
        XCTAssertEqual(profile.rawData, data, "raw bytes survive for re-embedding")
        XCTAssertGreaterThan(profile.daysRemaining(), 25)
    }

    func testProvisioningProfileKeepsApplicationPrefixSeparateFromTeamIdentifier() throws {
        let profile = try ProvisioningProfile.parse(
            Self.makeProfileData(
                applicationIdentifier: "OLDP123456.com.example.*",
                applicationIdentifierPrefixes: ["TEAM123456", "OLDP123456"]))

        XCTAssertEqual(profile.teamIdentifiers, ["TEAM123"])
        XCTAssertEqual(profile.applicationIdentifierPrefixes, ["TEAM123456", "OLDP123456"])
        XCTAssertEqual(profile.applicationIdentifierPrefix, "OLDP123456")
        XCTAssertTrue(profile.covers(bundleIdentifier: "com.example.widget"))
        XCTAssertFalse(profile.covers(bundleIdentifier: "com.other.widget"))
    }

    func testProvisioningProfileDerivesPrefixFromApplicationIDWhenRootFieldIsAbsent() throws {
        let profile = try ProvisioningProfile.parse(
            Self.makeProfileData(applicationIdentifier: "OLDP123456.com.example.app"))

        XCTAssertTrue(profile.applicationIdentifierPrefixes.isEmpty)
        XCTAssertEqual(profile.applicationIdentifierPrefix, "OLDP123456")
        XCTAssertEqual(profile.teamIdentifiers, ["TEAM123"])
        XCTAssertNotEqual(profile.applicationIdentifierPrefix, profile.teamIdentifiers.first)
    }

    func testProvisioningProfileRejectsAnInconsistentApplicationPrefix() {
        XCTAssertThrowsError(
            try ProvisioningProfile.parse(
                Self.makeProfileData(
                    applicationIdentifier: "OLDP123456.com.example.app",
                    applicationIdentifierPrefixes: ["TEAM123456"]))
        ) { error in
            guard case ProvisioningProfile.ProfileError.notAProfile = error else {
                return XCTFail("expected inconsistent prefix to be rejected, got \(error)")
            }
        }
    }

    func testWildcardProfileCoversEveryBundle() throws {
        let profile = try ProvisioningProfile.parse(
            Self.makeProfileData(
                applicationIdentifier: "TEAM123.*"))
        XCTAssertTrue(profile.covers(bundleIdentifier: "anything.at.all"))
        XCTAssertEqual(profile.applicationSeed, "TEAM123")
    }

    func testExpiredProfileIsInvalid() throws {
        let profile = try ProvisioningProfile.parse(
            Self.makeProfileData(
                expiration: Date().addingTimeInterval(-3600)))
        XCTAssertFalse(profile.isValid())
        XCTAssertEqual(profile.daysRemaining(), -1)
    }

    // MARK: - Entitlements policy

    func testResolveNormalizesApplicationIdentifier() throws {
        let profile = try ProvisioningProfile.parse(
            Self.makeProfileData(
                applicationIdentifier: "TEAM123.com.example.app"))
        let resolved = try EntitlementsPolicy.resolve(
            profile: profile, bundleIdentifier: "com.example.app")

        XCTAssertEqual(
            resolved["application-identifier"] as? String,
            "TEAM123.com.example.app")
        XCTAssertEqual(resolved["get-task-allow"] as? Bool, true)
        XCTAssertEqual(resolved["team-identifier"] as? String, "TEAM123")
    }

    func testResolveWildcardExpandsToExactBundle() throws {
        let profile = try ProvisioningProfile.parse(
            Self.makeProfileData(
                applicationIdentifier: "TEAM123.*"))
        let resolved = try EntitlementsPolicy.resolve(
            profile: profile, bundleIdentifier: "org.anything.app")
        XCTAssertEqual(
            resolved["application-identifier"] as? String,
            "TEAM123.org.anything.app")
    }

    func testResolveRejectsNonCoveringBundle() throws {
        let profile = try ProvisioningProfile.parse(
            Self.makeProfileData(
                applicationIdentifier: "TEAM123.com.example.app"))
        XCTAssertThrowsError(
            try EntitlementsPolicy.resolve(
                profile: profile, bundleIdentifier: "org.other.app")
        ) { error in
            guard case EntitlementsPolicy.PolicyError.profileDoesNotCover = error else {
                return XCTFail("expected profileDoesNotCover, got \(error)")
            }
        }
    }

    func testResolveRejectsExpiredProfile() throws {
        let profile = try ProvisioningProfile.parse(
            Self.makeProfileData(
                expiration: Date().addingTimeInterval(-60)))
        XCTAssertThrowsError(
            try EntitlementsPolicy.resolve(
                profile: profile, bundleIdentifier: "com.example.app")
        ) { error in
            guard case EntitlementsPolicy.PolicyError.profileExpired = error else {
                return XCTFail("expected profileExpired, got \(error)")
            }
        }
    }

    // MARK: - Mach-O images

    func testMachOSlotPreparationAndAttach() throws {
        var image = try MachOImage(data: Self.makeMachO())
        XCTAssertTrue(image.hasSignatureSlot)
        XCTAssertEqual(try image.signatureContentEnd(), 48)

        let contentRange = try image.prepareSignatureSlot(contentEnd: 48, blobSize: 96)
        XCTAssertEqual(contentRange.lowerBound, 0)
        XCTAssertEqual(contentRange.upperBound, 48)

        let blob = Data(repeating: 0xAB, count: 96)
        image.attachSignature(blob, at: 48)
        XCTAssertEqual(image.data.count, 48 + 96)

        // Round trip: the rewritten slot survives a fresh parse.
        let reparsed = try MachOImage(data: image.data)
        XCTAssertEqual(reparsed.signatureDataOffset, 48)
        XCTAssertEqual(reparsed.signatureDataSize, 96)
        XCTAssertEqual(try reparsed.signatureContentEnd(), 48)
    }

    func testMachORejectsUniversalAndGarbage() {
        var fat = Data([0xCA, 0xFE, 0xBA, 0xBE])
        fat.append(Data(repeating: 0, count: 28))
        XCTAssertThrowsError(try MachOImage(data: fat)) { error in
            XCTAssertEqual(error as? MachOImage.MachOError, .universalUnsupported)
        }
        XCTAssertThrowsError(try MachOImage(data: Data([1, 2, 3]))) { error in
            XCTAssertEqual(error as? MachOImage.MachOError, .notMachO)
        }
        XCTAssertTrue(MachOImage.looksLikeMachO(Data([0xCF, 0xFA, 0xED, 0xFE, 0])))
        XCTAssertFalse(MachOImage.looksLikeMachO(Data([0x50, 0x4B])))
    }

    func testMachORejectsAmbiguousMalformedAndDestructiveExistingSignatureSlots() throws {
        func setUInt32(_ value: UInt32, at offset: Int, in data: inout Data) {
            for byte in 0..<4 {
                data[offset + byte] = UInt8(truncatingIfNeeded: value >> (byte * 8))
            }
        }

        var duplicate = Self.makeMachO()
        setUInt32(2, at: 16, in: &duplicate)
        setUInt32(32, at: 20, in: &duplicate)
        duplicate.append(Self.makeMachO()[32..<48])
        XCTAssertThrowsError(try MachOImage(data: duplicate)) { error in
            XCTAssertEqual(error as? MachOImage.MachOError, .duplicateCodeSignature)
        }

        var malformed = Self.makeMachO()
        setUInt32(8, at: 36, in: &malformed)
        XCTAssertThrowsError(try MachOImage(data: malformed)) { error in
            XCTAssertEqual(error as? MachOImage.MachOError, .malformedCodeSignatureCommand)
        }

        var outOfBounds = Self.makeMachO()
        setUInt32(4, at: 44, in: &outOfBounds)
        XCTAssertThrowsError(try MachOImage(data: outOfBounds)) { error in
            XCTAssertEqual(error as? MachOImage.MachOError, .invalidCodeSignatureRange)
        }

        var nonterminal = Self.makeMachO()
        nonterminal.append(contentsOf: [0xAA, 0xBB, 0xCC, 0xDD])
        XCTAssertThrowsError(try MachOImage(data: nonterminal)) { error in
            XCTAssertEqual(error as? MachOImage.MachOError, .invalidCodeSignatureRange)
            XCTAssertTrue(error.localizedDescription.contains("not at the end"))
        }

        var oversized = try MachOImage(data: Self.makeMachO())
        XCTAssertThrowsError(
            try oversized.prepareSignatureSlot(
                contentEnd: Int(UInt32.max) + 1, blobSize: 64)
        ) { error in
            XCTAssertEqual(error as? MachOImage.MachOError, .unsupportedCodeSignatureSize)
        }
    }

    func testSignatureContentEndRequiresRoomForNewSlot() throws {
        // Load commands that reach the first section leave no room for a
        // fresh LC_CODE_SIGNATURE command.
        var data = Data([0xCF, 0xFA, 0xED, 0xFE])
        data.appendUInt32(0x0100000C)  // cputype arm64
        data.appendUInt32(0)  // cpusubtype
        data.appendUInt32(2)  // filetype
        data.appendUInt32(1)  // ncmds
        data.appendUInt32(16)  // sizeofcmds
        data.appendUInt32(0)  // flags
        data.appendUInt32(0)  // reserved
        data.appendUInt32(0x19)  // LC_SEGMENT_64
        data.appendUInt32(16)  // cmdsize without sections
        data.append(Data(repeating: 0, count: 8))
        while data.count < 64 { data.append(0) }

        // No LC_CODE_SIGNATURE and no section offsets → noRoomForSignature.
        let image = try MachOImage(data: data)
        XCTAssertFalse(image.hasSignatureSlot)
        XCTAssertThrowsError(try image.signatureContentEnd()) { error in
            XCTAssertEqual(error as? MachOImage.MachOError, .noRoomForSignature)
        }
    }

    // MARK: - Code directory

    func testCodeDirectoryLayout() {
        let hashes = [
            Data(repeating: 1, count: 32),
            Data(repeating: 2, count: 32),
        ]
        let special: [Int: Data] = [
            1: Data(repeating: 3, count: 32),
            2: Data(repeating: 4, count: 32),
            5: Data(repeating: 5, count: 32),
        ]
        let spec = CodeSignatureBuilder.CodeDirectorySpec(
            identifier: "com.example.app",
            teamIdentifier: nil,
            flags: 0x2,
            codeLimit: 100,
            pageHashes: hashes,
            specialHashes: special,
            execSegmentRange: 0..<100,
            isMainBinary: true)
        let blob = CodeSignatureBuilder.codeDirectory(spec)

        XCTAssertEqual(Self.u32(blob, at: 0), CodeSignatureBuilder.magicCodeDirectory)
        XCTAssertEqual(Self.u32(blob, at: 4), UInt32(blob.count), "length covers the blob")
        XCTAssertEqual(Self.u32(blob, at: 8), CodeSignatureBuilder.codeDirectoryVersion)
        XCTAssertEqual(Self.u32(blob, at: 24), 5, "special slots reach the highest slot")
        XCTAssertEqual(Self.u32(blob, at: 28), 2, "one hash per page")
        XCTAssertEqual(Self.u32(blob, at: 32), 100, "code limit")
        XCTAssertEqual(blob[36], 32, "hash size")
        XCTAssertEqual(blob[37], CodeSignatureBuilder.hashTypeSHA256)
        XCTAssertEqual(blob[39], CodeSignatureBuilder.pageSizeLog2)

        let identOffset = Int(Self.u32(blob, at: 20))
        let ident = Data(blob[identOffset...]).prefix(while: { $0 != 0 })
        XCTAssertEqual(String(decoding: ident, as: UTF8.self), "com.example.app")

        // No team → team offset zero.
        XCTAssertEqual(Self.u32(blob, at: 48), 0)

        // Special slot 5 sits exactly hashOffset - 5*32 bytes in.
        let hashOffset = Int(Self.u32(blob, at: 16))
        let slot5 = Data(blob[(hashOffset - 5 * 32)..<(hashOffset - 4 * 32)])
        XCTAssertEqual(slot5, Data(repeating: 5, count: 32))
    }

    // MARK: - DER-encoded entitlements

    func testEntitlementsDERDocumentLayout() throws {
        let der = try EntitlementsPolicy.encodeDER(["get-task-allow": true])
        var expected = Data([
            0x70, 0x1C,  // SET, 28 bytes
            0x02, 0x01, 0x01,  // INTEGER 1
            0xB0, 0x17,  // dictionary, 23 bytes
            0x30, 0x15,  // pair, 21 bytes
            0x0C, 0x10,
        ])  // UTF8String, 16 bytes
        expected.append(contentsOf: "get-task-allow".utf8)
        expected.append(contentsOf: [0x01, 0x01, 0xFF])  // BOOLEAN true
        XCTAssertEqual(der, expected)
    }

    func testRequestedEntitlementValuesAreCheckedAgainstProfileGrant() throws {
        let profile = try ProvisioningProfile.parse(
            Self.makeProfileData(
                extraEntitlements: """
                    <key>com.apple.security.application-groups</key>
                    <array><string>group.com.example.allowed.*</string></array>
                    """))
        let authorized = try EntitlementsPolicy.resolve(
            profile: profile,
            bundleIdentifier: "com.example.app",
            requested: ["com.apple.security.application-groups": ["group.com.example.allowed.app"]])
        XCTAssertEqual(
            authorized["com.apple.security.application-groups"] as? [String],
            ["group.com.example.allowed.app"])

        XCTAssertThrowsError(
            try EntitlementsPolicy.resolve(
                profile: profile,
                bundleIdentifier: "com.example.app",
                requested: ["com.apple.security.application-groups": ["group.com.example.outside"]])
        ) { error in
            XCTAssertEqual(
                error as? EntitlementsPolicy.PolicyError,
                .entitlementNotGranted(key: "com.apple.security.application-groups"))
        }
    }

    func testRequestedGetTaskAllowCannotExceedProfileGrant() throws {
        let profile = try ProvisioningProfile.parse(
            Self.makeProfileData(getTaskAllow: false))
        let narrowed = try EntitlementsPolicy.resolve(
            profile: profile,
            bundleIdentifier: "com.example.app",
            requested: ["get-task-allow": false])
        XCTAssertEqual(narrowed["get-task-allow"] as? Bool, false)

        XCTAssertThrowsError(
            try EntitlementsPolicy.resolve(
                profile: profile,
                bundleIdentifier: "com.example.app",
                requested: ["get-task-allow": true])
        ) { error in
            XCTAssertEqual(
                error as? EntitlementsPolicy.PolicyError,
                .entitlementNotGranted(key: "get-task-allow"))
        }
    }

    func testRequestedKeychainGroupsUseAppIDPrefixRatherThanTeamID() throws {
        let profile = try ProvisioningProfile.parse(
            Self.makeProfileData(
                applicationIdentifier: "OLDP123456.com.example.app",
                extraEntitlements: """
                    <key>keychain-access-groups</key>
                    <array><string>OLDP123456.*</string></array>
                    """,
                applicationIdentifierPrefixes: ["OLDP123456"],
                teamIdentifier: "TEAM123456"))
        let resolved = try EntitlementsPolicy.resolve(
            profile: profile,
            bundleIdentifier: "com.example.app",
            requested: ["keychain-access-groups": ["TEAM123456.com.example.app"]])

        XCTAssertEqual(
            resolved["keychain-access-groups"] as? [String],
            ["OLDP123456.com.example.app"])
        XCTAssertEqual(resolved["team-identifier"] as? String, "TEAM123456")
    }

    func testFinalSignedEntitlementsMustBeAGrantedSubsetAndMatchIdentity() throws {
        let common: [String: Any] = [
            "application-identifier": "OLDP123456.com.example.app",
            "team-identifier": "TEAM123",
        ]
        let grants: [String: Any] = [
            "com.apple.security.application-groups": ["group.com.example.shared.*"],
            "keychain-access-groups": ["OLDP123456.*"],
            "com.apple.developer.associated-domains": ["applinks:example.com"],
            "get-task-allow": true,
        ]
        let valid = common.merging([
            "com.apple.security.application-groups": ["group.com.example.shared.widget"],
            "keychain-access-groups": ["OLDP123456.com.example.app"],
            "com.apple.developer.associated-domains": ["applinks:example.com"],
            "get-task-allow": false,
        ]) { _, new in new }
        XCTAssertNoThrow(
            try EntitlementsPolicy.validateFinalGrantSubset(
                valid,
                granted: grants,
                applicationIdentifierPrefix: "OLDP123456",
                teamIdentifier: "TEAM123",
                bundleIdentifier: "com.example.app"))

        let outOfScopeGroup = common.merging([
            "com.apple.security.application-groups": ["group.other.app"]
        ]) { _, new in new }
        XCTAssertThrowsError(
            try EntitlementsPolicy.validateFinalGrantSubset(
                outOfScopeGroup, granted: grants,
                applicationIdentifierPrefix: "OLDP123456",
                teamIdentifier: "TEAM123",
                bundleIdentifier: "com.example.app")
        ) { error in
            XCTAssertEqual(
                error as? EntitlementsPolicy.PolicyError,
                .entitlementNotGranted(key: "com.apple.security.application-groups"))
        }

        let ungrantedKey = common.merging(["com.apple.developer.private-capability": true]) {
            _, new in new
        }
        XCTAssertThrowsError(
            try EntitlementsPolicy.validateFinalGrantSubset(
                ungrantedKey, granted: grants,
                applicationIdentifierPrefix: "OLDP123456",
                teamIdentifier: "TEAM123",
                bundleIdentifier: "com.example.app"))

        let falseUnrequestedCapability = common.merging([
            "com.apple.developer.private-capability": false
        ]) { _, new in new }
        XCTAssertThrowsError(
            try EntitlementsPolicy.validateFinalGrantSubset(
                falseUnrequestedCapability, granted: grants,
                applicationIdentifierPrefix: "OLDP123456",
                teamIdentifier: "TEAM123",
                bundleIdentifier: "com.example.app")
        ) { error in
            XCTAssertEqual(
                error as? EntitlementsPolicy.PolicyError,
                .entitlementNotGranted(key: "com.apple.developer.private-capability"))
        }

        let wrongApplicationID = common.merging([
            "application-identifier": "TEAM123.com.example.app"
        ]) { _, new in new }
        XCTAssertThrowsError(
            try EntitlementsPolicy.validateFinalGrantSubset(
                wrongApplicationID, granted: grants,
                applicationIdentifierPrefix: "OLDP123456",
                teamIdentifier: "TEAM123",
                bundleIdentifier: "com.example.app")
        ) { error in
            XCTAssertEqual(
                error as? EntitlementsPolicy.PolicyError,
                .signedIdentityMismatch(key: "application-identifier"))
        }

        let wrongTeam = common.merging(["team-identifier": "OTHERTEAM"]) { _, new in new }
        XCTAssertThrowsError(
            try EntitlementsPolicy.validateFinalGrantSubset(
                wrongTeam, granted: grants,
                applicationIdentifierPrefix: "OLDP123456",
                teamIdentifier: "TEAM123",
                bundleIdentifier: "com.example.app"))
    }

    func testKeychainWildcardGroupsExpandToTheApplicationIdentifier() throws {
        let profile = try ProvisioningProfile.parse(
            Self.makeProfileData(
                extraEntitlements: """
                    <key>keychain-access-groups</key>
                    <array>
                        <string>TEAM123.*</string>
                        <string>TEAM123.com.example.shared</string>
                    </array>
                    """))
        let resolved = try EntitlementsPolicy.resolve(
            profile: profile, bundleIdentifier: "com.example.app")
        XCTAssertEqual(
            resolved["keychain-access-groups"] as? [String],
            [
                "TEAM123.com.example.app",
                "TEAM123.com.example.shared",
            ],
            "wildcard groups become the exact application identifier")
    }

    // MARK: - Resource seal

    func testCodeResourcesSealExcludesSignatureAndMainExecutable() throws {
        let bundle = FileManager.default.temporaryDirectory
            .appendingPathComponent("Seal-\(UUID().uuidString).app", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: bundle) }
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)

        let plist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <plist version="1.0"><dict>
            <key>CFBundleExecutable</key><string>Demo</string>
            </dict></plist>
            """
        try Data(plist.utf8).write(to: bundle.appendingPathComponent("Info.plist"))
        try Data("exe".utf8).write(to: bundle.appendingPathComponent("Demo"))
        try FileManager.default.createDirectory(
            at: bundle.appendingPathComponent("Frameworks"), withIntermediateDirectories: true)
        try Data("dylib".utf8).write(to: bundle.appendingPathComponent("Frameworks/Kit.dylib"))
        try FileManager.default.createDirectory(
            at: bundle.appendingPathComponent("Base.lproj"),
            withIntermediateDirectories: true)
        try Data("base".utf8).write(
            to: bundle.appendingPathComponent(
                "Base.lproj/Localizable.strings"))
        try FileManager.default.createDirectory(
            at: bundle.appendingPathComponent("fr.lproj"),
            withIntermediateDirectories: true)
        try Data("french".utf8).write(
            to: bundle.appendingPathComponent(
                "fr.lproj/Localizable.strings"))
        try Data("junk".utf8).write(to: bundle.appendingPathComponent(".DS_Store"))
        try FileManager.default.createDirectory(
            at: bundle.appendingPathComponent("_CodeSignature"),
            withIntermediateDirectories: true)
        try Data("stale".utf8).write(
            to: bundle.appendingPathComponent(
                "_CodeSignature/CodeResources"))
        try FileManager.default.createSymbolicLink(
            at: bundle.appendingPathComponent("alias"),
            withDestinationURL: URL(fileURLWithPath: "Demo"))

        let seal = try CodeResourcesBuilder.build(
            bundleDirectory: bundle,
            mainExecutableName: "Demo")
        let parsed = try XCTUnwrap(
            PropertyListSerialization.propertyList(
                from: seal, format: nil) as? [String: Any])
        let files = try XCTUnwrap(parsed["files"] as? [String: Any])
        let files2 = try XCTUnwrap(parsed["files2"] as? [String: Any])

        XCTAssertTrue(files["Frameworks/Kit.dylib"] is Data)
        XCTAssertFalse(
            files["Base.lproj/Localizable.strings"] is [String: Any],
            "Base.lproj files hash without the optional marker")
        let localized = try XCTUnwrap(files["fr.lproj/Localizable.strings"] as? [String: Any])
        XCTAssertEqual(localized["optional"] as? Bool, true)
        XCTAssertNotNil(localized["hash"] as? Data)

        XCTAssertNil(files["Demo"], "the executable hashes through its code directory")
        XCTAssertNil(files[".DS_Store"])
        XCTAssertNil(files["_CodeSignature/CodeResources"], "stale seals are replaced")
        XCTAssertNil(files2["Info.plist"], "Info.plist is rules2-only")
        let symlink = try XCTUnwrap(files2["alias"] as? [String: Any])
        XCTAssertEqual(symlink["symlink"] as? String, "Demo")
        XCTAssertNil(files["alias"], "symlinks record a target, not a hash")

        let rules2 = try XCTUnwrap(parsed["rules2"] as? [String: Any])
        XCTAssertNotNil(rules2["^Info\\.plist$"])
        XCTAssertNotNil(parsed["rules"] as? [String: Any])
    }

    // MARK: - Embedded entitlements

    func testEmbeddedEntitlementsReader() throws {
        var image = try MachOImage(data: Self.makeMachO())
        let plist = try PropertyListSerialization.data(
            fromPropertyList: [
                "application-identifier": "TEAM123.com.example.app",
                "get-task-allow": true,
            ],
            format: .xml, options: 0)
        let codeDirectory = CodeSignatureBuilder.codeDirectory(
            .init(
                identifier: "com.example.app", teamIdentifier: "TEAM123",
                flags: 0, codeLimit: 48,
                pageHashes: [Data(repeating: 1, count: 32)],
                specialHashes: [:]))
        let requirements = CodeSignatureBuilder.requirementsBlob(
            identifier: "com.example.app")
        let entitlements = CodeSignatureBuilder.entitlementsBlob(plist)
        let blob = CodeSignatureBuilder.embed(
            codeDirectory: codeDirectory,
            requirements: requirements,
            entitlements: entitlements,
            cms: nil)
        image.attachSignature(blob, at: 48)

        let read = try XCTUnwrap(try EmbeddedEntitlements.read(from: image.data))
        XCTAssertEqual(
            read["application-identifier"] as? String,
            "TEAM123.com.example.app")
        XCTAssertEqual(read["get-task-allow"] as? Bool, true)

        XCTAssertNil(
            try EmbeddedEntitlements.read(from: Self.makeMachO()),
            "an unsigned image carries no entitlements")
    }

    // MARK: - Wildcards and run warnings

    func testResolveExpandsWildcardEntitlementValues() throws {
        let profile = try ProvisioningProfile.parse(
            Self.makeProfileData(
                extraEntitlements: """
                    <key>com.apple.developer.ubiquity-kvstore-identifier</key>
                    <string>TEAM123.*</string>
                    <key>com.apple.developer.associated-domains</key>
                    <array><string>webcredentials:*.example.com</string></array>
                    """))
        let resolved = try EntitlementsPolicy.resolve(
            profile: profile, bundleIdentifier: "com.example.app")
        XCTAssertEqual(
            resolved["com.apple.developer.ubiquity-kvstore-identifier"] as? String,
            "TEAM123.com.example.app")
        XCTAssertEqual(
            resolved["com.apple.developer.associated-domains"] as? [String],
            ["webcredentials:*.example.com"],
            "associated domains keep their own host wildcards")
    }

    func testWarningsFlagWildcardProfileAndUngrantedRequests() throws {
        let profile = try ProvisioningProfile.parse(
            Self.makeProfileData(
                applicationIdentifier: "TEAM123.*",
                extraEntitlements: """
                    <key>com.example.granted</key><true/>
                    """))
        let warnings = SigningWarnings.collect(
            identityExpiration: nil, profile: profile,
            requested: [
                "com.example.granted": true,
                "com.example.ungranted": true,
            ])
        XCTAssertEqual(warnings.count, 2)
        XCTAssertTrue(warnings[0].contains("wildcard"))
        XCTAssertTrue(warnings[1].contains("com.example.ungranted"))
        XCTAssertFalse(warnings[1].contains("com.example.granted"))
    }

    func testWarningsFlagExpiringInputs() throws {
        let profile = try ProvisioningProfile.parse(
            Self.makeProfileData(
                expiration: Date().addingTimeInterval(5 * 86_400)))
        let warnings = SigningWarnings.collect(
            identityExpiration: Date().addingTimeInterval(3 * 86_400),
            profile: profile, requested: [:])
        XCTAssertEqual(warnings.count, 2)
        XCTAssertTrue(warnings[0].contains("certificate"))
        XCTAssertTrue(warnings[1].contains("profile"))
    }

    func testWarningsStayQuietOnHealthyInputs() throws {
        let profile = try ProvisioningProfile.parse(Self.makeProfileData())
        XCTAssertTrue(
            SigningWarnings.collect(
                identityExpiration: nil, profile: profile,
                requested: [:]
            ).isEmpty)
    }

    func testEntitlementOverridesAreSnapshottedAndValidated() throws {
        var values: [String: Any] = ["com.example.flag": true]
        let snapshot = EntitlementOverrides(values)
        values["com.example.flag"] = false

        XCTAssertEqual(try snapshot.propertyListValues()["com.example.flag"] as? Bool, true)

        let invalid = EntitlementOverrides(["com.example.invalid": URL(fileURLWithPath: "/tmp/item")])
        XCTAssertThrowsError(try invalid.propertyListValues()) { error in
            XCTAssertEqual(error as? EntitlementOverrides.ValidationError, .invalidPropertyList)
        }
    }

    func testEntitlementOverridesImportRequiresBoundedDictionaryPlist() throws {
        let plist = try PropertyListSerialization.data(
            fromPropertyList: [
                "application-identifier": "TEAM123.com.example.app",
                "get-task-allow": false,
            ],
            format: .xml,
            options: 0)
        let imported = try EntitlementOverrides(propertyListData: plist)
        XCTAssertEqual(
            try imported.propertyListValues()["application-identifier"] as? String,
            "TEAM123.com.example.app")
        XCTAssertEqual(try imported.propertyListValues()["get-task-allow"] as? Bool, false)
        let binary = try PropertyListSerialization.data(
            fromPropertyList: ["get-task-allow": true], format: .binary, options: 0)
        XCTAssertEqual(
            try EntitlementOverrides(propertyListData: binary).propertyListValues()["get-task-allow"] as? Bool,
            true)

        XCTAssertThrowsError(try EntitlementOverrides(propertyListData: Data("not a plist".utf8))) { error in
            XCTAssertEqual(error as? EntitlementOverrides.ValidationError, .invalidPropertyList)
        }

        let array = try PropertyListSerialization.data(
            fromPropertyList: ["not", "a", "dictionary"], format: .xml, options: 0)
        XCTAssertThrowsError(try EntitlementOverrides(propertyListData: array)) { error in
            XCTAssertEqual(error as? EntitlementOverrides.ValidationError, .propertyListRootIsNotDictionary)
        }

        XCTAssertThrowsError(
            try EntitlementOverrides(
                propertyListData: Data(repeating: 0, count: EntitlementOverrides.maximumImportedPropertyListBytes + 1))
        ) { error in
            XCTAssertEqual(error as? EntitlementOverrides.ValidationError, .propertyListTooLarge)
        }
    }

    func testEmbeddedEntitlementsReaderOnFatImage() throws {
        var image = try MachOImage(data: Self.makeMachO())
        let plist = try PropertyListSerialization.data(
            fromPropertyList: ["application-identifier": "TEAM123.com.example.app"],
            format: .xml, options: 0)
        let codeDirectory = CodeSignatureBuilder.codeDirectory(
            .init(
                identifier: "com.example.app", teamIdentifier: "TEAM123",
                flags: 0, codeLimit: 48,
                pageHashes: [Data(repeating: 1, count: 32)],
                specialHashes: [:]))
        let requirements = CodeSignatureBuilder.requirementsBlob(
            identifier: "com.example.app")
        let entitlements = CodeSignatureBuilder.entitlementsBlob(plist)
        let blob = CodeSignatureBuilder.embed(
            codeDirectory: codeDirectory,
            requirements: requirements,
            entitlements: entitlements,
            cms: nil)
        image.attachSignature(blob, at: 48)
        let fat = try MachOFatImage.reassemble([
            MachOFatImage.SlicePatch(
                cputype: 0x0100000c, cpusubtype: 0,
                align: 14, data: image.data)
        ])

        let read = try XCTUnwrap(try EmbeddedEntitlements.read(from: fat))
        XCTAssertEqual(
            read["application-identifier"] as? String,
            "TEAM123.com.example.app")
    }

    // MARK: - Helpers

    /// Minimal thin arm64 image with an empty code-signature slot at 48.
    private static func makeMachO() -> Data {
        var data = Data([0xCF, 0xFA, 0xED, 0xFE])
        data.appendUInt32(0x0100000C)  // cputype arm64
        data.appendUInt32(0)  // cpusubtype
        data.appendUInt32(2)  // filetype MH_EXECUTE
        data.appendUInt32(1)  // ncmds
        data.appendUInt32(16)  // sizeofcmds
        data.appendUInt32(0)  // flags
        data.appendUInt32(0)  // reserved
        data.appendUInt32(0x1D)  // LC_CODE_SIGNATURE
        data.appendUInt32(16)  // cmdsize
        data.appendUInt32(48)  // dataoff
        data.appendUInt32(0)  // datasize (empty)
        while data.count < 48 { data.append(0) }
        return data
    }

    /// Adds two ARM64 NOP instructions before an empty signature slot.
    private static func makeMachOWithCodeBytes() -> Data {
        var data = Self.makeMachO()
        let signatureOffset: UInt32 = 56
        for byte in 0..<4 {
            data[40 + byte] = UInt8(truncatingIfNeeded: signatureOffset >> (byte * 8))
        }
        data.append(contentsOf: [0x1F, 0x20, 0x03, 0xD5, 0x1F, 0x20, 0x03, 0xD5])
        return data
    }

    private static func makeProfileData(
        applicationIdentifier: String = "TEAM123.com.example.app",
        expiration: Date = Date().addingTimeInterval(30 * 86_400),
        extraEntitlements: String = "",
        applicationIdentifierPrefixes: [String]? = nil,
        teamIdentifier: String = "TEAM123",
        getTaskAllow: Bool = true
    ) -> Data {
        let iso = ISO8601DateFormatter()
        let getTaskAllowXML = getTaskAllow ? "<true/>" : "<false/>"
        let prefixXML =
            applicationIdentifierPrefixes.map { prefixes in
                "<key>ApplicationIdentifierPrefix</key><array>"
                    + prefixes.map { "<string>\($0)</string>" }.joined()
                    + "</array>"
            } ?? ""
        let plist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
                <key>Name</key><string>Test Profile</string>
                <key>UUID</key><string>00000000-0000-0000-0000-000000000001</string>
                <key>TeamName</key><string>Example Team</string>
                <key>TeamIdentifier</key><array><string>\(teamIdentifier)</string></array>
                \(prefixXML)
                <key>ExpirationDate</key><date>\(iso.string(from: expiration))</date>
                <key>Entitlements</key>
                <dict>
                    <key>application-identifier</key><string>\(applicationIdentifier)</string>
                    <key>team-identifier</key><string>\(teamIdentifier)</string>
                    <key>get-task-allow</key>\(getTaskAllowXML)
                    \(extraEntitlements)
                </dict>
                <key>ProvisionedDevices</key><array><string>device-udid-1</string></array>
            </dict>
            </plist>
            """
        let plistBytes = Data(plist.utf8)
        // Leading junk, then a CMS-style SEQUENCE header wrapping the plist,
        // then trailing bytes — the shape a real .mobileprovision has.
        var payload = Data([0xDE, 0xAD])
        payload.appendUInt32(0)  // placeholder never read; keep bytes aligned
        payload.removeLast(4)
        payload.append(0x30)
        payload.append(0x82)
        payload.append(UInt8(truncatingIfNeeded: plistBytes.count >> 8))
        payload.append(UInt8(truncatingIfNeeded: plistBytes.count))
        payload.append(plistBytes)
        payload.append(contentsOf: [0xBE, 0xEF])
        return payload
    }

    private static func u32(_ data: Data, at offset: Int) -> UInt32 {
        let start = data.startIndex + offset
        return UInt32(data[start])
            | (UInt32(data[start + 1]) << 8)
            | (UInt32(data[start + 2]) << 16)
            | (UInt32(data[start + 3]) << 24)
    }
}

private actor SigningAsyncGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var observer: CheckedContinuation<Void, Never>?
    private var isPaused = false
    private var isOpen = false

    func pause() async {
        isPaused = true
        observer?.resume()
        observer = nil
        await withCheckedContinuation { continuation in
            if isOpen {
                continuation.resume()
            } else {
                self.continuation = continuation
            }
        }
    }

    func waitUntilPaused() async {
        guard !isPaused else { return }
        await withCheckedContinuation { observer in
            self.observer = observer
        }
    }

    func openGate() {
        isOpen = true
        continuation?.resume()
        continuation = nil
    }
}
