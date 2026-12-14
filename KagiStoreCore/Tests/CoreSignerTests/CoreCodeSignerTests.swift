// Copyright (c) KagiStore. All rights reserved.

import CoreSigner
import Foundation
import KagiStoreArchives
import Signing
import XCTest

final class CoreCodeSignerTests: XCTestCase {
    func testCoreSignerRunsStandardFallbackAndProducesSignedIPA() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiCoreSign-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let appURL = root.appendingPathComponent("stage/Payload/Example.app", isDirectory: true)
        try FileManager.default.createDirectory(at: appURL, withIntermediateDirectories: true)
        try writePropertyList([
            "CFBundleIdentifier": "com.example.core",
            "CFBundleName": "Core Fixture",
            "CFBundleShortVersionString": "1.0",
            "CFBundleExecutable": "Example"
        ], to: appURL.appendingPathComponent("Info.plist"))
        try Self.makeMachO().write(to: appURL.appendingPathComponent("Example"))
        let source = root.appendingPathComponent("Example.ipa")
        try ZipArchiveService.createArchive(from: root.appendingPathComponent("stage"), to: source)
        let profile = try makeProfile()
        let executor = CoreSignerTestExecutor()
        let fallback = CertificateSigningService(zsignExecutor: executor)
        let signer = CoreCodeSigner(
            standardFallback: fallback,
            requireLiveRevocationCheck: false,
            verifySignedArtifact: false
        )

        let artifact = try await signer.signIPA(
            at: source,
            p12Data: Data("test-p12".utf8),
            p12Password: "test-password",
            mobileProvisionData: profile,
            configuration: SigningConfiguration(),
            revocationStatus: .valid,
            outputDirectory: root
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: artifact.signedIPAURL.path))
        XCTAssertEqual(artifact.bundleIdentifier, "com.example.core")
        XCTAssertEqual(artifact.displayName, "Core Fixture")
        XCTAssertEqual(executor.callCount, 1)
        XCTAssertNoThrow(try ZipArchiveService.readEntries(from: Data(contentsOf: artifact.signedIPAURL)))
    }

    func testSigningEngineCoreIsActiveAndUsesStandardAsItsFallback() {
        XCTAssertTrue(SigningEngineMode.coreIsAvailable)
        XCTAssertEqual(
            SigningEngineMode.core.signingPlan(
                coreIsActive: SigningEngineMode.coreIsAvailable,
                hasNativeIdentity: false,
                hasStandardIdentity: true,
                fallbackEnabled: true
            ),
            [.core, .standard]
        )
    }

    private func makeProfile() throws -> Data {
        let profile: [String: Any] = [
            "TeamIdentifier": ["TEAM123456"],
            "DeveloperCertificates": [Data([0x10, 0x20, 0x30])],
            "ProvisionedDevices": ["00008110-0011223344556677"],
            "ExpirationDate": Date(timeIntervalSinceNow: 86_400 * 30),
            "Entitlements": [
                "application-identifier": "TEAM123456.com.example.core",
                "com.apple.developer.team-identifier": "TEAM123456",
                "get-task-allow": true
            ]
        ]
        return try PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)
    }

    private func writePropertyList(_ propertyList: [String: Any], to url: URL) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: propertyList, format: .xml, options: 0)
        try data.write(to: url)
    }

    private static func makeMachO() -> Data {
        var bytes = [UInt8](repeating: 0, count: 80)
        writeUInt32(&bytes, offset: 0, value: 0xFEEDFACF)
        writeUInt32(&bytes, offset: 4, value: 0x0100000C)
        writeUInt32(&bytes, offset: 12, value: 2)
        writeUInt32(&bytes, offset: 16, value: 2)
        writeUInt32(&bytes, offset: 20, value: 48)
        writeUInt32(&bytes, offset: 32, value: 0x0000002C)
        writeUInt32(&bytes, offset: 36, value: 24)
        writeUInt32(&bytes, offset: 56, value: 0x00000032)
        writeUInt32(&bytes, offset: 60, value: 24)
        return Data(bytes)
    }

    private static func writeUInt32(_ bytes: inout [UInt8], offset: Int, value: UInt32) {
        for byte in 0..<4 {
            bytes[offset + byte] = UInt8((value >> (byte * 8)) & 0xFF)
        }
    }
}

private final class CoreSignerTestExecutor: ZsignExecuting, @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return calls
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
        calls += 1
        lock.unlock()
        return true
    }
}
