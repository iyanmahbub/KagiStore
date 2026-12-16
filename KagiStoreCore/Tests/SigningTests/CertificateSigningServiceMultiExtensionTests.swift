// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import Signing

final class CertificateSigningServiceMultiExtensionTests: XCTestCase {
    func testClipExtensionsUseTheirDistinctExactProfilesInStableIdentityPriority() throws {
        let root = try temporaryDirectory()
        let app = try makeClipBundle(in: root)
        let main = try makeClipMainProfile()
        let boardProfile = try makeProfile(
            bundleIdentifier: "com.rileytestut.Clip.ClipBoard",
            appGroups: ["group.clip.board"]
        )
        let readerProfile = try makeProfile(
            bundleIdentifier: "com.rileytestut.Clip.ClipboardReader",
            appGroups: ["group.clip.reader"]
        )
        let decoyFilenameProfile = try makeProfile(
            bundleIdentifier: "com.rileytestut.Clip.*",
            appGroups: ["group.clip.filename"]
        )
        let assignments = try [
            assignment("ClipBoard.appex", decoyFilenameProfile, in: root),
            assignment("com.rileytestut.Clip.ClipboardReader", readerProfile, in: root),
            assignment("com.rileytestut.Clip.ClipBoard", boardProfile, in: root)
        ]
        let executor = ClipCapturingZsignExecutor()
        try signClip(app, root: root, mainProfile: main, assignments: assignments, executor: executor)

        let calls = Dictionary(uniqueKeysWithValues: executor.calls.map { ($0.bundleIdentifier, $0) })
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(calls["com.rileytestut.Clip.ClipBoard"]?.profileData, boardProfile)
        XCTAssertEqual(calls["com.rileytestut.Clip.ClipboardReader"]?.profileData, readerProfile)
        let boardEntitlements = try XCTUnwrap(calls["com.rileytestut.Clip.ClipBoard"]?.entitlementsData)
        let readerEntitlements = try XCTUnwrap(calls["com.rileytestut.Clip.ClipboardReader"]?.entitlementsData)
        let boardValues = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: boardEntitlements,
            format: nil
        ) as? [String: Any])
        let readerValues = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: readerEntitlements,
            format: nil
        ) as? [String: Any])
        XCTAssertEqual(boardValues["com.apple.security.application-groups"] as? [String], ["group.clip.board"])
        XCTAssertEqual(readerValues["com.apple.security.application-groups"] as? [String], ["group.clip.reader"])
    }

    func testClipExtensionsBothUseCompatibleMainProfileWildcardFallback() throws {
        let root = try temporaryDirectory()
        let app = try makeClipBundle(in: root)
        let main = try makeProfile(
            applicationIdentifier: "TEAM123456.com.rileytestut.*",
            appGroups: ["group.com.rileytestut.Clip"]
        )
        let executor = ClipCapturingZsignExecutor()

        try signClip(app, root: root, mainProfile: main, executor: executor)

        XCTAssertEqual(executor.calls.count, 2)
        XCTAssertTrue(executor.calls.allSatisfy { $0.profileData == main })
        XCTAssertEqual(Set(executor.calls.map(\.bundleIdentifier)), Set(clipExtensionIdentifiers))
    }

    func testClipOneExactProfileAndOneMissingProfileBlocksWithoutRemovalByDefault() throws {
        let root = try temporaryDirectory()
        let app = try makeClipBundle(in: root)
        let main = try makeClipMainProfile()
        let board = try makeProfile(bundleIdentifier: clipExtensionIdentifiers[0], appGroups: [])
        let executor = ClipCapturingZsignExecutor()

        XCTAssertThrowsError(try signClip(
            app,
            root: root,
            mainProfile: main,
            assignments: [try assignment(clipExtensionIdentifiers[0], board, in: root)],
            executor: executor
        ))

        XCTAssertLessThanOrEqual(executor.calls.count, 1)
        XCTAssertTrue(executor.calls.allSatisfy { $0.bundleIdentifier == clipExtensionIdentifiers[0] })
        XCTAssertTrue(clipExtensionURLs(in: app).allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    }

    func testClipBothMissingProfilesBlockSigningAndPreserveBothExtensions() throws {
        let root = try temporaryDirectory()
        let app = try makeClipBundle(in: root)
        let main = try makeClipMainProfile()
        let executor = ClipCapturingZsignExecutor()

        XCTAssertThrowsError(try signClip(app, root: root, mainProfile: main, executor: executor))

        XCTAssertEqual(executor.calls.count, 0)
        XCTAssertEqual(clipExtensionURLs(in: app).filter { FileManager.default.fileExists(atPath: $0.path) }.count, 2)
    }

    func testClipHostOnlyMainProfileDoesNotAuthorizeEitherExtension() throws {
        let root = try temporaryDirectory()
        let app = try makeClipBundle(in: root)
        let main = try makeProfile(bundleIdentifier: "com.rileytestut.Clip", appGroups: [])
        let executor = ClipCapturingZsignExecutor()

        XCTAssertThrowsError(try signClip(app, root: root, mainProfile: main, executor: executor))
        XCTAssertEqual(executor.calls.count, 0)
        XCTAssertEqual(clipExtensionURLs(in: app).filter { FileManager.default.fileExists(atPath: $0.path) }.count, 2)
    }

    func testClipMainProfileAuthorizesOnlyOneExtensionAndBlocksTheOther() throws {
        let root = try temporaryDirectory()
        let app = try makeClipBundle(in: root)
        let main = try makeProfile(
            applicationIdentifier: "TEAM123456.com.rileytestut.Clip.ClipBoard",
            appGroups: ["group.clip.board"]
        )
        let executor = ClipCapturingZsignExecutor()

        XCTAssertThrowsError(try signClip(app, root: root, mainProfile: main, executor: executor))

        XCTAssertLessThanOrEqual(executor.calls.count, 1)
        XCTAssertTrue(executor.calls.allSatisfy { $0.bundleIdentifier == "com.rileytestut.Clip.ClipBoard" })
        XCTAssertTrue(clipExtensionURLs(in: app).allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    }

    func testClipExtensionCertificateMismatchIsRejected() throws {
        let root = try temporaryDirectory()
        let app = try makeClipBundle(in: root)
        let main = try makeClipMainProfile()
        let bad = try makeProfile(
            bundleIdentifier: clipExtensionIdentifiers[0],
            appGroups: [],
            developerCertificates: [Data([0x02])]
        )
        let executor = ClipCapturingZsignExecutor()
        let context = try makeClipContext(
            root: root,
            mainProfile: main,
            assignments: [try assignment(clipExtensionIdentifiers[0], bad, in: root)],
            p12Certificates: (Data([0x01]), [])
        )

        XCTAssertThrowsError(try CertificateSigningService(zsignExecutor: executor)
            .signOrFilterAppExtensions(in: app, context: context))
        XCTAssertEqual(executor.calls.count, 0)
    }

    func testClipExtensionTeamMismatchIsRejected() throws {
        let root = try temporaryDirectory()
        let app = try makeClipBundle(in: root)
        let main = try makeClipMainProfile()
        let bad = try makeProfile(
            applicationIdentifier: "TEAM999999.com.rileytestut.Clip.ClipBoard",
            teamIdentifier: "TEAM999999",
            appGroups: []
        )
        let executor = ClipCapturingZsignExecutor()
        let context = try makeClipContext(
            root: root,
            mainProfile: main,
            assignments: [try assignment(clipExtensionIdentifiers[0], bad, in: root)]
        )

        XCTAssertThrowsError(try CertificateSigningService(zsignExecutor: executor)
            .signOrFilterAppExtensions(in: app, context: context))
        XCTAssertEqual(executor.calls.count, 0)
    }

    func testClipExpiredExtensionProfileIsRejected() throws {
        let root = try temporaryDirectory()
        let app = try makeClipBundle(in: root)
        let main = try makeClipMainProfile()
        let expired = try makeProfile(
            bundleIdentifier: clipExtensionIdentifiers[0],
            appGroups: [],
            expirationDate: Date(timeIntervalSince1970: 1)
        )
        let executor = ClipCapturingZsignExecutor()
        let context = try makeClipContext(
            root: root,
            mainProfile: main,
            assignments: [try assignment(clipExtensionIdentifiers[0], expired, in: root)]
        )

        XCTAssertThrowsError(try CertificateSigningService(zsignExecutor: executor)
            .signOrFilterAppExtensions(in: app, context: context))
        XCTAssertEqual(executor.calls.count, 0)
    }

    func testClipUnauthorizedAppGroupCannotBeAddedToExtensionEntitlements() throws {
        let profile = try makeProfile(
            bundleIdentifier: clipExtensionIdentifiers[0],
            appGroups: ["group.clip.allowed"]
        )
        let custom = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict><key>com.apple.security.application-groups</key><array><string>group.clip.not-authorized</string></array></dict></plist>
        """

        XCTAssertThrowsError(try SigningEntitlements.data(
            profileData: profile,
            customEntitlementsXML: custom,
            bundleIdentifier: clipExtensionIdentifiers[0]
        )) { error in
            XCTAssertEqual(
                error as? SigningEntitlements.ValidationError,
                .unauthorizedAppGroup("group.clip.not-authorized")
            )
        }
    }

    func testClipOptedInRemoveUncoveredPolicyRemovesOnlyUnauthorizedExtensions() throws {
        let root = try temporaryDirectory()
        let app = try makeClipBundle(in: root)
        let main = try makeClipMainProfile()
        let executor = ClipCapturingZsignExecutor()
        let context = try makeClipContext(
            root: root,
            mainProfile: main,
            removeUncoveredExtensions: true
        )

        try CertificateSigningService(zsignExecutor: executor).signOrFilterAppExtensions(in: app, context: context)

        XCTAssertEqual(executor.calls.count, 0)
        XCTAssertTrue(clipExtensionURLs(in: app).allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
    }

    func testClipExplicitStripIsUserAuthorizedEvenWhenAutomaticRemovalIsOff() throws {
        let root = try temporaryDirectory()
        let app = try makeClipBundle(in: root)
        let main = try makeClipMainProfile()
        let executor = ClipCapturingZsignExecutor()
        let context = try makeClipContext(
            root: root,
            mainProfile: main,
            strippedExtensionIdentifiers: clipExtensionIdentifiers,
            removeUncoveredExtensions: false
        )

        try CertificateSigningService(zsignExecutor: executor).signOrFilterAppExtensions(in: app, context: context)

        XCTAssertEqual(executor.calls.count, 0)
        XCTAssertTrue(clipExtensionURLs(in: app).allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
    }

    func testClipPostconditionVerifierRejectsChangedOrUnauthorizedNestedExtension() throws {
        let root = try temporaryDirectory()
        let app = try makeClipBundle(in: root)
        let main = try makeClipMainProfile()
        try main.write(to: app.appendingPathComponent("embedded.mobileprovision"))
        try writeInfoPlist(bundleIdentifier: "com.rileytestut.Clip", to: app)
        try writeSignedExecutable(in: app, profileData: main, bundleIdentifier: "com.rileytestut.Clip")
        let assignments = try clipExtensionIdentifiers.enumerated().map { index, identifier in
            let profile = try makeProfile(bundleIdentifier: identifier, appGroups: [])
            let url = try assignment(identifier, profile, in: root)
            let bundle = clipExtensionURLs(in: app)[index]
            try profile.write(to: bundle.appendingPathComponent("embedded.mobileprovision"))
            try writeSignedExecutable(in: bundle, profileData: profile, bundleIdentifier: identifier)
            return url
        }
        let expected = try SignedBundlePostconditionVerifier.expectedRetainedExtensionIdentifiers(
            appBundleURL: app,
            mainProfileData: main,
            extensionProfiles: assignments,
            strippedExtensionIdentifiers: [],
            removeUncoveredExtensions: false,
            originalBundleIdentifier: "com.rileytestut.Clip",
            effectiveBundleIdentifier: "com.rileytestut.Clip",
            deviceUDID: nil,
            signingCertificateDER: nil
        )
        let arguments = ClipVerifierArguments(
            mainProfile: main,
            expected: expected,
            assignments: assignments
        )
        XCTAssertEqual(expected, Set(clipExtensionIdentifiers))
        XCTAssertNoThrow(try verifyClip(app, arguments: arguments))

        let boardBundle = clipExtensionURLs(in: app)[0]
        let unauthorizedEntitlementsProfile = try makeProfile(
            bundleIdentifier: clipExtensionIdentifiers[0],
            appGroups: ["group.clip.unauthorized"]
        )
        try writeSignedExecutable(
            in: boardBundle,
            profileData: unauthorizedEntitlementsProfile,
            bundleIdentifier: clipExtensionIdentifiers[0]
        )
        XCTAssertThrowsError(try verifyClip(app, arguments: arguments))
        let boardProfile = try Data(contentsOf: assignments[0].mobileProvisionURL)
        try writeSignedExecutable(
            in: boardBundle,
            profileData: boardProfile,
            bundleIdentifier: clipExtensionIdentifiers[0]
        )

        try Data([0x01, 0x02]).write(to: boardBundle.appendingPathComponent("embedded.mobileprovision"))
        XCTAssertThrowsError(try verifyClip(app, arguments: arguments))

        try writeInfoPlist(bundleIdentifier: "com.rileytestut.Clip.Unassigned", to: boardBundle)
        XCTAssertThrowsError(try verifyClip(app, arguments: arguments))
    }

    func testClipFallbackRejectsDeviceNotProvisionedForTargetExtension() throws {
        let root = try temporaryDirectory()
        let app = try makeClipBundle(in: root)
        let main = try makeProfile(
            applicationIdentifier: "TEAM123456.com.rileytestut.*",
            appGroups: [],
            provisionedDevices: ["OTHER-DEVICE"]
        )
        let context = try makeClipContext(root: root, mainProfile: main, deviceUDID: "CLIP-DEVICE")
        let executor = ClipCapturingZsignExecutor()

        XCTAssertThrowsError(try CertificateSigningService(zsignExecutor: executor)
            .signOrFilterAppExtensions(in: app, context: context))
        XCTAssertEqual(executor.calls.count, 0)
    }

    func testDuplicateExactAssignmentsAreRejectedInsteadOfTakingArrayFirst() throws {
        let first = ExtensionProvisioningAssignment(
            extensionIdentifier: "com.rileytestut.Clip.ClipBoard",
            mobileProvisionURL: URL(fileURLWithPath: "/tmp/first.mobileprovision")
        )
        let second = ExtensionProvisioningAssignment(
            extensionIdentifier: "com.rileytestut.Clip.ClipBoard",
            mobileProvisionURL: URL(fileURLWithPath: "/tmp/second.mobileprovision")
        )

        XCTAssertThrowsError(try ExtensionProvisioningAssignmentResolver.resolve(
            bundleIdentifier: "com.rileytestut.Clip.ClipBoard",
            sourceBundleIdentifier: nil,
            bundleFileName: "ClipBoard.appex",
            assignments: [first, second]
        ))
    }

    private func signClip(
        _ app: URL,
        root: URL,
        mainProfile: Data,
        assignments: [ExtensionProvisioningAssignment] = [],
        executor: ClipCapturingZsignExecutor
    ) throws {
        let context = try makeClipContext(root: root, mainProfile: mainProfile, assignments: assignments)
        try CertificateSigningService(zsignExecutor: executor).signOrFilterAppExtensions(in: app, context: context)
    }

    private func makeClipContext(
        root: URL,
        mainProfile: Data,
        assignments: [ExtensionProvisioningAssignment] = [],
        strippedExtensionIdentifiers: [String] = [],
        removeUncoveredExtensions: Bool = false,
        deviceUDID: String? = nil,
        p12Certificates: (leaf: Data, chain: [Data])? = nil
    ) throws -> ExtensionSigningContext {
        let work = root.appendingPathComponent("clip-work", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        return ExtensionSigningContext(
            p12URL: root.appendingPathComponent("clip.p12"),
            p12Password: "test",
            mainProvisionData: mainProfile,
            extensionProfiles: assignments,
            strippedExtensionIdentifiers: strippedExtensionIdentifiers,
            removeUncoveredExtensions: removeUncoveredExtensions,
            originalBundleIdentifier: "com.rileytestut.Clip",
            effectiveBundleIdentifier: "com.rileytestut.Clip",
            deviceUDID: deviceUDID,
            p12Certificates: p12Certificates,
            workDirectory: work,
            fileManager: .default
        )
    }

    private func makeClipBundle(in root: URL) throws -> URL {
        let app = root.appendingPathComponent("Clip.app", isDirectory: true)
        for (index, identifier) in clipExtensionIdentifiers.enumerated() {
            let name = index == 0 ? "ClipBoard" : "ClipboardReader"
            let bundle = app.appendingPathComponent("PlugIns/\(name).appex", isDirectory: true)
            try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
            try writeInfoPlist(bundleIdentifier: identifier, to: bundle)
        }
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try writeInfoPlist(bundleIdentifier: "com.rileytestut.Clip", to: app)
        return app
    }

    private func makeClipMainProfile() throws -> Data {
        try makeProfile(bundleIdentifier: "com.rileytestut.Clip", appGroups: ["group.com.rileytestut.Clip"])
    }

    private func clipExtensionURLs(in app: URL) -> [URL] {
        ["ClipBoard", "ClipboardReader"].map {
            app.appendingPathComponent("PlugIns/\($0).appex", isDirectory: true)
        }
    }

    /// Bundle identities mirror the Clip, ClipBoard, and ClipboardReader product targets.
    private var clipExtensionIdentifiers: [String] {
        ["com.rileytestut.Clip.ClipBoard", "com.rileytestut.Clip.ClipboardReader"]
    }

    private func assignment(
        _ identifier: String,
        _ profile: Data,
        in root: URL
    ) throws -> ExtensionProvisioningAssignment {
        let name = "profile-\(UUID().uuidString).mobileprovision"
        let url = root.appendingPathComponent(name)
        try profile.write(to: url)
        return ExtensionProvisioningAssignment(extensionIdentifier: identifier, mobileProvisionURL: url)
    }

    private func writeInfoPlist(bundleIdentifier: String, to bundle: URL) throws {
        var metadata: [String: Any] = [
            "CFBundleIdentifier": bundleIdentifier,
            "CFBundleExecutable": "ClipBinary"
        ]
        if bundleIdentifier == "com.rileytestut.Clip" {
            metadata["CFBundleDisplayName"] = "Clip"
            metadata["CFBundleName"] = "Clip"
        }
        let data = try PropertyListSerialization.data(
            fromPropertyList: metadata,
            format: .xml,
            options: 0
        )
        try data.write(to: bundle.appendingPathComponent("Info.plist"))
    }

    private func writeSignedExecutable(
        in bundle: URL,
        profileData: Data,
        bundleIdentifier: String
    ) throws {
        let pair = try SigningEntitlements.encodedPair(
            profileData: profileData,
            bundleIdentifier: bundleIdentifier
        )
        let payload = pair.xml
        let blobLength = UInt32(8 + payload.count)
        let superBlobLength = UInt32(28 + payload.count)
        var superBlob = Data()
        appendBigEndian(0xFADE0CC0, to: &superBlob)
        appendBigEndian(superBlobLength, to: &superBlob)
        appendBigEndian(1, to: &superBlob)
        appendBigEndian(5, to: &superBlob)
        appendBigEndian(20, to: &superBlob)
        appendBigEndian(0xFADE7171, to: &superBlob)
        appendBigEndian(blobLength, to: &superBlob)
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
        try executable.write(to: bundle.appendingPathComponent("ClipBinary"))
    }

    private func appendBigEndian(_ value: UInt32, to data: inout Data) {
        data.append(contentsOf: [
            UInt8((value >> 24) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF)
        ])
    }

    private func appendLittleEndian(_ value: UInt32, to data: inout Data) {
        data.append(contentsOf: [
            UInt8(value & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 24) & 0xFF)
        ])
    }

    private func verifyClip(_ app: URL, arguments: ClipVerifierArguments) throws {
        try SignedBundlePostconditionVerifier.verify(
            appBundleURL: app,
            mainProfileData: arguments.mainProfile,
            expectedBundleIdentifier: "com.rileytestut.Clip",
            expectedRetainedExtensionIdentifiers: arguments.expected,
            extensionProfiles: arguments.assignments,
            strippedExtensionIdentifiers: [],
            removeUncoveredExtensions: false,
            originalBundleIdentifier: "com.rileytestut.Clip",
            effectiveBundleIdentifier: "com.rileytestut.Clip",
            deviceUDID: nil,
            signingCertificateDER: nil
        )
    }

    private struct ClipVerifierArguments {
        let mainProfile: Data
        let expected: Set<String>
        let assignments: [ExtensionProvisioningAssignment]
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiClipMultiExtension-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.path
        addTeardownBlock { try? FileManager.default.removeItem(atPath: path) }
        return directory
    }

    private func makeProfile(
        bundleIdentifier: String,
        appGroups: [String],
        expirationDate: Date = Date(timeIntervalSince1970: 2_000_000_000),
        provisionedDevices: [String]? = nil,
        developerCertificates: [Data]? = nil
    ) throws -> Data {
        try makeProfile(
            applicationIdentifier: "TEAM123456.\(bundleIdentifier)",
            teamIdentifier: "TEAM123456",
            appGroups: appGroups,
            expirationDate: expirationDate,
            provisionedDevices: provisionedDevices,
            developerCertificates: developerCertificates
        )
    }

    private func makeProfile(
        applicationIdentifier: String,
        teamIdentifier: String = "TEAM123456",
        appGroups: [String],
        expirationDate: Date = Date(timeIntervalSince1970: 2_000_000_000),
        provisionedDevices: [String]? = nil,
        developerCertificates: [Data]? = nil
    ) throws -> Data {
        var profile: [String: Any] = [
            "TeamIdentifier": [teamIdentifier],
            "ExpirationDate": expirationDate,
            "Entitlements": [
                "application-identifier": applicationIdentifier,
                "com.apple.developer.team-identifier": teamIdentifier,
                "com.apple.security.application-groups": appGroups
            ]
        ]
        if let provisionedDevices { profile["ProvisionedDevices"] = provisionedDevices }
        if let developerCertificates { profile["DeveloperCertificates"] = developerCertificates }
        return try PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)
    }
}

fileprivate struct ClipSigningCall {
    let bundleIdentifier: String
    let profileData: Data
    let entitlementsData: Data
}

fileprivate final class ClipCapturingZsignExecutor: ZsignExecuting, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [ClipSigningCall] = []

    fileprivate var calls: [ClipSigningCall] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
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
        guard let profile = try? Data(contentsOf: URL(fileURLWithPath: provisionPath)),
              let entitlements = try? Data(contentsOf: URL(fileURLWithPath: entitlementsPath)) else { return false }
        lock.lock()
        recorded.append(ClipSigningCall(
            bundleIdentifier: customIdentifier,
            profileData: profile,
            entitlementsData: entitlements
        ))
        lock.unlock()
        return true
    }
}
