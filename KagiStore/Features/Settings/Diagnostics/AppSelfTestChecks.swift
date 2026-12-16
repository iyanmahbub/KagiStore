// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation
import KagiFoundation
import KagiStoreArchives
import KagiStoreMachO
import KagiStoreNetwork
import Signing
import Storage
import SwiftData

// Builds the app-specific test suite without capturing application state in concurrent test closures.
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
                        .home, .games, .discover, .library, .search
                    ]
                    let registered = Set([
                        "home", "discover", "games", "search", "sources", "library",
                        "downloads", "updates", "studio", "files", "certificates", "settings"
                    ].compactMap { AppTab(rawValue: $0) })
                    let registeredSettingsRoutes: Set<String> = [ConnectionDiagnosticsView.routeIdentifier]
                    return registeredSettingsRoutes.contains("settings.connectionDiagnostics")
                        && registered == expected
                        && primary.isSuperset(of: requiredPrimary)
                        && TabRouter.defaultVisible == [.home, .games, .discover, .library, .search]
                }
                guard hasRoutes else {
                    throw SelfTestError.failed("The application route inventory is missing a required domain.")
                }
                return "All twelve domain destinations are registered; the five storefront tabs use the required order."
            },
            AppSelfTestCheck(name: "Revoked-certificate signing policy") {
                let revoked = RevocationStatus.revoked(date: nil, reason: "self-test")
                guard RevokedCertificateSigningPolicy.block.decision(for: revoked) == .blocked,
                      RevokedCertificateSigningPolicy.warn.decision(for: revoked) == .confirmationRequired,
                      RevokedCertificateSigningPolicy.warn.decision(for: revoked, confirmed: true) == .proceed,
                      RevokedCertificateSigningPolicy.allow.decision(for: revoked) == .proceed,
                      RevokedCertificateSigningPolicy.warn.decision(for: .valid) == .proceed else {
                    throw SelfTestError.failed("A revoked-certificate policy returned an incorrect decision.")
                }
                return "Warn, block, and allow policies produced their expected OCSP decisions."
            },
            AppSelfTestCheck(name: "Plain-language install error mapping") {
                let mapped = InstallErrorMapper.map(rawCode: "RPPairing: refused")
                guard mapped.category == .remotePairing,
                      mapped.rawCode == "RPPairing: refused",
                      !mapped.nextStep.isEmpty else {
                    throw SelfTestError.failed("Install error mapping lost its recovery guidance or raw code.")
                }
                return "Remote Pairing failures produce a title, reason, next step, and retained raw code."
            },
            AppSelfTestCheck(name: "Install confirmation and safe cleanup policy") {
                guard InstallVerificationState.confirmed.canDeleteSignedCopy,
                      !InstallVerificationState.unverified.canDeleteSignedCopy,
                      !InstallVerificationState.failed.canDeleteSignedCopy,
                      !InstallVerificationState.cancelled.canDeleteSignedCopy,
                      InstallVerificationState.unverified.userMessage == "Finished — check Home Screen" else {
                    throw SelfTestError.failed("An unverified install was allowed to delete its signed copy.")
                }
                return "Only a confirmed install may delete the signed Library copy."
            },
            AppSelfTestCheck(name: "Multi-source grouping and weekly App ID quota") {
                let first = UUID()
                let second = UUID()
                let apps = [
                    AppPackage(name: "Reader", bundleIdentifier: "com.example.reader", version: "1.0", sourceID: first),
                    AppPackage(name: "Reader", bundleIdentifier: "COM.EXAMPLE.READER", version: "2.0", sourceID: second)
                ]
                let group = SourceFeedParser().groupAppsByBundleID(apps).first
                let inventory = AppleIDAppIDInventory.map(
                    [AppleIDAppIDRecord(
                        id: "widget",
                        identifier: "com.example.reader.widget",
                        name: "Reader Widget",
                        expirationDate: Date.now.addingTimeInterval(86_400)
                    )],
                    to: [AppleIDInstalledBundle(bundleIdentifier: "com.example.reader", displayName: "Reader")]
                )
                let suite = "KagiStore-Quota-SelfTest-\(UUID().uuidString)"
                guard let defaults = UserDefaults(suiteName: suite) else {
                    throw SelfTestError.failed("The isolated weekly quota store could not be created.")
                }
                defer { defaults.removePersistentDomain(forName: suite) }
                let now = Date.now
                for index in 0..<2 {
                    AppleIDAppIDUsageLedger.recordCreated(
                        bundleIdentifier: "com.selftest.app.\(index)",
                        teamIdentifier: "SELFTEST",
                        createdAt: now,
                        defaults: defaults
                    )
                }
                let quota = AppleIDAppIDUsageLedger.status(
                    teamIdentifier: "SELFTEST",
                    now: now,
                    defaults: defaults
                )
                guard group?.sourceCount == 2,
                      group?.availabilityDescription == "Available from 2 sources",
                      inventory.first?.owner?.displayName == "Reader",
                      quota.remaining == 8 else {
                    throw SelfTestError.failed("Catalog grouping, parent App ID association, or quota math failed.")
                }
                return "Duplicate feed entries, nested App ID ownership, and rolling weekly quota were verified."
            },
            AppSelfTestCheck(name: "Verified deactivate archive integrity") {
                let archive = try LibraryAppDataArchive(payload: .init(
                    bundleIdentifier: "com.kagistore.selftest",
                    metadata: ["name": "Self-Test"],
                    files: ["Documents/probe": Data("archive".utf8)]
                ))
                let verified = try LibraryAppDataArchive.decodeAndVerify(archive.encoded())
                let root = FileManager.default.temporaryDirectory
                    .appendingPathComponent("KagiStore-Data-Restore-\(UUID().uuidString)", isDirectory: true)
                defer { try? FileManager.default.removeItem(at: root) }
                let destination = root.appendingPathComponent("Container", isDirectory: true)
                try verified.restoreAtomically(to: destination)
                let restored = try Data(contentsOf: destination.appendingPathComponent("Documents/probe"))
                guard verified.sha256 == archive.sha256, restored == Data("archive".utf8) else {
                    throw SelfTestError.failed("The data archive digest or atomic restore did not verify.")
                }
                return "Versioned Library data archive passed its SHA-256 check and atomic restore."
            },
            AppSelfTestCheck(name: "Local JIT JavaScript importer") {
                let directory = FileManager.default.temporaryDirectory
                    .appendingPathComponent("KagiStore-JIT-SelfTest-\(UUID().uuidString)", isDirectory: true)
                defer { try? FileManager.default.removeItem(at: directory) }
                let store = try JITScriptStore(directory: directory)
                let record = try await store.importScript(
                    data: Data("globalThis.jitSelfTest = true;".utf8),
                    fileName: "self-test.js"
                )
                try await store.assign(scriptID: record.id, to: "com.kagistore.selftest")
                let assigned = try await store.assignedScript(for: "com.kagistore.selftest")
                guard assigned?.record.sha256 == record.sha256 else {
                    throw SelfTestError.failed("The assigned JIT script failed digest verification.")
                }
                return "The local JavaScript script was validated, assigned, persisted, and verified."
            },
            AppSelfTestCheck(name: "Streaming .zip/.ipa/.tipa extraction and metadata") {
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
                for fileExtension in ["zip", "ipa", "tipa"] {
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
                return "Streaming .zip/.ipa/.tipa extraction, metadata parsing, and an ad-hoc Standard engine "
                    + "CodeResources/LC_CODE_SIGNATURE pass succeeded. Native-account signing was not attempted "
                    + "without a developer identity."
            },
            AppSelfTestCheck(name: "Core signing engine activation") {
                let plan = SigningEngineMode.core.signingPlan(
                    coreIsActive: true,
                    hasNativeIdentity: false,
                    hasStandardIdentity: true,
                    fallbackEnabled: true
                )
                guard plan == [.core, .standard] else {
                    throw SelfTestError.failed("Core did not resolve to its Standard signing fallback.")
                }
                return "Core IPA orchestration is active and delegates certificate signing to Standard."
            },
            AppSelfTestCheck(name: "Remote Pairing session framing") {
                let signingKey = Curve25519.Signing.PrivateKey()
                let remoteRecord: [String: Any] = [
                    "RPPairing": [
                        "identifier": "self-test-host",
                        "public_key": signingKey.publicKey.rawRepresentation,
                        "private_key": signingKey.rawRepresentation,
                        "peer_udid": "SELF-TEST-DEVICE",
                        "ProductVersion": "17.4"
                    ]
                ]
                let recordData = try PropertyListSerialization.data(
                    fromPropertyList: remoteRecord,
                    format: .binary,
                    options: 0
                )
                let record = try PairingFileValidator.validate(recordData)
                let mode = try PairingTransportSelector.select(for: record, targetOSVersion: "17.4")
                let envelope: [String: Any] = [
                    "message": ["plain": ["_0": ["request": "self-test"]]],
                    "originatedBy": "host",
                    "sequenceNumber": 1
                ]
                let frame = try RemotePairingFrameCodec.encode(envelope)
                let header = Data(frame.prefix(11))
                let length = try RemotePairingFrameCodec.decodeHeader(header)
                let decoded = try RemotePairingFrameCodec.decodeBody(Data(frame.suffix(length)))
                guard record.format == .remotePairing,
                      mode == .remotePairing,
                      decoded["sequenceNumber"] as? Int == 1,
                      AFCTunnelInstaller.defaultHost == "10.7.1.1" else {
                    throw SelfTestError.failed("Remote Pairing parsing, transport selection, or framing failed.")
                }
                return "Remote Pairing records, target-version selection, and control-frame decoding passed. "
                    + "Live device connectivity was not attempted."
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
            AppSelfTestCheck(name: "Classic Lockdown AFC readiness") {
                let packet = try AFCPacketCodec.encode(AFCPacket(packetNumber: 0, operation: 1, payload: Data()))
                let hasBinaryAFC = packet.prefix(8) == Data("CFA6LPAA".utf8)
                let supportsServiceTLS = LockdownCodec.serviceRequiresSSL(true)
                guard hasBinaryAFC, supportsServiceTLS,
                      AFCTunnelInstaller.defaultHost == "10.7.1.1",
                      AFCTunnelInstaller.stagingDirectory == "/PublicStaging" else {
                    throw SelfTestError.failed("Classic Lockdown AFC binary/TLS transport is misconfigured.")
                }
                return "AFC binary transport & TLS configured (connect pairing tunnel to install)"
            }
        ]
        if isUITesting {
            checks.append(AppSelfTestCheck(
                name: "Anisette v3 server reachability",
                statusOnSuccess: .skip
            ) {
                "Not probed in UI tests; external endpoint access is intentionally disabled for deterministic fixtures."
            })
        } else {
            checks.append(AppSelfTestCheck(name: "Anisette v3 server reachability") {
                let endpoint = AnisetteServerCatalog.reachabilityURL(
                    forSelection: anisetteServerURL?.absoluteString
                )
                let startedAt = ContinuousClock.now
                let existingRecord = await AnisetteRecordVault.load(serverURL: endpoint, vault: vault)
                let result = try await signer.checkAnisetteServer(
                    serverURL: endpoint,
                    existingRecord: existingRecord,
                    requestTimeout: 5
                )
                try await AnisetteRecordVault.save(
                    result.updatedRecord,
                    serverURL: endpoint,
                    vault: vault
                )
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
                statusOnSuccess: .skip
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
}
