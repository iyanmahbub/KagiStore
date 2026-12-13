// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import Storage

final class SecurityServicesTests: XCTestCase {
    func testWorkspaceCleanerRemovesAgedScratchDirectoriesOnly() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(
            "KagiStore-Cleaner-\(UUID().uuidString)",
            isDirectory: true
        )
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let owned = root.appendingPathComponent("KagiInspect-abc", isDirectory: true)
        let foreign = root.appendingPathComponent("OtherApp-abc", isDirectory: true)
        try fm.createDirectory(at: owned, withIntermediateDirectories: true)
        try fm.createDirectory(at: foreign, withIntermediateDirectories: true)
        try Data(repeating: 0, count: 512).write(to: owned.appendingPathComponent("blob"))
        try Data(repeating: 0, count: 128).write(to: foreign.appendingPathComponent("keep"))

        let cleaner = WorkspaceCleaner(fileManager: fm, temporaryDirectory: root, minimumAge: 0)
        let report = cleaner.cleanTemporaryWorkspace(now: Date().addingTimeInterval(3_600))

        XCTAssertEqual(report.removedCount, 1)
        XCTAssertEqual(report.reclaimedBytes, 512)
        XCTAssertFalse(fm.fileExists(atPath: owned.path))
        XCTAssertTrue(fm.fileExists(atPath: foreign.path))
    }

    func testWorkspaceCleanerSkipsFreshDirectories() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(
            "KagiStore-Cleaner-\(UUID().uuidString)",
            isDirectory: true
        )
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let fresh = root.appendingPathComponent("KagiVaultScan-fresh", isDirectory: true)
        try fm.createDirectory(at: fresh, withIntermediateDirectories: true)

        let cleaner = WorkspaceCleaner(fileManager: fm, temporaryDirectory: root, minimumAge: 3_600)
        let report = cleaner.cleanTemporaryWorkspace()
        XCTAssertEqual(report.removedCount, 0)
        XCTAssertTrue(fm.fileExists(atPath: fresh.path))
    }

    func testDNSProfileBuildsRemovableDoHConfigurationAndRoutesOptionalOCSPDomains() throws {
        let manager = DNSConfigManager(
            organization: "KagiStore & Co",
            serverURL: "https://resolver.example.test/dns-query",
            serverAddresses: ["192.0.2.1", "2001:db8::1"],
            routesAppleOCSPDomains: true
        )
        let uuid = UUID(uuidString: "11111111-2222-3333-4444-555555555555") ?? UUID()
        let data = try manager.makeProfile(uuid: uuid, createdAt: Date(timeIntervalSince1970: 0))
        let plist = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        )
        let payloads = try XCTUnwrap(plist["PayloadContent"] as? [[String: Any]])
        let payload = try XCTUnwrap(payloads.first)
        let settings = try XCTUnwrap(payload["DNSSettings"] as? [String: Any])

        XCTAssertEqual(plist["PayloadIdentifier"] as? String, "com.kagistore.doh.\(uuid.uuidString)")
        XCTAssertEqual(plist["PayloadRemovalDisallowed"] as? Bool, false)
        XCTAssertEqual(payload["PayloadType"] as? String, "com.apple.dnsSettings.managed")
        XCTAssertEqual(settings["DNSProtocol"] as? String, "HTTPS")
        XCTAssertEqual(settings["ServerURL"] as? String, "https://resolver.example.test/dns-query")
        XCTAssertEqual(settings["ServerAddresses"] as? [String], ["192.0.2.1", "2001:db8::1"])
        XCTAssertEqual(
            settings["SupplementalMatchDomains"] as? [String],
            DNSConfigManager.defaultPinnedHosts.map(\.host)
        )
        XCTAssertNil(settings["Hosts"], "DNS settings profiles do not carry arbitrary host-file blocks")
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("KagiStore &amp; Co"))
    }

    func testDNSProfileRejectsInsecureResolverAndMalformedBootstrapAddress() throws {
        let insecure = DNSConfigManager(serverURL: "http://resolver.example.test/dns-query")
        XCTAssertThrowsError(try insecure.makeProfile())

        let invalidAddress = DNSConfigManager(serverAddresses: ["0.0.0.0", "not-an-ip"])
        XCTAssertThrowsError(try invalidAddress.makeProfile())
    }

    func testDNSProfileExportWritesFileAndRecordsState() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "KagiStore-DNS-\(UUID().uuidString)",
            isDirectory: true
        )
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "dns.test.\(UUID().uuidString)"))
        let manager = DNSConfigManager(routesAppleOCSPDomains: true, defaults: defaults)

        let url = try manager.exportProfile(to: directory)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(url.pathExtension, "mobileconfig")
        XCTAssertTrue(manager.state().lastExportedAt != nil)
        XCTAssertEqual(manager.state().pinnedHostCount, DNSConfigManager.defaultPinnedHosts.count)

        manager.markInstalled(true)
        XCTAssertTrue(manager.state().isInstalled)
    }

    func testVaultBackupSealsAndRestoresEntries() async throws {
        let vault = InMemorySecretVault(entries: [
            "certificate.p12.one": Data("p12".utf8),
            "appleid.credentials.two": Data("creds".utf8)
        ])
        let service = VaultBackupService(vault: vault, knownKeys: { vault.keys })
        let backup = try await service.export(passphrase: "correct-horse", appVersion: "1.0.0")

        XCTAssertEqual(backup.prefix(11), Data("KAGIBACKUP1".utf8))
        XCTAssertEqual(try VaultBackupService.previewKeys(backup).map(\.key).sorted(), vault.keys.sorted())
        XCTAssertFalse(backup.range(of: Data("creds".utf8)) != nil, "Ciphertext must not leak plaintext")

        let restoredVault = InMemorySecretVault()
        let restored = try await VaultBackupService(vault: restoredVault, knownKeys: { [] })
            .restore(backup, passphrase: "correct-horse")
        XCTAssertEqual(restored, 2)
        XCTAssertEqual(restoredVault.entries["certificate.p12.one"], Data("p12".utf8))
    }

    func testVaultBackupDecodesOptionalMetadataBeforeRestoringSecrets() async throws {
        let vault = InMemorySecretVault(entries: ["certificate.p12.one": Data("p12".utf8)])
        let backup = try await VaultBackupService(vault: vault, knownKeys: { vault.keys }).export(
            passphrase: "correct-horse",
            appVersion: "1.0.0",
            additionalEntries: ["settings.snapshot.v1": Data("settings".utf8)]
        )
        let destinationVault = InMemorySecretVault()
        let service = VaultBackupService(vault: destinationVault, knownKeys: { [] })
        let decoded = try await service.decodeArchive(backup, passphrase: "correct-horse")

        XCTAssertEqual(decoded.secrets["certificate.p12.one"], Data("p12".utf8))
        XCTAssertEqual(decoded.additionalEntries["settings.snapshot.v1"], Data("settings".utf8))
        XCTAssertTrue(destinationVault.entries.isEmpty)

        let restored = try await service.restoreArchive(backup, passphrase: "correct-horse")
        XCTAssertEqual(restored.restoredSecretCount, 1)
        XCTAssertEqual(restored.additionalEntries, decoded.additionalEntries)
        XCTAssertEqual(destinationVault.entries["certificate.p12.one"], Data("p12".utf8))
    }

    func testVaultBackupRejectsWrongPassphrase() async throws {
        let vault = InMemorySecretVault(entries: ["key": Data("value".utf8)])
        let backup = try await VaultBackupService(vault: vault, knownKeys: { vault.keys })
            .export(passphrase: "right", appVersion: "1.0.0")
        do {
            _ = try await VaultBackupService(vault: InMemorySecretVault(), knownKeys: { [] })
                .restore(backup, passphrase: "wrong")
            XCTFail("A wrong passphrase must not decrypt the payload")
        } catch let error as VaultBackupService.BackupError {
            XCTAssertEqual(error, .invalidPassphrase)
        }
    }

    func testVaultBackupRejectsForeignFiles() async throws {
        let service = VaultBackupService(vault: InMemorySecretVault(), knownKeys: { ["key"] })
        do {
            _ = try await service.restore(Data("not-a-backup".utf8), passphrase: "passphrase")
            XCTFail("A foreign file must not restore")
        } catch let error as VaultBackupService.BackupError {
            XCTAssertEqual(error, .unsupportedFormat)
        }
    }
}

/// Test double that mimics the vault's three generic-password operations.
/// Its mutable state and snapshots are protected by `lock`.
final class InMemorySecretVault: SecretVaulting, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Data]

    init(entries: [String: Data] = [:]) {
        storage = entries
    }

    var entries: [String: Data] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    var keys: [String] {
        lock.lock()
        defer { lock.unlock() }
        return Array(storage.keys)
    }

    func save(_ data: Data, for key: String) throws {
        lock.lock()
        defer { lock.unlock() }
        storage[key] = data
    }

    func data(for key: String) throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return storage[key]
    }

    func delete(_ key: String) throws {
        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: key)
    }
}
