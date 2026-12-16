// Copyright (c) KagiStore. All rights reserved.

import CoreSigner
import Foundation
import KagiCoreC
import Signing
import SigningModels
import XCTest

final class CoreCodeSignerTests: XCTestCase {
    func testCoreUsesKagiCoreCAndFailsClosedOnInvalidIdentity() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiCoreDirect-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let appURL = root.appendingPathComponent("stage/Payload/Example.app", isDirectory: true)
        try FileManager.default.createDirectory(at: appURL, withIntermediateDirectories: true)
        try writePropertyList([
            "CFBundleIdentifier": "com.example.core",
            "CFBundleName": "Core Fixture",
            "CFBundleShortVersionString": "1.0",
            "CFBundleExecutable": "Example"
        ], to: appURL.appendingPathComponent("Info.plist"))
        try Data("not a Mach-O".utf8).write(to: appURL.appendingPathComponent("Example"))
        let source = root.appendingPathComponent("Example.ipa")
        let zipStatus = root.appendingPathComponent("stage").path.withCString { directory in
            source.path.withCString { archive in kagi_core_zip_dir(directory, archive, 0, nil, nil) }
        }
        XCTAssertEqual(zipStatus, 0)

        let profile = try makeProfile()
        let signer = CoreCodeSigner()
        do {
            _ = try await signer.signIPA(
                at: source,
                p12Data: Data("invalid-p12".utf8),
                p12Password: "password",
                mobileProvisionData: profile,
                configuration: SigningConfiguration(),
                revocationStatus: .valid,
                outputDirectory: root
            )
            XCTFail("Core accepted an invalid identity.")
        } catch let error as CoreCodeSigner.PipelineError {
            guard case .preflight = error else { return XCTFail("Unexpected Core failure: \(error)") }
        }
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: root.path).contains { $0.hasSuffix(".ipa") && $0 != "Example.ipa" })
    }

    func testCoreIsIndependentAndAutoFallbackRemainsAtTheOrchestrator() {
        XCTAssertTrue(SigningEngineMode.coreIsAvailable)
        XCTAssertEqual(
            SigningEngineMode.automatic.signingPlan(
                coreIsActive: SigningEngineMode.coreIsAvailable,
                hasNativeIdentity: true,
                hasStandardIdentity: true,
                fallbackEnabled: true
            ),
            [.core, .native, .standard]
        )
        XCTAssertEqual(
            SigningEngineMode.core.signingPlan(
                coreIsActive: true,
                hasNativeIdentity: true,
                hasStandardIdentity: true,
                fallbackEnabled: false
            ),
            [.core]
        )
    }

    private func makeProfile() throws -> Data {
        let profile: [String: Any] = [
            "TeamIdentifier": ["TEAM123456"],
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
}
