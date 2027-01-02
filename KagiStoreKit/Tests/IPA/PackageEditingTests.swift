//
//  PackageEditingTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import XCTest
@testable import KagiStoreKit

/// Pre-signing package work: metadata edits, tweak payloads, Debian
/// extraction, Mach-O load commands, and OCSP revocation parsing.
final class PackageEditingTests: XCTestCase {
    // MARK: - PackageEditor

    func testRejectsMalformedPlistWithoutChangingItsBytes() throws {
        let app = try makeAppDirectory()
        defer { try? FileManager.default.removeItem(at: app) }
        let infoURL = app.appendingPathComponent("Info.plist")
        let malformed = Data("not a plist".utf8)
        try malformed.write(to: infoURL)

        XCTAssertThrowsError(try PackageEditor().apply(PackageEditOptions(), to: app)) { error in
            XCTAssertEqual(error as? PackageEditor.EditError, .malformedInfoPlist)
        }
        XCTAssertEqual(try Data(contentsOf: infoURL), malformed)
    }

    func testRejectsInvalidIdentityAndUnsafeRemovalBeforeAnyMutation() throws {
        let app = try makeAppDirectory()
        defer { try? FileManager.default.removeItem(at: app) }
        let infoURL = app.appendingPathComponent("Info.plist")
        let original = try Data(contentsOf: infoURL)

        var invalidIdentity = PackageEditOptions(displayName: "Must not be written")
        invalidIdentity.bundleIdentifier = "com..invalid"
        XCTAssertThrowsError(try PackageEditor().apply(invalidIdentity, to: app)) { error in
            guard let editError = error as? PackageEditor.EditError,
                case .invalidBundleIdentifier = editError
            else {
                return XCTFail("expected invalid bundle identity, got \(error)")
            }
        }
        XCTAssertEqual(try Data(contentsOf: infoURL), original)

        var unsafeRemoval = PackageEditOptions(displayName: "Must not be written")
        unsafeRemoval.removeFiles = ["../Info.plist"]
        XCTAssertThrowsError(try PackageEditor().apply(unsafeRemoval, to: app)) { error in
            XCTAssertEqual(
                error as? PackageEditor.EditError,
                .unsafeRemovalPath("../Info.plist"))
        }
        XCTAssertEqual(try Data(contentsOf: infoURL), original)
    }

    func testRejectsProtectedOverridesBeforeAnyMutation() throws {
        let app = try makeAppDirectory()
        defer { try? FileManager.default.removeItem(at: app) }
        let infoURL = app.appendingPathComponent("Info.plist")
        let original = try Data(contentsOf: infoURL)
        var options = PackageEditOptions(displayName: "Managed Name")
        options.infoPlistOverrides = try PropertyListSerialization.data(
            fromPropertyList: ["UISupportedDevices": ["iPhone15,2"]],
            format: .xml, options: 0)

        XCTAssertThrowsError(try PackageEditor().apply(options, to: app)) { error in
            XCTAssertEqual(
                error as? PackageEditor.EditError,
                .unsupportedOverrideKey("UISupportedDevices"))
        }
        XCTAssertEqual(try Data(contentsOf: infoURL), original)
    }

    func testRejectsSymlinkedRemovalTarget() throws {
        let app = try makeAppDirectory()
        defer { try? FileManager.default.removeItem(at: app) }
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("outside-\(UUID().uuidString)")
        try Data("keep".utf8).write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createSymbolicLink(
            at: app.appendingPathComponent("Linked"), withDestinationURL: outside)

        var options = PackageEditOptions()
        options.removeFiles = ["Linked"]
        XCTAssertThrowsError(try PackageEditor().apply(options, to: app)) { error in
            XCTAssertEqual(
                error as? PackageEditor.EditError,
                .unsafeRemovalTarget("Linked"))
        }
        XCTAssertEqual(try Data(contentsOf: outside), Data("keep".utf8))
    }

    func testApplyMetadataEdits() throws {
        let app = try makeAppDirectory()
        defer { try? FileManager.default.removeItem(at: app) }

        var options = PackageEditOptions()
        options.displayName = "Renamed App"
        options.version = "9.9.9"
        options.buildVersion = "4242"
        options.minimumOS = "15.0"
        options.appearance = .dark
        options.fileSharing = true
        options.documentsInPlace = true
        options.proMotion = true
        options.removeURLSchemes = true

        let identifier = try PackageEditor().apply(options, to: app)
        XCTAssertEqual(identifier, "com.example.demo")

        let plist = try readPlist(app)
        XCTAssertEqual(plist["CFBundleDisplayName"] as? String, "Renamed App")
        XCTAssertEqual(plist["CFBundleName"] as? String, "Renamed App")
        XCTAssertEqual(plist["CFBundleShortVersionString"] as? String, "9.9.9")
        XCTAssertEqual(plist["CFBundleVersion"] as? String, "4242")
        XCTAssertEqual(plist["MinimumOSVersion"] as? String, "15.0")
        XCTAssertEqual(plist["UIUserInterfaceStyle"] as? String, "Dark")
        XCTAssertEqual(plist["UIFileSharingEnabled"] as? Bool, true)
        XCTAssertEqual(plist["LSSupportsOpeningDocumentsInPlace"] as? Bool, true)
        XCTAssertEqual(plist["CADisableMinimumFrameDurationOnPhone"] as? Bool, true)
        XCTAssertNil(plist["CFBundleURLTypes"], "URL schemes removed")
    }

    func testPackageOptionEditsPreserveBinaryInfoPlistFormat() throws {
        let app = try makeAppDirectory()
        defer { try? FileManager.default.removeItem(at: app) }
        let infoURL = app.appendingPathComponent("Info.plist")
        let original = try PropertyListSerialization.propertyList(
            from: Data(contentsOf: infoURL), options: [], format: nil)
        let binary = try PropertyListSerialization.data(
            fromPropertyList: original, format: .binary, options: 0)
        try binary.write(to: infoURL)

        _ = try PackageEditor().apply(PackageEditOptions(displayName: "Binary Edit"), to: app)
        var actualFormat = PropertyListSerialization.PropertyListFormat.xml
        let decoded = try PropertyListSerialization.propertyList(
            from: Data(contentsOf: infoURL), options: [], format: &actualFormat)
        XCTAssertEqual(actualFormat, .binary)
        XCTAssertEqual((decoded as? [String: Any])?["CFBundleDisplayName"] as? String, "Binary Edit")
    }

    func testBundleIdentifierChangeAndSuffix() throws {
        let app = try makeAppDirectory()
        defer { try? FileManager.default.removeItem(at: app) }

        var options = PackageEditOptions()
        options.bundleIdentifierSuffix = ".clone1"
        let withSuffix = try PackageEditor().apply(options, to: app)
        XCTAssertEqual(withSuffix, "com.example.demo.clone1")
        XCTAssertEqual(
            try readPlist(app)["CFBundleIdentifier"] as? String,
            "com.example.demo.clone1")

        var renamed = PackageEditOptions()
        renamed.bundleIdentifier = "org.other.app"
        renamed.bundleIdentifierSuffix = "-beta"
        let final = try PackageEditor().apply(renamed, to: app)
        XCTAssertEqual(final, "org.other.app-beta")
        XCTAssertEqual(
            try readPlist(app)["CFBundleIdentifier"] as? String,
            "org.other.app-beta")
    }

    func testExtensionsAndWatchBundlesAreRemovedOnlyWhenExplicitlyRequested() throws {
        let app = try makeAppDirectory()
        defer { try? FileManager.default.removeItem(at: app) }
        let plugins = app.appendingPathComponent("PlugIns", isDirectory: true)
        let extensionBundle = plugins.appendingPathComponent("Widget.appex", isDirectory: true)
        let watch = app.appendingPathComponent("Watch/Demo Watch.app", isDirectory: true)
        try FileManager.default.createDirectory(at: extensionBundle, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: watch, withIntermediateDirectories: true)
        try Data("extension".utf8).write(to: extensionBundle.appendingPathComponent("Info.plist"))
        try Data("watch".utf8).write(to: watch.appendingPathComponent("Info.plist"))

        try PackageEditor().apply(PackageEditOptions(), to: app)
        XCTAssertTrue(FileManager.default.fileExists(atPath: extensionBundle.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: watch.path))

        var explicitRemoval = PackageEditOptions()
        explicitRemoval.removePlugins = true
        explicitRemoval.removeWatch = true
        try PackageEditor().apply(explicitRemoval, to: app)
        XCTAssertFalse(FileManager.default.fileExists(atPath: plugins.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: watch.path))
    }

