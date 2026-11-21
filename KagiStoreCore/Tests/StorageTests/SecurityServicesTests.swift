// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import Storage

final class SecurityServicesTests: XCTestCase {
    func testWorkspaceCleanerRemovesAgedScratchDirectoriesOnly() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("KagiStore-Cleaner-\(UUID().uuidString)", isDirectory: true)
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
        let root = fm.temporaryDirectory.appendingPathComponent("KagiStore-Cleaner-\\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let fresh = root.appendingPathComponent("KagiVaultScan-fresh", isDirectory: true)
        try fm.createDirectory(at: fresh, withIntermediateDirectories: true)

        let cleaner = WorkspaceCleaner(fileManager: fm, temporaryDirectory: root, minimumAge: 3_600)
        let report = cleaner.cleanTemporaryWorkspace()
        XCTAssertEqual(report.removedCount, 0)
        XCTAssertTrue(fm.fileExists(atPath: fresh.path))
    }

    func testDNSProfileContainsPinnedHostsAndValidPlist() throws {
        let manager = DNSConfigManager(organization: "KagiStore & Co")
        let uuid = UUID(uuidString: "11111111-2222-3333-4444-555555555555") ?? UUID()
        let data = manager.makeProfile(uuid: uuid, createdAt: Date(timeIntervalSince1970: 0))

        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("com.apple.dnsSettings.managed"))
        XCTAssertTrue(text.contains("ocsp.apple.com"))
        XCTAssertTrue(text.contains("gsa.apple.com"))
        XCTAssertTrue(text.contains("KagiStore &amp; Co"))

        let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        XCTAssertEqual(plist?["PayloadIdentifier"] as? String, "com.kagistore.antirevoke.\(uuid.uuidString)")
        XCTAssertEqual((plist?["PayloadContent"] as? [[String: Any]])?.count, 2)
    }

    func testDNSProfileExportWritesFileAndRecordsState() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("KagiStore-DNS-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "dns.test.\(UUID().uuidString)"))
        let manager = DNSConfigManager(defaults: defaults)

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
final class InMemorySecretVault: SecretVaulting {
    private let lock = NSLock()
    private(set) var entries: [String: Data]

    init(entries: [String: Data] = [:]) {
        self.entries = entries
    }

    var keys: [String] {
        lock.lock()
        defer { lock.unlock() }
        return Array(entries.keys)
    }

    func save(_ data: Data, for key: String) throws {
        lock.lock()
        defer { lock.unlock() }
        entries[key] = data
    }

    func data(for key: String) throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return entries[key]
    }

    func delete(_ key: String) throws {
        lock.lock()
        defer { lock.unlock() }
        entries.removeValue(forKey: key)
    }
}
