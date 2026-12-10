// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreArchives
import KagiStoreMachO
import KagiStoreNetwork
import Signing
import Storage

/// Builds the app-specific test suite without capturing application state in concurrent test closures.
enum AppSelfTestChecks {
    // swiftlint:disable:next function_body_length
    static func make(
        anisetteServerURL: URL,
        signer: AppleIDSigningService,
        isUITesting: Bool
    ) -> [AppSelfTestCheck] {
        var checks: [AppSelfTestCheck] = [
            AppSelfTestCheck(name: "Primary navigation and modal routes") {
                let hasRoutes = await MainActor.run {
                    let required: Set<AppTab> = [.discover, .library, .home, .certificates, .search]
                    return required.isSubset(of: Set(TabRouter.primaryTabs))
                }
                guard hasRoutes else {
                    throw SelfTestError.failed("One or more required primary destinations are unavailable.")
                }
                return "Five primary destinations are registered; utility and modal routes remain available."
            },
            AppSelfTestCheck(name: "ZIP64 archive pipeline and signing fallback") {
                let fixture = [
                    ZipArchiveService.Entry(path: "Payload/SelfTest.app/Info.plist", data: Data("fixture".utf8)),
                    ZipArchiveService.Entry(path: "Payload/SelfTest.app/App", data: Data([0xCA, 0xFE]))
                ]
                let archive = try ZipArchiveService.writeEntries(fixture, format: .zip64)
                let decoded = try ZipArchiveService.readEntries(from: archive)
                guard decoded.map(\.path) == fixture.map(\.path), decoded.map(\.data) == fixture.map(\.data) else {
                    throw SelfTestError.failed("Synthetic ZIP64 archive did not round-trip exactly.")
                }
                var macho = [UInt8](repeating: 0, count: 56)
                macho[0] = 0xCF
                macho[1] = 0xFA
                macho[2] = 0xED
                macho[3] = 0xFE
                macho[16] = 1
                macho[20] = 24
                macho[32] = 0x32
                macho[36] = 24
                macho[40] = 2
                macho[46] = 0x10
                let patched = try TweakDependencyInspector.patchMinimumOSVersion(
                    in: Data(macho),
                    version: "17.0"
                )
                guard patched[patched.startIndex + 46] == 0x11 else {
                    throw SelfTestError.failed("Mach-O minimum-OS load command was not patched to iOS 17.0.")
                }
                let plan = SigningEngineMode.automatic.signingPlan(
                    coreIsActive: false,
                    hasNativeIdentity: false,
                    hasStandardIdentity: true,
                    fallbackEnabled: true
                )
                guard plan == [.standard] else {
                    throw SelfTestError.failed("Automatic signing did not select the available standard engine.")
                }
                return "ZIP64 archive round-trip, Mach-O iOS 17.0 patch, and automatic signing fallback passed."
            },
            AppSelfTestCheck(name: "Pre-sign validator rejects an incomplete app bundle") {
                let root = FileManager.default.temporaryDirectory
                    .appendingPathComponent("KagiStore-Preflight-\(UUID().uuidString)", isDirectory: true)
                defer { try? FileManager.default.removeItem(at: root) }
                let appBundle = root.appendingPathComponent("Fixture.app", isDirectory: true)
                try FileManager.default.createDirectory(at: appBundle, withIntermediateDirectories: true)
                let info: [String: Any] = [
                    "CFBundleIdentifier": "com.kagistore.preflight",
                    "CFBundleName": "Preflight Fixture",
                    "CFBundleShortVersionString": "1.0",
                    "CFBundleExecutable": "MissingExecutable"
                ]
                let infoData = try PropertyListSerialization.data(
                    fromPropertyList: info,
                    format: .xml,
                    options: 0
                )
                try infoData.write(to: appBundle.appendingPathComponent("Info.plist"))
                let report = try PreSignValidator().validate(appBundleURL: appBundle, hostOSVersion: "18.0")
                guard !report.canProceed else {
                    throw SelfTestError.failed("Pre-sign validation allowed a bundle with a missing executable.")
                }
                return "The synthetic bundle was inspected and correctly blocked for its missing executable."
            },
            AppSelfTestCheck(name: "Profile parsing and App Group authorization diff") {
                let fixture: [String: Any] = [
                    "TeamIdentifier": ["KAGITEST01"],
                    "Entitlements": [
                        "application-identifier": "KAGITEST01.com.kagistore.selftest",
                        "com.apple.developer.team-identifier": "KAGITEST01",
                        "com.apple.security.application-groups": ["group.kagistore.selftest"]
                    ]
                ]
                let profile = try PropertyListSerialization.data(
                    fromPropertyList: fixture,
                    format: .xml,
                    options: 0
                )
                let groups = try MobileProvisionParser.authorizedAppGroups(from: profile)
                guard MobileProvisionParser.isAppGroupIdentifierAuthorized(
                    "group.kagistore.selftest",
                    by: groups
                ), !MobileProvisionParser.isAppGroupIdentifierAuthorized(
                    "group.kagistore.other",
                    by: groups
                ) else {
                    throw SelfTestError.failed("Provisioning profile App Group allow/deny comparison was incorrect.")
                }
                let resolvedData = try SigningEntitlements.data(
                    profileData: profile,
                    bundleIdentifier: "com.kagistore.selftest",
                    selectedAppGroups: ["group.kagistore.selftest"]
                )
                let resolved = try PropertyListSerialization.propertyList(
                    from: resolvedData,
                    format: nil
                ) as? [String: Any]
                let resolvedGroups = resolved?["com.apple.security.application-groups"] as? [String]
                guard resolved?["application-identifier"] as? String == "KAGITEST01.com.kagistore.selftest",
                      resolvedGroups == ["group.kagistore.selftest"] else {
                    throw SelfTestError.failed(
                        "Profile-constrained entitlement generation did not preserve the selected group."
                    )
                }
                return "Provisioning groups and generated application/App Group entitlements matched the allowlist."
            },
            AppSelfTestCheck(name: "Keychain, SwiftData, and sandbox storage") {
                let vault = KeychainVault()
                let key = "self-test-\(UUID().uuidString)"
                let secret = Data(UUID().uuidString.utf8)
                try await vault.save(secret, for: key)
                defer { Task { try? await vault.delete(key) } }
                guard try await vault.data(for: key) == secret else {
                    throw SelfTestError.failed("Keychain round-trip did not return the saved test value.")
                }
                let persistence = try PersistenceController(inMemory: true)
                _ = persistence.container.mainContext
                let directory = FileManager.default.temporaryDirectory
                    .appendingPathComponent("KagiStore-SelfTest-\(UUID().uuidString)", isDirectory: true)
                defer { try? FileManager.default.removeItem(at: directory) }
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let probe = directory.appendingPathComponent("probe")
                try Data("sandbox".utf8).write(to: probe)
                guard try Data(contentsOf: probe) == Data("sandbox".utf8) else {
                    throw SelfTestError.failed("Sandbox file read-back did not match the written fixture.")
                }
                return "Keychain read/write, in-memory SwiftData container, and protected app sandbox passed."
            },
            AppSelfTestCheck(name: "Offline feed parsing") {
                let fixture = Data(
                    "{\"name\":\"Self-Test\",\"apps\":[{\"name\":\"Fixture App\","
                        + "\"bundleIdentifier\":\"com.kagistore.fixture\",\"version\":\"1.0\"}]}".utf8
                )
                guard let fixtureURL = URL(string: "https://self-test.invalid/repo.json") else {
                    throw SelfTestError.failed("Could not construct the local fixture URL.")
                }
                let parsed = try SourceFeedParser().parse(
                    fixture,
                    sourceURL: fixtureURL,
                    sourceName: "Self-Test"
                )
                guard parsed.apps.count == 1,
                      parsed.apps.first?.bundleIdentifier == "com.kagistore.fixture" else {
                    throw SelfTestError.failed("Offline feed fixture did not produce the expected catalog listing.")
                }
                return "A synthetic offline repository feed parsed into the expected catalog listing."
            },
            AppSelfTestCheck(name: "Local network listener binding") {
                let root = FileManager.default.temporaryDirectory
                    .appendingPathComponent("KagiStore-Network-SelfTest-\(UUID().uuidString)", isDirectory: true)
                let server = WebDAVTransferServer(rootDirectory: root)
                defer {
                    Task {
                        await server.stop()
                        try? FileManager.default.removeItem(at: root)
                    }
                }
                let address = try await server.start()
                guard address.scheme == "http", address.port != nil else {
                    throw SelfTestError.failed("Local WebDAV listener did not produce an HTTP mount address.")
                }
                return "Local WebDAV listener successfully bound and returned a mount URL."
            }
        ]
        if isUITesting {
            checks.append(AppSelfTestCheck(
                name: "Anisette v3 server reachability",
                statusOnSuccess: .warning
            ) {
                "Not probed in UI tests; external endpoint access is intentionally disabled for deterministic fixtures."
            })
        } else {
            checks.append(AppSelfTestCheck(name: "Anisette v3 server reachability") {
                let result = try await signer.checkAnisetteServer(
                    serverURL: anisetteServerURL,
                    requestTimeout: 5
                )
                guard result.health.protocolVersion == "v3" else {
                    throw SelfTestError.failed(
                        "Configured endpoint responded with protocol \(result.health.protocolVersion), not Anisette v3."
                    )
                }
                return "Configured Anisette v3 endpoint responded with reusable machine headers."
            })
        }
        return checks
    }

    private enum SelfTestError: LocalizedError {
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .failed(let message): message
            }
        }
    }
}