    func testRemoveFilesAndProvisioning() throws {
        let app = try makeAppDirectory()
        defer { try? FileManager.default.removeItem(at: app) }

        let junk = app.appendingPathComponent("Frameworks/Junk.framework")
        try FileManager.default.createDirectory(at: junk, withIntermediateDirectories: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: junk.path))

        var options = PackageEditOptions()
        options.removeProvisioning = true
        options.removeFiles = ["Frameworks/Junk.framework"]
        try PackageEditor().apply(options, to: app)

        XCTAssertFalse(FileManager.default.fileExists(atPath: junk.path))
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: app.appendingPathComponent("embedded.mobileprovision").path))
        // Only the named path goes: the rest of the bundle survives.
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: app.appendingPathComponent("Info.plist").path))
        // Unsafe traversal is refused before any mutation.
        let originalInfo = try Data(contentsOf: app.appendingPathComponent("Info.plist"))
        var hostile = PackageEditOptions(displayName: "Must not be written")
        hostile.removeFiles = ["../Info.plist"]
        XCTAssertThrowsError(try PackageEditor().apply(hostile, to: app)) { error in
            XCTAssertEqual(
                error as? PackageEditor.EditError,
                .unsafeRemovalPath("../Info.plist"))
        }
        XCTAssertEqual(
            try Data(contentsOf: app.appendingPathComponent("Info.plist")), originalInfo)
    }

    func testRenameReachesNestedBundlesAndStripsDeviceFields() throws {
        let app = try makeAppDirectory()
        defer { try? FileManager.default.removeItem(at: app) }
        let fileManager = FileManager.default

        // A device allow-list and FairPlay state the signer must drop.
        var root = try readPlist(app)
        root["UISupportedDevices"] = ["iPhone15,1"]
        try PropertyListSerialization.data(
            fromPropertyList: root, format: .xml,
            options: 0
        )
        .write(to: app.appendingPathComponent("Info.plist"))
        try fileManager.createDirectory(
            at: app.appendingPathComponent("SC_Info"), withIntermediateDirectories: true)

        // An extension that borrowed the main identifier as its prefix.
        let extensionBundle = app.appendingPathComponent("PlugIns/Share.appex")
        try fileManager.createDirectory(
            at: extensionBundle,
            withIntermediateDirectories: true)
        let extensionPlist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <plist version="1.0"><dict>
            <key>CFBundleIdentifier</key><string>com.example.demo.share</string>
            <key>CFBundleExecutable</key><string>Share</string>
            <key>WKAppBundleIdentifier</key><string>com.example.demo.share</string>
            </dict></plist>
            """
        try Data(extensionPlist.utf8).write(
            to: extensionBundle.appendingPathComponent("Info.plist"))

        var options = PackageEditOptions()
        options.bundleIdentifier = "org.renamed.app"
        let identifier = try PackageEditor().apply(options, to: app)
        XCTAssertEqual(identifier, "org.renamed.app")

        let updated = try readPlist(app)
        XCTAssertNil(
            updated["UISupportedDevices"],
            "a device allow-list would block installation elsewhere")
        XCTAssertFalse(
            fileManager.fileExists(
                atPath: app.appendingPathComponent("SC_Info").path))

        let extensionUpdated = try XCTUnwrap(
            PropertyListSerialization.propertyList(
                from: try Data(contentsOf: extensionBundle.appendingPathComponent("Info.plist")),
                format: nil) as? [String: Any])
        XCTAssertEqual(
            extensionUpdated["CFBundleIdentifier"] as? String,
            "org.renamed.app.share",
            "extension identifiers keep their prefix after a rename")
        XCTAssertEqual(
            extensionUpdated["WKAppBundleIdentifier"] as? String,
            "org.renamed.app.share",
            "WatchKit targets follow their bundle")
    }

    func testProjectedTargetsHonorRenameRemovalAndRawOverridePrecedence() throws {
        let nested = ["com.example.demo.widget", "com.example.demo2.widget", "com.example.watch"]
        let paths = [
            "com.example.demo.widget": "PlugIns/Widget.appex",
            "com.example.demo2.widget": "Extensions/Sibling.appex",
            "com.example.watch": "Watch/Companion.app",
        ]
        var edits = PackageEditOptions(bundleIdentifier: "org.renamed.app", removeWatch: true)
        XCTAssertEqual(
            edits.signingTargetIdentifiers(
                mainBundleIdentifier: "com.example.demo",
                nestedBundleIdentifiers: nested, nestedBundlePaths: paths),
            ["org.renamed.app", "com.example.demo2.widget", "org.renamed.app.widget"])

        edits.removePlugins = true
        XCTAssertEqual(
            edits.signingTargetIdentifiers(
                mainBundleIdentifier: "com.example.demo",
                nestedBundleIdentifiers: nested, nestedBundlePaths: paths),
            ["org.renamed.app"])

        edits.removePlugins = false
        edits.removeFiles = ["PlugIns/Widget.appex"]
        edits.infoPlistOverrides = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": "net.override.app"], format: .binary, options: 0)
        XCTAssertEqual(edits.resolvedBundleIdentifier(current: "com.example.demo"), "net.override.app")
        XCTAssertEqual(
            edits.signingTargetIdentifiers(
                mainBundleIdentifier: "com.example.demo",
                nestedBundleIdentifiers: nested, nestedBundlePaths: paths),
            ["net.override.app", "com.example.demo2.widget"])
        edits.infoPlistOverrides = Data()
        XCTAssertEqual(edits.resolvedBundleIdentifier(current: "com.example.demo"), "")
    }

    func testRenameSkipsMalformedNestedBundlesExplicitlyRemoved() throws {
        let app = try makeAppDirectory()
        defer { try? FileManager.default.removeItem(at: app) }
        let nested = app.appendingPathComponent("PlugIns/Broken.appex", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data("not a plist".utf8).write(to: nested.appendingPathComponent("Info.plist"))

        let edits = PackageEditOptions(bundleIdentifier: "org.renamed.app", removePlugins: true)
        XCTAssertEqual(try PackageEditor().apply(edits, to: app), "org.renamed.app")
        XCTAssertFalse(FileManager.default.fileExists(atPath: nested.path))
    }

    func testIconReplacementUsesDeclaredSlots() throws {
        let app = try makeAppDirectory()
        defer { try? FileManager.default.removeItem(at: app) }

        let iconURL = app.appendingPathComponent("AppIcon60x60@2x.png")
        try Data([0x01]).write(to: iconURL)
        let otherURL = app.appendingPathComponent("photo.png")
        try Data([0x02]).write(to: otherURL)

        // A real 1×1 PNG: the editor refuses undecodable payloads, so
        // slot selection is exercised with a valid image.
        let validPNG = Data(
            base64Encoded:
                "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!
        var options = PackageEditOptions()
        options.iconPNG = validPNG
        try PackageEditor().apply(options, to: app)

        XCTAssertEqual(try Data(contentsOf: iconURL), validPNG)
        XCTAssertEqual(
            try Data(contentsOf: otherURL), Data([0x02]),
            "unrelated PNGs are left alone")
    }

    func testLocalizedNameOverride() throws {
        let app = try makeAppDirectory()
        defer { try? FileManager.default.removeItem(at: app) }

        let lproj = app.appendingPathComponent("en.lproj")
        try FileManager.default.createDirectory(at: lproj, withIntermediateDirectories: true)
        let strings = lproj.appendingPathComponent("InfoPlist.strings")
        let original = "\"CFBundleDisplayName\" = \"Old Name\";\n"
        try Data(original.utf8).write(to: strings)

        var options = PackageEditOptions()
        options.displayNameOverrides = ["CFBundleDisplayName": #"New "$1" \ Name"#]
        try PackageEditor().apply(options, to: app)

        let updated = try String(contentsOf: strings, encoding: .utf8)
        XCTAssertTrue(updated.contains(#""CFBundleDisplayName" = "New \"$1\" \\ Name";"#))
    }

    func testLocalizedNameOverrideWithoutLocalizedKeyFallsBackToInfoPlist() throws {
        let app = try makeAppDirectory()
        defer { try? FileManager.default.removeItem(at: app) }

        let lproj = app.appendingPathComponent("en.lproj")
        try FileManager.default.createDirectory(at: lproj, withIntermediateDirectories: true)
        let strings = lproj.appendingPathComponent("InfoPlist.strings")
        let original = #""OtherKey" = "Unrelated";"# + "\n"
        try Data(original.utf8).write(to: strings)

        var options = PackageEditOptions()
        options.displayNameOverrides = ["CFBundleDisplayName": "Fallback Name"]
        XCTAssertNoThrow(try PackageEditor().apply(options, to: app))
        XCTAssertEqual(try String(contentsOf: strings, encoding: .utf8), original)
    }

    // MARK: - DebArchive

    func testDebExtraction() throws {
        let payloadPath = "Library/MobileSubstrate/DynamicLibraries/Tweak.dylib"
        let payload = Data("tweak-bytes".utf8)
        let tar = makeTar([(path: payloadPath, data: payload)])
        let deb = makeAR([
            (name: "debian-binary", content: Data("2.0\n".utf8)),
            (name: "control.tar.gz", content: Data()),
            (name: "data.tar.gz", content: gzip(tar)),
        ])

        let entries = try DebArchive.entries(from: deb)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].path, payloadPath)
        XCTAssertEqual(entries[0].data, payload)
        XCTAssertFalse(entries[0].isDirectory)
    }

    func testDebUnsupportedCompressionIsReported() throws {
        let deb = makeAR([
            (name: "debian-binary", content: Data("2.0\n".utf8)),
            (name: "data.tar.xz", content: Data([0xFD, 0x37])),
        ])
        XCTAssertThrowsError(try DebArchive.entries(from: deb)) { error in
            XCTAssertEqual(
                error as? DebArchive.DebError,
                .unsupportedCompression("xz"))
        }
    }

    func testDebRejectsNonArchive() {
        XCTAssertThrowsError(try DebArchive.entries(from: Data("not a deb".utf8))) { error in
            XCTAssertEqual(error as? DebArchive.DebError, .notAnArchive)
        }
    }

    func testDebDecompressionHonorsOutputLimit() {
        XCTAssertThrowsError(
            try DebArchive.decompress(Data(repeating: 0x41, count: 32), name: "data.tar", maximumOutputBytes: 16)
        ) { error in
            XCTAssertEqual(error as? ZstdDecoder.ZstdError, .outputLimitExceeded)
        }
    }

    func testMachOArchitectureNamesRemainExplicit() throws {
        let image = try MachOImage(data: makeSectionedMachO())
        XCTAssertEqual(image.architectureName, "arm64")
        XCTAssertEqual(MachOImage.architectureName(cpuType: 0x0100000C, cpuSubtype: 2), "arm64e")
        XCTAssertEqual(MachOImage.architectureName(cpuType: 0x01000007, cpuSubtype: 8), "x86_64h")
        XCTAssertEqual(MachOImage.architectureName(cpuType: 0x12345678), "cpu-0x12345678")
        XCTAssertEqual(image.runPaths, [])
    }

    // MARK: - Mach-O load commands

    func testAddAndRemoveLoadDylib() throws {
        var image = try MachOImage(data: makeSectionedMachO())
        let path = "@executable_path/Frameworks/Tweak.dylib"

        try image.addLoadDylib(path)
        try image.addLoadDylib(path)  // idempotent
        XCTAssertEqual(image.dylibLoadPaths, [path])

        // Survives a re-parse of the written bytes.
        var reparsed = try MachOImage(data: image.data)
        XCTAssertEqual(reparsed.dylibLoadPaths, [path])
        XCTAssertEqual(
            reparsed.textSegmentRange, 0..<0x1000,
            "section bounds untouched by the new command")

        let removed = reparsed.removeLoadDylib(matching: [path])
        XCTAssertEqual(removed, 1)
        XCTAssertEqual(reparsed.dylibLoadPaths, [])
        let final = try MachOImage(data: reparsed.data)
        XCTAssertEqual(final.dylibLoadPaths, [])
        XCTAssertEqual(final.textSegmentRange, 0..<0x1000)
    }

    func testRewriteInstallNameGrowsIntoPadding() throws {
        var image = try MachOImage(data: makeSectionedMachO())
        try image.addLoadDylib("@rpath/A")

        let shortToLong = image.rewriteInstallName(
            from: "@rpath/A",
            to: "/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate")
        XCTAssertTrue(shortToLong)

        let long = "/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate"
        var reparsed = try MachOImage(data: image.data)
        XCTAssertEqual(reparsed.dylibLoadPaths, [long])

        XCTAssertTrue(
            reparsed.rewriteInstallName(
                from: long, to: "@rpath/CydiaSubstrate.framework/CydiaSubstrate"))
        XCTAssertEqual(
            try MachOImage(data: reparsed.data).dylibLoadPaths,
            ["@rpath/CydiaSubstrate.framework/CydiaSubstrate"])
    }

    // MARK: - PackageInjector

    func testInjectDylibIntoAppBundle() throws {
        let app = try makeAppDirectory()
        defer { try? FileManager.default.removeItem(at: app) }

        // The bundle needs a real Mach-O executable for Bundle and the
        // injector to find.
        let executable = app.appendingPathComponent("Demo")
        try makeSectionedMachO().write(to: executable)

        let payloadDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("inject-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: payloadDir,
            withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: payloadDir) }
        let payload = payloadDir.appendingPathComponent("Tweak.dylib")
        try makeSectionedMachO(fileType: 6).write(to: payload)

        let injected = try PackageInjector().inject(payloads: [payload], into: app)
        XCTAssertEqual(injected, ["Tweak.dylib"])

        let copied = app.appendingPathComponent("Frameworks/Tweak.dylib")
        XCTAssertTrue(FileManager.default.fileExists(atPath: copied.path))

        let linked = try MachOImage(data: Data(contentsOf: executable))
        XCTAssertEqual(
            linked.dylibLoadPaths,
            ["@executable_path/Frameworks/Tweak.dylib"])
    }

    func testSigningLayerDylibInjectorUsesTransactionalPackageInjection() throws {
        let app = try makeAppDirectory()
        defer { try? FileManager.default.removeItem(at: app) }
        let executable = app.appendingPathComponent("Demo")
        try makeSectionedMachO().write(to: executable)

        let payloadDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("signing-inject-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: payloadDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: payloadDirectory) }
        let payload = payloadDirectory.appendingPathComponent("SigningTweak.dylib")
        try makeSectionedMachO(fileType: 6).write(to: payload)

        let review = try DylibInjector.review(payloads: [payload], into: app)
        XCTAssertTrue(review.canInject)
        XCTAssertEqual(
            try DylibInjector.inject(payloads: [payload], into: app),
            ["SigningTweak.dylib"])

        let linked = try MachOImage(data: Data(contentsOf: executable))
        XCTAssertEqual(
            linked.dylibLoadPaths,
            ["@executable_path/Frameworks/SigningTweak.dylib"])
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: app.appendingPathComponent("Frameworks/SigningTweak.dylib").path))
    }

    func testInjectionCollisionLeavesSourceBundleUnchanged() throws {
        let app = try makeAppDirectory()
        defer { try? FileManager.default.removeItem(at: app) }
        let executable = app.appendingPathComponent("Demo")
        let executableBytes = makeSectionedMachO()
        try executableBytes.write(to: executable)
        let frameworks = app.appendingPathComponent("Frameworks", isDirectory: true)
        try FileManager.default.createDirectory(at: frameworks, withIntermediateDirectories: true)
        let existing = frameworks.appendingPathComponent("Tweak.dylib")
        let originalPayloadAtDestination = Data("keep existing payload".utf8)
        try originalPayloadAtDestination.write(to: existing)

        let payloadDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("inject-collision-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: payloadDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: payloadDir) }
        let payload = payloadDir.appendingPathComponent("Tweak.dylib")
        try makeSectionedMachO(fileType: 6).write(to: payload)

        let review = try PackageInjector().review(payloads: [payload], into: app)
        XCTAssertFalse(review.canInject)
        XCTAssertTrue(review.blockers.contains { $0.contains("already exists") })
        XCTAssertThrowsError(try PackageInjector().inject(payloads: [payload], into: app))
        XCTAssertEqual(try Data(contentsOf: executable), executableBytes)
        XCTAssertEqual(try Data(contentsOf: existing), originalPayloadAtDestination)
    }

    func testCancelledInjectionLeavesSourceBundleUnchanged() async throws {
        let app = try makeAppDirectory()
        defer { try? FileManager.default.removeItem(at: app) }
        let executable = app.appendingPathComponent("Demo")
        let originalExecutable = makeSectionedMachO()
        try originalExecutable.write(to: executable)
        let payloadDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("inject-cancel-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: payloadDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: payloadDirectory) }
        let payload = payloadDirectory.appendingPathComponent("Tweak.dylib")
        try makeSectionedMachO(fileType: 6).write(to: payload)

        let cancelled = await Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                try PackageInjector().inject(payloads: [payload], into: app)
                return false
            } catch is CancellationError {
                return true
            } catch {
                return false
            }
        }.value

        XCTAssertTrue(cancelled)
        XCTAssertEqual(try Data(contentsOf: executable), originalExecutable)
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: app.appendingPathComponent("Frameworks/Tweak.dylib").path))
    }

    func testInjectionReviewWarnsAboutUnresolvedDylibDependencies() throws {
        let app = try makeAppDirectory()
        defer { try? FileManager.default.removeItem(at: app) }
        try makeSectionedMachO().write(to: app.appendingPathComponent("Demo"))
        let payloadDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("inject-dependency-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: payloadDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: payloadDirectory) }
        let payload = payloadDirectory.appendingPathComponent("Tweak.dylib")
        var image = try MachOImage(data: makeSectionedMachO(fileType: 6))
        try image.addLoadDylib("@rpath/Missing.dylib")
        try image.data.write(to: payload)

        let review = try PackageInjector().review(payloads: [payload], into: app)
        XCTAssertTrue(review.canInject)
        XCTAssertEqual(review.blockers, [])
        XCTAssertTrue(review.dependencyWarnings.contains { $0.contains("@rpath/Missing.dylib") })
    }

    func testRPathInjectionRequiresMatchingRunPathBeforeChanges() throws {
        let app = try makeAppDirectory()
        defer { try? FileManager.default.removeItem(at: app) }
        let executable = app.appendingPathComponent("Demo")
        let executableBytes = makeSectionedMachO()
        try executableBytes.write(to: executable)
        let payloadDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("inject-rpath-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: payloadDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: payloadDir) }
        let payload = payloadDir.appendingPathComponent("Tweak.dylib")
        try makeSectionedMachO(fileType: 6).write(to: payload)

        XCTAssertThrowsError(
            try PackageInjector(options: InjectionOptions(loadPath: .rpath))
                .inject(payloads: [payload], into: app)
        ) { error in
            guard let injectionError = error as? PackageInjector.InjectionError,
                case .missingRunPath = injectionError
            else {
                return XCTFail("unexpected error: \(error)")
            }
        }
        XCTAssertEqual(try Data(contentsOf: executable), executableBytes)
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: app.appendingPathComponent("Frameworks/Tweak.dylib").path))
    }

    func testFrameworkInjectionRespectsRootPlacement() throws {
        let app = try makeAppDirectory()
        defer { try? FileManager.default.removeItem(at: app) }
        try makeSectionedMachO().write(to: app.appendingPathComponent("Demo"))
        let frameworkDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Tweak-\(UUID().uuidString).framework", isDirectory: true)
        let frameworkName = frameworkDirectory.lastPathComponent
        try FileManager.default.createDirectory(at: frameworkDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: frameworkDirectory) }
        let frameworkPlist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0"><dict>
              <key>CFBundleIdentifier</key><string>com.example.tweak</string>
              <key>CFBundleExecutable</key><string>Tweak</string>
              <key>CFBundlePackageType</key><string>FMWK</string>
            </dict></plist>
            """
        try Data(frameworkPlist.utf8).write(to: frameworkDirectory.appendingPathComponent("Info.plist"))
        try makeSectionedMachO(fileType: 6).write(to: frameworkDirectory.appendingPathComponent("Tweak"))

        try PackageInjector(options: InjectionOptions(folder: .root))
            .inject(payloads: [frameworkDirectory], into: app)
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: app.appendingPathComponent(frameworkName).appendingPathComponent("Tweak").path))
        let linked = try MachOImage(data: Data(contentsOf: app.appendingPathComponent("Demo")))
        XCTAssertTrue(
            linked.dylibLoadPaths.contains(
                "@executable_path/\(frameworkDirectory.lastPathComponent)/Tweak"))
    }

    func testNestedExtensionInjectionUsesActualBundleRelativePath() throws {
        let app = try makeAppDirectory()
        defer { try? FileManager.default.removeItem(at: app) }
        try makeSectionedMachO().write(to: app.appendingPathComponent("Demo"))
        let extensionDirectory = app.appendingPathComponent("PlugIns/Widget.appex", isDirectory: true)
        try FileManager.default.createDirectory(at: extensionDirectory, withIntermediateDirectories: true)
        let extensionPlist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0"><dict>
              <key>CFBundleIdentifier</key><string>com.example.demo.widget</string>
              <key>CFBundleExecutable</key><string>Widget</string>
            </dict></plist>
            """
        try Data(extensionPlist.utf8).write(to: extensionDirectory.appendingPathComponent("Info.plist"))
        let extensionExecutable = extensionDirectory.appendingPathComponent("Widget")
        try makeSectionedMachO().write(to: extensionExecutable)
        let payloadDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("inject-extension-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: payloadDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: payloadDirectory) }
        let payload = payloadDirectory.appendingPathComponent("Tweak.dylib")
        try makeSectionedMachO(fileType: 6).write(to: payload)

        try PackageInjector(options: InjectionOptions(folder: .root, injectIntoExtensions: true))
            .inject(payloads: [payload], into: app)
        let linkedExtension = try MachOImage(data: Data(contentsOf: extensionExecutable))
        XCTAssertEqual(linkedExtension.dylibLoadPaths, ["@executable_path/../../Tweak.dylib"])
    }

    func testInjectionCanTargetMultipleExistingExtensions() throws {
        let app = try makeAppDirectory()
        defer { try? FileManager.default.removeItem(at: app) }
        let extensionNames = ["Widget", "Share"]
        var extensionExecutables: [URL] = []
        for name in extensionNames {
            let directory = app.appendingPathComponent(
                "PlugIns/\(name).appex", isDirectory: true)
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true)
            let plist = """
                <?xml version="1.0" encoding="UTF-8"?>
                <plist version="1.0"><dict>
                  <key>CFBundleIdentifier</key><string>com.example.demo.\(name.lowercased())</string>
                  <key>CFBundleExecutable</key><string>\(name)</string>
                </dict></plist>
                """
            try Data(plist.utf8).write(to: directory.appendingPathComponent("Info.plist"))
            let executable = directory.appendingPathComponent(name)
            try makeSectionedMachO().write(to: executable)
            extensionExecutables.append(executable)
        }

        let payloadDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("inject-multi-extension-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: payloadDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: payloadDirectory) }
        let payload = payloadDirectory.appendingPathComponent("SharedTweak.dylib")
        try makeSectionedMachO(fileType: 6).write(to: payload)

        let review = try PackageInjector(
            options: InjectionOptions(folder: .root, injectIntoExtensions: true)
        ).review(payloads: [payload], into: app)
        XCTAssertTrue(review.canInject, "\(review.blockers)")
        try PackageInjector(
            options: InjectionOptions(folder: .root, injectIntoExtensions: true)
        ).inject(payloads: [payload], into: app)

        for executable in extensionExecutables {
            let image = try MachOImage(data: Data(contentsOf: executable))
            XCTAssertEqual(image.dylibLoadPaths, ["@executable_path/../../SharedTweak.dylib"])
        }
    }

    func testAppExtensionPayloadIsPlacedInPlugInsWithoutDylibLinking() throws {
        let app = try makeAppDirectory()
        defer { try? FileManager.default.removeItem(at: app) }
        let payloadDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("inject-appex-\(UUID().uuidString).appex", isDirectory: true)
        try FileManager.default.createDirectory(at: payloadDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: payloadDirectory) }

        let info = try PropertyListSerialization.data(
            fromPropertyList: [
                "CFBundleIdentifier": "com.example.demo.share",
                "CFBundlePackageType": "XPC!",
                "CFBundleExecutable": "Share",
                "NSExtension": ["NSExtensionPointIdentifier": "com.apple.share-services"],
            ],
            format: .xml, options: 0)
        try info.write(to: payloadDirectory.appendingPathComponent("Info.plist"))
        try makeSectionedMachO(fileType: 2).write(to: payloadDirectory.appendingPathComponent("Share"))

        let review = try PackageInjector().review(payloads: [payloadDirectory], into: app)
        XCTAssertTrue(review.canInject, "\(review.blockers)")
        XCTAssertTrue(review.dependencyWarnings.contains { $0.contains("own matching provisioning profile") })

        let changes = try PackageInjector().inject(payloads: [payloadDirectory], into: app)
        let installed = app.appendingPathComponent("PlugIns/\(payloadDirectory.lastPathComponent)", isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: installed.appendingPathComponent("Share").path))
        XCTAssertTrue(changes.contains { $0.contains("embedded extension") })
        let main = try MachOImage(data: Data(contentsOf: app.appendingPathComponent("Demo")))
        XCTAssertTrue(main.dylibLoadPaths.isEmpty, "An .appex is embedded, never linked as a dylib")
    }

    func testAppExtensionPayloadMustBelongToHostBundleIdentifier() throws {
        let app = try makeAppDirectory()
        defer { try? FileManager.default.removeItem(at: app) }
        let payload = FileManager.default.temporaryDirectory
            .appendingPathComponent("Foreign.appex", isDirectory: true)
        try FileManager.default.createDirectory(at: payload, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: payload) }
        let info = try PropertyListSerialization.data(
            fromPropertyList: [
                "CFBundleIdentifier": "org.foreign.share",
                "CFBundlePackageType": "XPC!",
                "CFBundleExecutable": "Share",
                "NSExtension": ["NSExtensionPointIdentifier": "com.apple.share-services"],
            ],
            format: .xml, options: 0)
        try info.write(to: payload.appendingPathComponent("Info.plist"))
        try makeSectionedMachO(fileType: 2).write(to: payload.appendingPathComponent("Share"))

        let review = try PackageInjector().review(payloads: [payload], into: app)
        XCTAssertFalse(review.canInject)
        XCTAssertTrue(review.blockers.contains { $0.contains("compatible") })
    }

    func testCustomInjectionPathAndPerPayloadOverride() throws {
        let app = try makeAppDirectory()
        defer { try? FileManager.default.removeItem(at: app) }
        let payloadDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("inject-custom-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: payloadDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: payloadDirectory) }
        let payload = payloadDirectory.appendingPathComponent("CustomTweak.dylib")
        try makeSectionedMachO(fileType: 6).write(to: payload)

        let injector = PackageInjector(
            options: InjectionOptions(
                folder: .custom,
                customRelativePath: "Frameworks/Injected",
                customPathsByPayload: ["CustomTweak.dylib": "Library/CustomTweaks"]))
        let review = try injector.review(payloads: [payload], into: app)
        XCTAssertTrue(review.canInject, "\(review.blockers)")
        try injector.inject(payloads: [payload], into: app)

        let installed = app.appendingPathComponent("Library/CustomTweaks/CustomTweak.dylib")
        XCTAssertTrue(FileManager.default.fileExists(atPath: installed.path))
        let linked = try MachOImage(data: Data(contentsOf: app.appendingPathComponent("Demo")))
        XCTAssertEqual(linked.dylibLoadPaths, ["@executable_path/Library/CustomTweaks/CustomTweak.dylib"])
    }

    func testCustomInjectionPathRejectsTraversal() throws {
        let app = try makeAppDirectory()
        defer { try? FileManager.default.removeItem(at: app) }
        let payloadDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("inject-unsafe-custom-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: payloadDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: payloadDirectory) }
        let payload = payloadDirectory.appendingPathComponent("Tweak.dylib")
        try makeSectionedMachO(fileType: 6).write(to: payload)

        let injector = PackageInjector(
            options: InjectionOptions(
                folder: .custom, customRelativePath: "../outside"))
        XCTAssertThrowsError(try injector.review(payloads: [payload], into: app))
    }

    func testDebInjectsAppExtensionPayloadIntoPlugIns() throws {
        let app = try makeAppDirectory()
        defer { try? FileManager.default.removeItem(at: app) }
        let extensionInfo = try PropertyListSerialization.data(
            fromPropertyList: [
                "CFBundleIdentifier": "com.example.demo.share",
                "CFBundlePackageType": "XPC!",
                "CFBundleExecutable": "Share",
                "NSExtension": ["NSExtensionPointIdentifier": "com.apple.share-services"],
            ],
            format: .xml, options: 0)
        let control = makeTar([
            (path: "./control", data: Data("Package: sample-extension\nVersion: 1.0\nArchitecture: iphoneos-arm64\n".utf8))
        ])
        let data = makeTar([
            (path: "Library/Extensions/Share.appex/Info.plist", data: extensionInfo),
            (path: "Library/Extensions/Share.appex/Share", data: makeSectionedMachO(fileType: 2)),
        ])
        let deb = makeAR([
            (name: "debian-binary", content: Data("2.0\n".utf8)),
            (name: "control.tar.gz", content: gzip(control)),
            (name: "data.tar.gz", content: gzip(data)),
        ])
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("deb-appex-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let package = directory.appendingPathComponent("sample.deb")
        try deb.write(to: package)

        let injector = PackageInjector()
        let review = try injector.review(payloads: [package], into: app)
        XCTAssertTrue(review.canInject, "\(review.blockers)")
        try injector.inject(payloads: [package], into: app)
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: app.appendingPathComponent("PlugIns/Share.appex/Share").path))
    }

    func testPerPayloadExtensionTargetingLinksOnlySelectedExtension() throws {
        let app = try makeAppDirectory()
        defer { try? FileManager.default.removeItem(at: app) }
        var executables: [String: URL] = [:]
        for name in ["Widget", "Share"] {
            let directory = app.appendingPathComponent("PlugIns/\(name).appex", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let info = try PropertyListSerialization.data(
                fromPropertyList: [
                    "CFBundleIdentifier": "com.example.demo.\(name.lowercased())",
                    "CFBundlePackageType": "XPC!",
                    "CFBundleExecutable": name,
                    "NSExtension": ["NSExtensionPointIdentifier": "com.apple.\(name.lowercased())"],
                ],
                format: .xml, options: 0)
            try info.write(to: directory.appendingPathComponent("Info.plist"))
            let executable = directory.appendingPathComponent(name)
            try makeSectionedMachO().write(to: executable)
            executables[name] = executable
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("inject-targeted-extension-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let payload = directory.appendingPathComponent("Targeted.dylib")
        try makeSectionedMachO(fileType: 6).write(to: payload)

        let injector = PackageInjector(
            options: InjectionOptions(
                folder: .root,
                injectIntoExtensions: true,
                extensionTargetsByPayload: ["Targeted.dylib": ["Widget.appex"]]))
        let review = try injector.review(payloads: [payload], into: app)
        XCTAssertTrue(review.canInject, "\(review.blockers)")
        try injector.inject(payloads: [payload], into: app)

        XCTAssertEqual(
            try MachOImage(data: Data(contentsOf: try XCTUnwrap(executables["Widget"]))).dylibLoadPaths,
            ["@executable_path/../../Targeted.dylib"])
        XCTAssertTrue(
            try MachOImage(data: Data(contentsOf: try XCTUnwrap(executables["Share"]))).dylibLoadPaths.isEmpty)
    }

    func testDisabledPayloadIsRetainedInSelectionButNotInjected() throws {
        let app = try makeAppDirectory()
        defer { try? FileManager.default.removeItem(at: app) }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("inject-disabled-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let payload = directory.appendingPathComponent("Disabled.dylib")
        try makeSectionedMachO(fileType: 6).write(to: payload)
        let original = try Data(contentsOf: app.appendingPathComponent("Demo"))

        let changes = try PackageInjector(
            options: InjectionOptions(
                disabledPayloadNames: ["Disabled.dylib"])
        )
        .inject(payloads: [payload], into: app)

        XCTAssertTrue(changes.isEmpty)
        XCTAssertEqual(try Data(contentsOf: app.appendingPathComponent("Demo")), original)
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: app.appendingPathComponent("Frameworks/Disabled.dylib").path))
    }

    func testDebInjectsFrameworkAndResourceBundlePayloadTrees() throws {
        let app = try makeAppDirectory()
        defer { try? FileManager.default.removeItem(at: app) }

        let frameworkInfo = try PropertyListSerialization.data(
            fromPropertyList: [
                "CFBundleIdentifier": "com.example.extra",
                "CFBundlePackageType": "FMWK",
                "CFBundleExecutable": "Extra",
            ],
            format: .xml, options: 0)
        let bundleInfo = try PropertyListSerialization.data(
            fromPropertyList: [
                "CFBundleIdentifier": "com.example.resources",
                "CFBundlePackageType": "BNDL",
            ],
            format: .xml, options: 0)
        let control = makeTar([
            (path: "./control", data: Data("Package: sample-tweak\nVersion: 1.0\nArchitecture: iphoneos-arm64\n".utf8))
        ])
        let data = makeTar([
            (path: "Library/Frameworks/Extra.framework/Info.plist", data: frameworkInfo),
            (path: "Library/Frameworks/Extra.framework/Extra", data: makeSectionedMachO(fileType: 6)),
            (path: "Library/Resources/Locale.bundle/Info.plist", data: bundleInfo),
            (path: "Library/Resources/Locale.bundle/strings.data", data: Data("resources".utf8)),
        ])
        let deb = makeAR([
            (name: "debian-binary", content: Data("2.0\n".utf8)),
            (name: "control.tar.gz", content: gzip(control)),
            (name: "data.tar.gz", content: gzip(data)),
        ])
        let payloadDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("deb-bundle-payload-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: payloadDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: payloadDirectory) }
        let package = payloadDirectory.appendingPathComponent("sample.deb")
        try deb.write(to: package)

        let injector = PackageInjector()
        let review = try injector.review(payloads: [package], into: app)
        XCTAssertTrue(review.canInject, "\(review.blockers)")
        XCTAssertTrue(review.payloadArchitectures.contains { $0.contains("Extra.framework") })
        let changes = try injector.inject(payloads: [package], into: app)
        XCTAssertTrue(changes.contains("Extra.framework"))
        XCTAssertTrue(changes.contains("resource bundle: Locale.bundle"))

        let linked = try MachOImage(
            data: Data(contentsOf: app.appendingPathComponent("Demo")))
        XCTAssertTrue(linked.dylibLoadPaths.contains("@executable_path/Frameworks/Extra.framework/Extra"))
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: app.appendingPathComponent("Frameworks/Locale.bundle/strings.data").path))
    }

    // MARK: - OCSP

    func testCertIDAndRequestStructure() throws {
        let certID = OCSPCore.certID(
            issuerNameHash: Data(repeating: 1, count: 20),
            issuerKeyHash: Data(repeating: 2, count: 20),
            serial: Data([0x7F]))
        var idReader = DERReader(data: certID)
        let idSeq = try XCTUnwrap(idReader.next())
        XCTAssertTrue(idSeq.isSequence)
        var idNested = idReader.nested(idSeq)
        let idParts = try idNested.all()
        XCTAssertEqual(idParts.count, 4)
        XCTAssertTrue(idParts[0].isSequence, "hash algorithm")
        XCTAssertEqual(idParts[1].content(in: certID), Data(repeating: 1, count: 20))
        XCTAssertEqual(idParts[2].content(in: certID), Data(repeating: 2, count: 20))
        XCTAssertEqual(idParts[3].content(in: certID), Data([0x7F]))

        let request = OCSPCore.request(certID: certID)
        var requestReader = DERReader(data: request)
        let top = try XCTUnwrap(requestReader.next())
        var requestNested = requestReader.nested(top)
        XCTAssertEqual(
            try requestNested.all().count, 1,
            "tbsRequest holds one requestList")
    }

    func testParseOCSPGoodResponse() throws {
        let serial = Data([0x2A])
        let response = makeOCSPResponse(serial: serial, statusTag: 0x80, statusContent: Data())
        let parsed = try OCSPCore.parse(response: response, serial: serial)
        XCTAssertEqual(parsed.responseStatus, 0)
        XCTAssertEqual(parsed.certStatus, .good)
        XCTAssertNotNil(parsed.producedAt, "GeneralizedTime parses")
        XCTAssertNotNil(parsed.thisUpdate)
        XCTAssertNotNil(parsed.tbsResponseData)
        XCTAssertEqual(parsed.signatureAlgorithmOID, "1.2.840.113549.1.1.11")
        XCTAssertNotNil(parsed.signature)
    }

    func testParseOCSPRevokedResponse() throws {
        let serial = Data([0x2A])
        let revokedTime = DERBuilder.wrapped(
            tag: 0x18,
            content: Data("250601120000Z".utf8))
        let reason = DERBuilder.wrapped(
            tag: 0xA0,
            content: DERBuilder.wrapped(
                tag: 0x0A,
                content: Data([1])))
        let response = makeOCSPResponse(
            serial: serial, statusTag: 0xA1,
            statusContent: revokedTime + reason)
        let parsed = try OCSPCore.parse(response: response, serial: serial)
        guard case .revoked(let date, let reasonCode) = try XCTUnwrap(parsed.certStatus) else {
            return XCTFail("expected revoked")
        }
        XCTAssertNotNil(date)
        XCTAssertEqual(reasonCode, 1)
        XCTAssertEqual(RevocationStatus.reasonName(reasonCode), "Key compromise")
    }

    func testParseOCSPMismatchedSerialIsNotMatched() throws {
        let response = makeOCSPResponse(
            serial: Data([0x99]), statusTag: 0x80,
            statusContent: Data())
        let parsed = try OCSPCore.parse(response: response, serial: Data([0x2A]))
        XCTAssertEqual(parsed.responseStatus, 0)
        XCTAssertNil(parsed.certStatus, "a different serial is not this certificate")
    }

    func testX509CertificateParsesOCSPInformation() throws {
        let der = makeCertificate(
            serial: Data([0x01, 0x02]),
            commonName: "Leaf Identity",
            ocspURL: "http://ocsp.example.test",
            authorityKeyID: Data(repeating: 0x5A, count: 20))
        let certificate = try X509Certificate(der: der)

        XCTAssertEqual(certificate.serial, Data([0x01, 0x02]))
        XCTAssertEqual(certificate.commonName, "Leaf Identity")
        XCTAssertEqual(
            certificate.ocspURLs.first?.absoluteString,
            "http://ocsp.example.test")
        XCTAssertEqual(certificate.authorityKeyID, Data(repeating: 0x5A, count: 20))
        XCTAssertNotNil(certificate.notAfter, "validity time parses")
        XCTAssertEqual(certificate.issuerNameHash.count, 20)
        XCTAssertEqual(certificate.keyHash.count, 20)
    }

    func testRevocationCheckerAsksTheCertificateResponder() async throws {
        let der = makeCertificate(
            serial: Data([0x07]),
            commonName: "Leaf Identity",
            ocspURL: "http://ocsp.example.test",
            authorityKeyID: Data(repeating: 0x33, count: 20))
        let crafted = makeOCSPResponse(
            serial: Data([0x07]), statusTag: 0x80,
            statusContent: Data())

        let transport: (URLRequest) async throws -> (Data, URLResponse) = { request in
            XCTAssertEqual(request.url?.absoluteString, "http://ocsp.example.test")
            XCTAssertEqual(
                request.value(forHTTPHeaderField: "Content-Type"),
                "application/ocsp-request")
            return (
                crafted,
                HTTPURLResponse(
                    url: request.url!,
                    statusCode: 200, httpVersion: nil,
                    headerFields: nil)!
            )
        }

        let status = await CertificateRevocationChecker.check(
            certificateDER: der, transport: transport)
        // The fixture is current but carries no trusted responder certificate;
        // it must not be accepted as a good revocation answer.
        XCTAssertEqual(status.state, .couldntCheck)
        XCTAssertNil(status.responderURL)
        XCTAssertTrue(status.detail?.contains("could not be verified") == true)
    }

    func testVerifiedOCSPStatusIsBoundToExactCertificate() {
        let certificate = Data("certificate-a".utf8)
        let status = RevocationStatus(
            state: .valid, producedAt: Date(),
            certificateFingerprint: Data(SHA256.hash(data: certificate)),
            signatureVerified: true)
        XCTAssertTrue(status.isFreshVerifiedGood(for: certificate))
        XCTAssertFalse(status.isFreshVerifiedGood(for: Data("certificate-b".utf8)))
    }

    func testRevocationCheckerRejectsStaleResponse() async throws {
        let der = makeCertificate(
            serial: Data([0x08]),
            commonName: "Leaf Identity",
            ocspURL: "http://ocsp.example.test",
            authorityKeyID: Data(repeating: 0x33, count: 20))
        let stale = makeOCSPResponse(
            serial: Data([0x08]), statusTag: 0x80,
            statusContent: Data(),
            timestamp: Date().addingTimeInterval(-5 * 86_400))
        let transport: (URLRequest) async throws -> (Data, URLResponse) = { request in
            (
                stale,
                HTTPURLResponse(
                    url: request.url!, statusCode: 200,
                    httpVersion: nil, headerFields: nil)!
            )
        }
        let status = await CertificateRevocationChecker.check(
            certificateDER: der, transport: transport)
        XCTAssertEqual(status.state, .couldntCheck)
        XCTAssertTrue(status.detail?.contains("stale") == true)
    }

    // MARK: - Fixture helpers

    private func makeAppDirectory() throws -> URL {
        let app = FileManager.default.temporaryDirectory
            .appendingPathComponent("Demo-\(UUID().uuidString).app", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let plist = """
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
        try Data(plist.utf8).write(to: app.appendingPathComponent("Info.plist"))
        try Data().write(to: app.appendingPathComponent("embedded.mobileprovision"))
        return app
    }

    private func readPlist(_ app: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: app.appendingPathComponent("Info.plist"))
        return try XCTUnwrap(
            PropertyListSerialization.propertyList(
                from: data,
                format: nil)
                as? [String: Any])
    }

    /// A 64-bit executable with one `__TEXT` section at offset 400, leaving
    /// padding after the command table for new load commands.
    private func makeSectionedMachO(fileType: UInt32 = 2) -> Data {
        var data = Data([0xCF, 0xFA, 0xED, 0xFE])
        data.appendUInt32(0x0100000C)  // cputype arm64
        data.appendUInt32(0)  // cpusubtype
        data.appendUInt32(fileType)  // MH_EXECUTE or MH_DYLIB
        data.appendUInt32(1)  // ncmds
        data.appendUInt32(152)  // sizeofcmds: segment 72 + section 80
        data.appendUInt32(0)  // flags
        data.appendUInt32(0)  // reserved

        // LC_SEGMENT_64 __TEXT with one section.
        data.appendUInt32(0x19)
        data.appendUInt32(152)
        data.append(padded(name: "__TEXT", length: 16))
        data.appendUInt32(0); data.appendUInt32(0)  // vmaddr
        data.appendUInt32(0); data.appendUInt32(0x1000)  // vmsize
        data.appendUInt32(0); data.appendUInt32(0)  // fileoff
        data.appendUInt32(0x1000); data.appendUInt32(0)  // filesize
        data.appendUInt32(7)  // maxprot
        data.appendUInt32(5)  // initprot
        data.appendUInt32(1)  // nsects
        data.appendUInt32(0)  // flags

        data.append(padded(name: "__text", length: 16))
        data.append(padded(name: "__TEXT", length: 16))
        data.appendUInt32(0x100); data.appendUInt32(0)  // addr
        data.appendUInt32(0x40); data.appendUInt32(0)  // size
        data.appendUInt32(400)  // offset
        data.appendUInt32(0)  // align
        data.appendUInt32(0)  // reloff
        data.appendUInt32(0)  // nreloc
        data.appendUInt32(0)  // flags
        data.appendUInt32(0)  // reserved1
        data.appendUInt32(0)  // reserved2
        data.appendUInt32(0)  // reserved3

        while data.count < 400 { data.append(0) }
        data.append(Data(repeating: 0xC3, count: 64))
        return data
    }

    private func padded(name: String, length: Int) -> Data {
        var bytes = Data(name.utf8)
        while bytes.count < length { bytes.append(0) }
        return Data(bytes.prefix(length))
    }

    private func makeAR(_ members: [(name: String, content: Data)]) -> Data {
        func field(_ text: String, _ length: Int) -> Data {
            var bytes = Data(text.utf8)
            while bytes.count < length { bytes.append(0x20) }
            return Data(bytes.prefix(length))
        }
        var out = Data("!<arch>\n".utf8)
        for member in members {
            out.append(field(member.name + "/", 16))
            out.append(field("0", 12))
            out.append(field("0", 6))
            out.append(field("0", 6))
            out.append(field("100644", 8))
            out.append(field(String(member.content.count), 10))
            out.append(Data([0x60, 0x0A]))
            out.append(member.content)
            if member.content.count % 2 == 1 { out.append(0x20) }
        }
        return out
    }

    private func makeTar(_ entries: [(path: String, data: Data)]) -> Data {
        func octal(_ value: Int, _ length: Int) -> Data {
            var text = String(value, radix: 8)
            while text.count < length - 1 { text = "0" + text }
            return Data((text + "\0").utf8)
        }
        var out = Data()
        for entry in entries {
            var header = Data(repeating: 0, count: 512)
            func write(_ bytes: Data, at offset: Int) {
                for (index, byte) in bytes.enumerated() where offset + index < 512 {
                    header[offset + index] = byte
                }
            }
            write(Data(entry.path.utf8), at: 0)
            write(Data("0000644\0".utf8), at: 100)
            write(Data("0000000\0".utf8), at: 108)
            write(Data("0000000\0".utf8), at: 116)
            write(octal(entry.data.count, 12), at: 124)
            write(octal(0, 12), at: 136)
            write(Data("        ".utf8), at: 148)  // checksum placeholder
            write(Data("0".utf8), at: 156)
            write(Data("ustar\0".utf8), at: 257)
            write(Data("00".utf8), at: 263)

            let checksum = header.reduce(0) { $0 + Int($1) }
            var chk = String(checksum, radix: 8)
            while chk.count < 6 { chk = "0" + chk }
            write(Data((chk + "\0 ").utf8), at: 148)

            out.append(header)
            out.append(entry.data)
            let padding = (512 - (entry.data.count % 512)) % 512
            out.append(Data(repeating: 0, count: padding))
        }
        out.append(Data(repeating: 0, count: 1024))
        return out
    }

    private func gzip(_ payload: Data) -> Data {
        var out = Data([0x1F, 0x8B, 0x08, 0x00])
        out.append(Data([0, 0, 0, 0]))  // mtime
        out.append(Data([0x00, 0x03]))  // xfl, os
        out.append(DeflateEncoder.compress(payload))
        out.appendUInt32(CRC32.checksum(payload))
        out.appendUInt32(UInt32(payload.count))
        return out
    }

    /// Builds a minimal certificate carrying an AIA OCSP URL and an
    /// authority key identifier.
    private func makeCertificate(
        serial: Data, commonName: String,
        ocspURL: String, authorityKeyID: Data
    ) -> Data {
        func name(_ common: String) -> Data {
            var rdn = DERBuilder()
            var attribute = DERBuilder()
            attribute.appendOID("2.5.4.3")
            attribute.appendTLV(tag: 0x0C, content: Data(common.utf8))
            rdn.appendTLV(
                tag: 0x31,
                content: DERBuilder.wrapped(
                    tag: 0x30,
                    content: attribute.data))
            return DERBuilder.wrapped(tag: 0x30, content: rdn.data)
        }

        var algorithm = DERBuilder()
        algorithm.appendOID("1.2.840.113549.1.1.11")
        algorithm.appendTLV(tag: 0x05, content: Data())
        let signatureAlgorithm = DERBuilder.wrapped(tag: 0x30, content: algorithm.data)

        var validity = DERBuilder()
        validity.appendTLV(tag: 0x17, content: Data("240101000000Z".utf8))
        validity.appendTLV(tag: 0x17, content: Data("340101000000Z".utf8))

        var spkiAlgorithm = DERBuilder()
        spkiAlgorithm.appendOID("1.2.840.113549.1.1.1")
        spkiAlgorithm.appendTLV(tag: 0x05, content: Data())
        var spki = DERBuilder()
        spki.appendTLV(tag: 0x30, content: spkiAlgorithm.data)
        spki.appendTLV(tag: 0x03, content: Data([0x00]) + Data(repeating: 0xAA, count: 16))

        // authorityInfoAccess: OCSP responder URL.
        var ocspMethod = DERBuilder()
        ocspMethod.appendOID("1.3.6.1.5.5.7.48.1")
        ocspMethod.appendTLV(tag: 0x86, content: Data(ocspURL.utf8))
        var aia = DERBuilder()
        aia.appendTLV(tag: 0x30, content: ocspMethod.data)
        var aiaExtension = DERBuilder()
        aiaExtension.appendOID("1.3.6.1.5.5.7.1.1")
        aiaExtension.appendTLV(
            tag: 0x04,
            content: DERBuilder.wrapped(
                tag: 0x30,
                content: aia.data))

        // authorityKeyIdentifier: [0] key identifier.
        var akiContent = DERBuilder()
        akiContent.appendTLV(tag: 0x80, content: authorityKeyID)
        var akiExtension = DERBuilder()
        akiExtension.appendOID("2.5.29.35")
        akiExtension.appendTLV(
            tag: 0x04,
            content: DERBuilder.wrapped(
                tag: 0x30,
                content: akiContent.data))

        var extensions = DERBuilder()
        extensions.appendTLV(
            tag: 0x30,
            content: DERBuilder.wrapped(
                tag: 0x30,
                content: aiaExtension.data)
                + DERBuilder.wrapped(tag: 0x30, content: akiExtension.data))
        var extensionWrapper = DERBuilder()
        extensionWrapper.appendTLV(tag: 0xA3, content: extensions.data)

        var version = DERBuilder()
        version.appendTLV(tag: 0x02, content: Data([0x02]))

        var tbs = DERBuilder()
        tbs.appendTLV(tag: 0xA0, content: version.data)
        tbs.appendTLV(tag: 0x02, content: serial)
        tbs.appendTLV(tag: 0x30, content: signatureAlgorithm)
        tbs.appendTLV(tag: 0x30, content: name("Issuer CA"))
        tbs.appendTLV(tag: 0x30, content: validity.data)
        tbs.appendTLV(tag: 0x30, content: name(commonName))
        tbs.appendTLV(tag: 0x30, content: spki.data)
        tbs.append(extensionWrapper.data)

        let signature = DERBuilder.wrapped(
            tag: 0x03,
            content: Data([0x00]) + Data(repeating: 0xBB, count: 64))
        return DERBuilder.wrapped(
            tag: 0x30,
            content: DERBuilder.wrapped(tag: 0x30, content: tbs.data)
                + signatureAlgorithm + signature)
    }

    /// Minimal OCSP response: responseStatus plus a basic response whose
    /// single SingleResponse carries `serial` and `statusTag`/`statusContent`.
    private func ocspTime(_ date: Date = Date()) -> Data {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyMMddHHmmss'Z'"
        return Data(formatter.string(from: date).utf8)
    }

    private func makeOCSPResponse(
        serial: Data, statusTag: UInt8,
        statusContent: Data,
        timestamp: Date = Date()
    ) -> Data {
        var hashAlgorithm = DERBuilder()
        hashAlgorithm.appendOID(OCSPCore.sha1OID)
        hashAlgorithm.appendTLV(tag: 0x05, content: Data())
        let certID = DERBuilder.wrapped(
            tag: 0x30,
            content:
                DERBuilder.wrapped(tag: 0x30, content: hashAlgorithm.data)
                + DERBuilder.wrapped(tag: 0x04, content: Data(repeating: 0x11, count: 20))
                + DERBuilder.wrapped(tag: 0x04, content: Data(repeating: 0x22, count: 20))
                + DERBuilder.wrapped(tag: 0x02, content: serial))

        var single = DERBuilder()
        // certID is already a DER sequence; appending it would double-wrap.
        single.append(certID)
        single.appendTLV(tag: statusTag, content: statusContent)
        single.appendTLV(tag: 0x18, content: ocspTime(timestamp))
        let singleResponse = DERBuilder.wrapped(tag: 0x30, content: single.data)

        var responderID = DERBuilder()
        responderID.appendTLV(tag: 0x0C, content: Data("responder".utf8))

        var responseData = DERBuilder()
        responseData.appendTLV(tag: 0x30, content: responderID.data)
        responseData.appendTLV(tag: 0x18, content: ocspTime(timestamp))
        responseData.appendTLV(tag: 0x30, content: singleResponse)
        let tbs = DERBuilder.wrapped(tag: 0x30, content: responseData.data)

        var algorithm = DERBuilder()
        algorithm.appendOID("1.2.840.113549.1.1.11")
        algorithm.appendTLV(tag: 0x05, content: Data())
        let signatureAlgorithm = DERBuilder.wrapped(tag: 0x30, content: algorithm.data)
        let signature = DERBuilder.wrapped(
            tag: 0x03,
            content: Data([0x00]) + Data(repeating: 0xAB, count: 64))
        let basic = DERBuilder.wrapped(tag: 0x30, content: tbs + signatureAlgorithm + signature)

        var responseBytes = DERBuilder()
        responseBytes.appendOID(OCSPCore.basicResponseOID)
        responseBytes.appendTLV(tag: 0x04, content: basic)

        var top = DERBuilder()
        top.appendTLV(tag: 0x0A, content: Data([0x00]))  // successful
        top.appendTLV(
            tag: 0xA0,
            content: DERBuilder.wrapped(
                tag: 0x30,
                content: responseBytes.data))
        return DERBuilder.wrapped(tag: 0x30, content: top.data)
    }

    // MARK: - Info.plist option parity

    func testGameModeAndDocumentBrowserToggles() throws {
        let app = try makeAppDirectory()
        defer { try? FileManager.default.removeItem(at: app) }

        var options = PackageEditOptions()
        options.gameMode = true
        options.documentBrowser = true
        try PackageEditor().apply(options, to: app)

        let plist = try readPlist(app)
        XCTAssertEqual(plist["GCSupportsGameMode"] as? Bool, true)
        XCTAssertEqual(plist["UISupportsDocumentBrowser"] as? Bool, true)
    }

    func testSupportedPlistOverridesWinOverManagedEdits() throws {
        let app = try makeAppDirectory()
        defer { try? FileManager.default.removeItem(at: app) }

        var options = PackageEditOptions()
        options.displayName = "Managed Name"
        options.fileSharing = true
        options.infoPlistOverrides = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleDisplayName": "User Name"],
            format: .xml, options: 0)
        options.infoPlistRemovals = ["UIFileSharingEnabled"]
        let identifier = try PackageEditor().apply(options, to: app)
        XCTAssertEqual(identifier, "com.example.demo")

        let plist = try readPlist(app)
        XCTAssertEqual(
            plist["CFBundleDisplayName"] as? String, "User Name",
            "supported user overrides beat the managed rename")
        XCTAssertNil(
            plist["UIFileSharingEnabled"],
            "supported user removals beat the managed toggle")
        XCTAssertNil(plist["UISupportedDevices"], "device allow-lists remain protected")
    }

    func testUserOverrideOfBundleIdentifierIsReturned() throws {
        let app = try makeAppDirectory()
        defer { try? FileManager.default.removeItem(at: app) }

        var options = PackageEditOptions()
        options.bundleIdentifier = "com.example.renamed"
        options.infoPlistOverrides = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": "com.example.final"],
            format: .xml, options: 0)
        let identifier = try PackageEditor().apply(options, to: app)
        XCTAssertEqual(identifier, "com.example.final")

        let plist = try readPlist(app)
        XCTAssertEqual(
            plist["CFBundleIdentifier"] as? String,
            "com.example.final")
    }
}
