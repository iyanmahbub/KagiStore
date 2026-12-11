// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreArchives
import KagiStoreMachO
import KagiStoreNetwork
import Signing
import Storage
import SwiftData

/// Builds the app-specific test suite without capturing application state in concurrent test closures.
// swiftlint:disable:next type_body_length
enum AppSelfTestChecks {
    // One aggregate builder keeps the app's self-test inventory in a single auditable place.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func make(
        anisetteServerURL: URL?,
        signer: AppleIDSigningService,
        vault: KeychainVault,
        isUITesting: Bool
    ) -> [AppSelfTestCheck] {
        var checks: [AppSelfTestCheck] = [
            AppSelfTestCheck(name: "All twelve feature routes") {
                let hasRoutes = await MainActor.run {
                    let expected: Set<AppTab> = [
                        .home, .discover, .games, .search, .sources, .library,
                        .downloads, .updates, .studio, .files, .certificates, .settings
                    ]
                    let primary = Set(TabRouter.primaryTabs)
                    let requiredPrimary: Set<AppTab> = [
                        .home, .discover, .search, .library, .certificates
                    ]
                    return Set(AppTab.allCases) == expected && primary.isSuperset(of: requiredPrimary)
                }
                guard hasRoutes else {
                    throw SelfTestError.failed("The application route inventory is missing a required domain.")
                }
                return "All twelve domain destinations are registered; the five primary tabs are enabled."
            },
            AppSelfTestCheck(
                name: "Streaming .ipa/.tipa extraction and metadata",
                statusOnSuccess: .warning
            ) {
                let info = try PropertyListSerialization.data(
                    fromPropertyList: [
                        "CFBundleIdentifier": "com.kagistore.selftest",
                        "CFBundleName": "Self-Test",
                        "CFBundleShortVersionString": "1.0"
                    ],
                    format: .xml,
                    options: 0
                )
                let archiveEntries = [
                    ZipArchiveService.Entry(path: "Payload/SelfTest.app/Info.plist", data: info),
                    ZipArchiveService.Entry(path: "Payload/SelfTest.app/SelfTest", data: Data([0xCA, 0xFE]))
                ]
                let root = FileManager.default.temporaryDirectory
                    .appendingPathComponent("KagiStore-Archive-SelfTest-\(UUID().uuidString)", isDirectory: true)
                defer { try? FileManager.default.removeItem(at: root) }
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                for fileExtension in ["ipa", "tipa"] {
                    let archiveURL = root.appendingPathComponent("SelfTest.\(fileExtension)")
                    let archiveData = try ZipArchiveService.writeEntries(archiveEntries, format: .zip64)
                    try archiveData.write(to: archiveURL, options: .atomic)
                    let extractedDirectory = root.appendingPathComponent(
                        "Extracted-\(fileExtension)",
                        isDirectory: true
                    )
                    try ZipArchiveService.extractArchive(
                        at: archiveURL,
                        to: extractedDirectory,
                        maximumUncompressedBytes: 64 * 1_024
                    )
                    let infoURL = extractedDirectory.appendingPathComponent("Payload/SelfTest.app/Info.plist")
                    let decoded = try PropertyListSerialization.propertyList(
                        from: Data(contentsOf: infoURL),
                        format: nil
                    ) as? [String: String]
                    guard decoded?["CFBundleIdentifier"] == "com.kagistore.selftest" else {
                        throw SelfTestError.failed("Streaming .\(fileExtension) extraction lost its app metadata.")
                    }
                }
                let signingProbe = root.appendingPathComponent("SigningProbe.app", isDirectory: true)
                try runAdHocSigningProbe(in: signingProbe)
                let standardPlan = SigningEngineMode.standard.signingPlan(
                    coreIsActive: false,
                    hasNativeIdentity: false,
                    hasStandardIdentity: true,
                    fallbackEnabled: false
                )
                guard standardPlan == [.standard] else {
                    throw SelfTestError.failed("Standard signing route selection is inconsistent.")
                }
                return "Streaming .ipa/.tipa extraction, metadata parsing, and an ad-hoc Standard engine "
                    + "CodeResources/LC_CODE_SIGNATURE pass succeeded. Native-account signing was not attempted "
                    + "without a developer identity; Core remains reserved."
            },
            AppSelfTestCheck(name: "Core signing", statusOnSuccess: .warning) {
                "Skipped (Reserved): Core signing is not an active backend."
            },
            AppSelfTestCheck(name: "Remote Pairing tunnel", statusOnSuccess: .warning) {
                "Skipped (Reserved): no Remote Pairing tunnel provider is installed."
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
                do {
                    try await vault.save(secret, for: key)
                    guard try await vault.data(for: key) == secret else {
                        throw SelfTestError.failed("Keychain round-trip did not return the saved test value.")
                    }
                    try await vault.delete(key)
                    guard try await vault.data(for: key) == nil else {
                        throw SelfTestError.failed("Keychain delete did not remove the temporary test item.")
                    }
                } catch {
                    try? await vault.delete(key)
                    throw error
                }
                try await MainActor.run {
                    let persistence = try PersistenceController(inMemory: true)
                    let context = persistence.container.mainContext
                    let source = StoredRepoSource(
                        name: "Self-Test",
                        url: URL(fileURLWithPath: "/self-test/repository")
                    )
                    context.insert(source)
                    try context.save()
                    let storedSources = try context.fetch(FetchDescriptor<StoredRepoSource>())
                    guard storedSources.contains(where: { $0.id == source.id }) else {
                        throw SelfTestError.failed("SwiftData could not read back its temporary repository record.")
                    }
                    context.delete(source)
                    try context.save()
                }
                let fileManager = FileManager.default
                let temporaryRoot = fileManager.temporaryDirectory
                    .appendingPathComponent("KagiStore-SelfTest-\(UUID().uuidString)", isDirectory: true)
                defer { try? fileManager.removeItem(at: temporaryRoot) }
                try fileManager.createDirectory(at: temporaryRoot, withIntermediateDirectories: true)
                let temporaryProbe = temporaryRoot.appendingPathComponent("tmp-probe")
                try Data("sandbox".utf8).write(to: temporaryProbe, options: .atomic)
                guard try Data(contentsOf: temporaryProbe) == Data("sandbox".utf8) else {
                    throw SelfTestError.failed("Temporary-directory read-back did not match the written fixture.")
                }
                guard let documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first else {
                    throw SelfTestError.failed("The sandbox Documents directory is unavailable.")
                }
                try fileManager.createDirectory(at: documentsURL, withIntermediateDirectories: true)
                let documentsProbe = documentsURL.appendingPathComponent(".kagistore-self-test-\(UUID().uuidString)")
                defer { try? fileManager.removeItem(at: documentsProbe) }
                try Data("documents".utf8).write(to: documentsProbe, options: .atomic)
                guard try Data(contentsOf: documentsProbe) == Data("documents".utf8) else {
                    throw SelfTestError.failed("Documents-directory read-back did not match its fixture.")
                }
                return "Keychain CRUD, SwiftData insert/query/delete, Documents, and tmp writes passed."
            },
            AppSelfTestCheck(name: "Offline feed parsing") {
                let fixtureText = "{\"name\":\"Self-Test\",\"apps\":[{\"name\":\"Fixture App\","
                    + "\"bundleIdentifier\":\"com.kagistore.fixture\",\"version\":\"1.0\"}]}"
                let fixture = Data(fixtureText.utf8)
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
            },
            AppSelfTestCheck(
                name: "Classic Lockdown AFC readiness",
                statusOnSuccess: .warning
            ) {
                guard AFCTunnelInstaller.defaultHost == "10.7.0.1",
                      AFCTunnelInstaller.stagingDirectory == "/PublicStaging" else {
                    throw SelfTestError.failed("Classic Lockdown AFC tunnel defaults are misconfigured.")
                }
                return "AFC route is configured; no paired device or active tunnel was available for this check."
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
                let selection = anisetteServerURL?.absoluteString
                let candidates = AnisetteServerCatalog.candidateURLs(forSelection: selection)
                guard !candidates.isEmpty else {
                    throw SelfTestError.failed("No valid Anisette server endpoint is configured.")
                }
                let startedAt = ContinuousClock.now
                var result: (health: AnisetteServerHealth, updatedRecord: AnisetteProvisioningRecord)?
                var lastError: (any Error)?
                for candidate in candidates {
                    let existingRecord = await AnisetteRecordVault.load(serverURL: candidate, vault: vault)
                    do {
                        let candidateResult = try await signer.checkAnisetteServer(
                            serverURL: candidate,
                            existingRecord: existingRecord,
                            requestTimeout: 5
                        )
                        try await AnisetteRecordVault.save(
                            candidateResult.updatedRecord,
                            serverURL: candidate,
                            vault: vault
                        )
                        result = candidateResult
                        break
                    } catch {
                        lastError = error
                    }
                }
                guard let result else {
                    let detail = lastError?.localizedDescription ?? "unknown error"
                    throw SelfTestError.failed("No Auto Anisette endpoint was reachable: \(detail)")
                }
                guard result.health.protocolVersion == "v3" else {
                    throw SelfTestError.failed(
                        "Configured endpoint responded with protocol \(result.health.protocolVersion), not Anisette v3."
                    )
                }
                guard result.health.hasMachineHeaders, !result.health.clientInfo.isEmpty else {
                    throw SelfTestError.failed("Anisette endpoint did not provide the required machine/client headers.")
                }
                let elapsed = startedAt.duration(to: .now).components
                let elapsedMilliseconds = elapsed.seconds * 1_000
                    + elapsed.attoseconds / 1_000_000_000_000_000
                let latencyMilliseconds = max(0, Int(elapsedMilliseconds))
                let host = result.health.serverURL.host ?? "server"
                return "\(host) returned Anisette v3 machine headers and client info in \(latencyMilliseconds) ms."
            })
        }
        if isUITesting {
            checks.append(AppSelfTestCheck(
                name: "Apple OCSP responder reachability",
                statusOnSuccess: .warning
            ) {
                "Not probed in UI tests; external network access is intentionally disabled."
            })
        } else {
            checks.append(AppSelfTestCheck(name: "Apple OCSP responder reachability") {
                guard let url = URL(string: "https://ocsp.apple.com") else {
                    throw SelfTestError.failed("Could not construct the Apple OCSP responder URL.")
                }
                var request = URLRequest(url: url)
                request.httpMethod = "HEAD"
                request.timeoutInterval = 5
                let (_, response) = try await URLSession.shared.data(for: request)
                guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode < 500 else {
                    throw SelfTestError.failed("Apple OCSP responder returned an unavailable server response.")
                }
                return "Apple OCSP TLS endpoint responded with HTTP \(httpResponse.statusCode)."
            })
        }
        checks.append(AppSelfTestCheck(name: "Tweak runtime paths and privacy configuration") {
            let rewritten = TweakLibraryService.rewriteJailbreakDylibPath(
                "/var/jb/usr/lib/libellekit.dylib"
            )
            guard rewritten == "@rpath/CydiaSubstrate.framework/CydiaSubstrate" else {
                throw SelfTestError.failed("ElleKit runtime path was not normalized to an app-local @rpath.")
            }
            let info = Bundle.main.infoDictionary ?? [:]
            let requiredPrivacyKeys = [
                "NSLocalNetworkUsageDescription", "NSCameraUsageDescription", "NSFaceIDUsageDescription"
            ]
            let missingPrivacyKeys = requiredPrivacyKeys.filter { (info[$0] as? String)?.isEmpty != false }
            let expectedScheme = info["AppURLScheme"] as? String ?? "kagistore"
            let urlTypes = info["CFBundleURLTypes"] as? [[String: Any]] ?? []
            let schemes = urlTypes.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
            guard missingPrivacyKeys.isEmpty, schemes.contains(expectedScheme) else {
                let missingList = missingPrivacyKeys.joined(separator: ", ")
                throw SelfTestError.failed(
                    "Privacy or URL-scheme configuration is incomplete; missing \(missingList)."
                )
            }
            return "ElleKit @rpath rewrite, \(expectedScheme) URL scheme, and privacy usage descriptions passed."
        })
        return checks
    }

    private static func runAdHocSigningProbe(in appBundleURL: URL) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: appBundleURL, withIntermediateDirectories: true)
        guard let sourceExecutable = Bundle.main.executableURL else {
            throw SelfTestError.failed("The running app executable is unavailable for the signing probe.")
        }
        let executableName = "KagiSigningProbe"
        let executableURL = appBundleURL.appendingPathComponent(executableName)
        try fileManager.copyItem(at: sourceExecutable, to: executableURL)
        let info: [String: Any] = [
            "CFBundleIdentifier": "com.kagistore.selftest.signing",
            "CFBundleName": "Kagi Signing Probe",
            "CFBundleExecutable": executableName,
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1"
        ]
        let infoData = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try infoData.write(to: appBundleURL.appendingPathComponent("Info.plist"), options: .atomic)

        let signed = NativeZsignExecutor().signBundle(
            appPath: appBundleURL.path,
            provisionPath: "",
            p12Path: "",
            p12Password: "",
            entitlementsPath: "",
            customIdentifier: "com.kagistore.selftest.signing",
            customDisplayName: "Kagi Signing Probe",
            customVersion: "1.0",
            adhoc: true,
            removeProvision: true
        )
        guard signed else {
            throw SelfTestError.failed("Standard native ZSign could not ad-hoc sign the isolated test app bundle.")
        }
        let resourcesURL = appBundleURL
            .appendingPathComponent("_CodeSignature", isDirectory: true)
            .appendingPathComponent("CodeResources")
        guard fileManager.fileExists(atPath: resourcesURL.path),
              hasCodeSignatureLoadCommand(try Data(contentsOf: executableURL)) else {
            throw SelfTestError.failed("The ad-hoc pass did not create CodeResources and LC_CODE_SIGNATURE.")
        }
    }

    private static func hasCodeSignatureLoadCommand(_ data: Data) -> Bool {
        guard data.count >= 32,
              littleEndianUInt32(data, at: 0) == 0xFEEDFACF,
              let commandCount = littleEndianUInt32(data, at: 16),
              let commandBytes = littleEndianUInt32(data, at: 20) else {
            return false
        }
        let commandEnd = 32 + Int(commandBytes)
        guard commandEnd <= data.count else { return false }
        var cursor = 32
        for _ in 0..<commandCount {
            guard cursor + 8 <= commandEnd,
                  let command = littleEndianUInt32(data, at: cursor),
                  let size = littleEndianUInt32(data, at: cursor + 4),
                  size >= 8,
                  cursor + Int(size) <= commandEnd else {
                return false
            }
            if command == 0x1D { return true }
            cursor += Int(size)
        }
        return false
    }

    private static func littleEndianUInt32(_ data: Data, at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        return UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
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
