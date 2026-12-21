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

    private static func makeProfileData(
        applicationIdentifier: String = "TEAM123.com.example.app",
        expiration: Date = Date().addingTimeInterval(30 * 86_400),
        extraEntitlements: String = ""
    ) -> Data {
        let iso = ISO8601DateFormatter()
        let plist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
                <key>Name</key><string>Test Profile</string>
                <key>UUID</key><string>00000000-0000-0000-0000-000000000001</string>
                <key>TeamName</key><string>Example Team</string>
                <key>TeamIdentifier</key><array><string>TEAM123</string></array>
                <key>ExpirationDate</key><date>\(iso.string(from: expiration))</date>
                <key>Entitlements</key>
                <dict>
                    <key>application-identifier</key><string>\(applicationIdentifier)</string>
                    <key>team-identifier</key><string>TEAM123</string>
                    <key>get-task-allow</key><true/>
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
