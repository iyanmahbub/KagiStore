//
//  PerAppTweakVault.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation
import KagiStoreKit

/// Durable, content-addressed tweak storage with explicit per-app assignments.
/// The manifest contains only relative paths; payloads never escape the vault root.
@MainActor
final class PerAppTweakVault {
    struct Entry: Codable, Equatable, Identifiable {
        let id: UUID
        let name: String
        let kind: String
        let relativePath: String
        let sha256: String
        let byteCount: Int64
        var assignedBundleIdentifiers: Set<String>
        var enabledBundleIdentifiers: Set<String>
    }

    private struct Manifest: Codable {
        var version = 1
        var entries: [Entry] = []
    }

    private struct FrameworkFile {
        let relativePath: String
        let data: Data
    }

    private struct FrameworkSnapshot {
        let files: [FrameworkFile]
        let digest: String
        let byteCount: Int64
    }

    private struct PortableArchive: Codable {
        let version: Int
        let entries: [PortableEntry]
    }

    private struct PortableEntry: Codable {
        let name: String
        let kind: String
        let sha256: String
        let byteCount: Int64
        let assignedBundleIdentifiers: [String]
        let enabledBundleIdentifiers: [String]
        let files: [PortableFile]
    }

    private struct PortableFile: Codable {
        let relativePath: String
        let data: Data
    }

    enum VaultError: LocalizedError {
        case invalidBundleIdentifier
        case unsafePayload
        case integrityFailure
        case storageLimit
        case rollbackFailed

        var errorDescription: String? {
            switch self {
            case .invalidBundleIdentifier: return "Enter a valid target app bundle identifier before importing a tweak."
            case .unsafePayload: return "The tweak payload contains an unsupported file, directory or symbolic link."
            case .integrityFailure: return "The stored tweak failed its SHA-256 integrity check."
            case .storageLimit: return "The tweak vault storage limit was exceeded."
            case .rollbackFailed:
                return
                    "The tweak restore failed and its previous manifest could not be restored. Stop using the vault until storage is checked."
            }
        }
    }

    private let root: URL
    private let manifestURL: URL
    private let fileManager: FileManager
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let maximumPortableArchiveBytes = 256 * 1_024 * 1_024
    private let maximumPortablePayloadBytes: Int64 = 192 * 1_024 * 1_024
    private var manifest: Manifest

    init(root: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        let base =
            root
            ?? (fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
                .appendingPathComponent("KagiStore/TweakVault", isDirectory: true))
        self.root = base.standardizedFileURL
        self.manifestURL = self.root.appendingPathComponent("manifest.json")
        if let data = try? Data(contentsOf: manifestURL),
            data.count <= 2 * 1_024 * 1_024,
            let decoded = try? decoder.decode(Manifest.self, from: data),
            decoded.version == 1,
            decoded.entries.count <= 500
        {
            manifest = decoded
        } else {
            manifest = Manifest()
        }
    }

    /// Exports every persistent payload, including disabled assignments, with
    /// the exact per-app assignment state. Payload bytes are integrity-checked
    /// before they enter the encrypted outer KagiVault.
    func exportPortableArchive() throws -> Data {
        guard manifest.entries.count <= 500 else { throw VaultError.storageLimit }
        if manifest.entries.isEmpty { return Data() }
        var portable: [PortableEntry] = []
        portable.reserveCapacity(manifest.entries.count)
        var totalPayloadBytes: Int64 = 0
        for entry in manifest.entries {
            let (nextTotal, overflow) = totalPayloadBytes.addingReportingOverflow(entry.byteCount)
            guard !overflow, entry.byteCount > 0, nextTotal <= maximumPortablePayloadBytes
            else { throw VaultError.storageLimit }
            totalPayloadBytes = nextTotal
            guard entry.relativePath.hasPrefix("payloads/"),
                !entry.relativePath.contains("..")
            else { throw VaultError.unsafePayload }
            let source = root.appendingPathComponent(entry.relativePath).standardizedFileURL
            guard source.path.hasPrefix(root.path + "/") else { throw VaultError.unsafePayload }
            let files: [PortableFile]
            if ["framework", "bundle", "appex"].contains(entry.kind) {
                let snapshot = try Self.snapshotDirectoryPayload(
                    at: source, expectedExtension: entry.kind,
                    requiresDynamicExecutable: entry.kind == "framework",
                    requiresAppExtensionValidation: entry.kind == "appex",
                    containingBundleIdentifier: entry.assignedBundleIdentifiers.first)
                guard snapshot.digest == entry.sha256, snapshot.byteCount == entry.byteCount
                else { throw VaultError.integrityFailure }
                files = snapshot.files.map { PortableFile(relativePath: $0.relativePath, data: $0.data) }
            } else {
                guard let values = try? source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                    values.isRegularFile == true, values.isSymbolicLink != true,
                    let data = try? Data(contentsOf: source, options: [.mappedIfSafe]),
                    Self.sha256(data) == entry.sha256, Int64(data.count) == entry.byteCount
                else { throw VaultError.integrityFailure }
                files = [PortableFile(relativePath: "", data: data)]
            }
            portable.append(
                PortableEntry(
                    name: entry.name, kind: entry.kind, sha256: entry.sha256,
                    byteCount: entry.byteCount,
                    assignedBundleIdentifiers: entry.assignedBundleIdentifiers.sorted(),
                    enabledBundleIdentifiers: entry.enabledBundleIdentifiers.sorted(),
                    files: files))
        }
        let data = try encoder.encode(PortableArchive(version: 1, entries: portable))
        guard data.count <= maximumPortableArchiveBytes else { throw VaultError.storageLimit }
        return data
    }

    /// Validates a portable archive without changing the live manifest.
    func validatePortableArchive(_ data: Data) throws {
        if data.isEmpty { return }
        guard data.count <= maximumPortableArchiveBytes,
            let archive = try? decoder.decode(PortableArchive.self, from: data),
            archive.version == 1, archive.entries.count <= 500
        else { throw VaultError.unsafePayload }
        var totalBytes: Int64 = 0
        for entry in archive.entries {
            guard !entry.name.isEmpty, ![".", ".."].contains(entry.name),
                entry.name.utf8.count <= 255,
                entry.name == URL(fileURLWithPath: entry.name).lastPathComponent,
                ["dylib", "deb", "framework", "bundle", "appex"].contains(entry.kind),
                !entry.assignedBundleIdentifiers.isEmpty, entry.assignedBundleIdentifiers.count <= 64,
                Set(entry.assignedBundleIdentifiers).count == entry.assignedBundleIdentifiers.count,
                Set(entry.enabledBundleIdentifiers).isSubset(of: Set(entry.assignedBundleIdentifiers)),
                entry.assignedBundleIdentifiers.allSatisfy(Self.isValidBundleIdentifier),
                !entry.files.isEmpty, entry.files.count <= 10_000
            else { throw VaultError.unsafePayload }
            let (next, overflow) = totalBytes.addingReportingOverflow(entry.byteCount)
            guard !overflow, entry.byteCount > 0, next <= maximumPortablePayloadBytes else {
                throw VaultError.storageLimit
            }
            totalBytes = next
            let payloadBytes = entry.files.reduce(Int64(0)) { $0 + Int64($1.data.count) }
            guard payloadBytes == entry.byteCount else { throw VaultError.integrityFailure }
            if ["framework", "bundle", "appex"].contains(entry.kind) {
                var paths = Set<String>()
                for file in entry.files {
                    let parts = file.relativePath.split(separator: "/", omittingEmptySubsequences: false)
                    guard !file.relativePath.isEmpty, !file.relativePath.hasPrefix("/"),
                        parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
                        paths.insert(file.relativePath).inserted
                    else { throw VaultError.unsafePayload }
                }
            } else {
                guard entry.files.count == 1, entry.files[0].relativePath.isEmpty,
                    Self.sha256(entry.files[0].data) == entry.sha256
                else { throw VaultError.integrityFailure }
            }
        }

        // Verify directory-tree digests and bundle structure before the caller
        // applies any other restored state. The temporary copy never enters the
        // persistent tweak vault.
        let validationRoot = fileManager.temporaryDirectory
            .appendingPathComponent("KagiStore-TweakArchiveValidation-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: validationRoot, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: validationRoot) }
        for entry in archive.entries {
            if ["framework", "bundle", "appex"].contains(entry.kind) {
                let entryRoot = validationRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try fileManager.createDirectory(at: entryRoot, withIntermediateDirectories: true)
                let staged = entryRoot.appendingPathComponent(entry.name, isDirectory: true)
                try fileManager.createDirectory(at: staged, withIntermediateDirectories: true)
                for file in entry.files {
                    let destination = staged.appendingPathComponent(file.relativePath).standardizedFileURL
                    guard destination.path.hasPrefix(staged.standardizedFileURL.path + "/") else {
                        throw VaultError.unsafePayload
                    }
                    try fileManager.createDirectory(
                        at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try file.data.write(to: destination, options: [.atomic])
                }
                let snapshot = try Self.snapshotDirectoryPayload(
                    at: staged, expectedExtension: entry.kind,
                    requiresDynamicExecutable: entry.kind == "framework",
                    requiresAppExtensionValidation: entry.kind == "appex",
                    containingBundleIdentifier: entry.assignedBundleIdentifiers.first)
                guard snapshot.digest == entry.sha256, snapshot.byteCount == entry.byteCount
                else { throw VaultError.integrityFailure }
            } else if entry.kind == "dylib" {
                do {
                    let image = try MachOImage(data: entry.files[0].data)
                    guard image.fileType == 6 else { throw VaultError.unsafePayload }
                } catch {
                    throw VaultError.unsafePayload
                }
            }
        }
    }

    /// Restores an archive transactionally at manifest level. If a payload
    /// fails, the previous manifest is restored; unreferenced bytes are inert.
    func restorePortableArchive(_ data: Data) throws {
        try validatePortableArchive(data)
        guard !data.isEmpty else { return }
        let archive = try decoder.decode(PortableArchive.self, from: data)
        let previous = manifest
        let staging = root.appendingPathComponent(".restore-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: staging) }
        do {
            for item in archive.entries {
                let entryStaging = staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try fileManager.createDirectory(at: entryStaging, withIntermediateDirectories: true)
                let source = entryStaging.appendingPathComponent(item.name)
                if ["framework", "bundle", "appex"].contains(item.kind) {
                    try fileManager.createDirectory(at: source, withIntermediateDirectories: true)
                    for file in item.files {
                        let parts = file.relativePath.split(separator: "/", omittingEmptySubsequences: false)
                        guard parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
                            !file.relativePath.hasPrefix("/")
                        else { throw VaultError.unsafePayload }
                        let destination = source.appendingPathComponent(file.relativePath).standardizedFileURL
                        guard destination.path.hasPrefix(source.standardizedFileURL.path + "/") else {
                            throw VaultError.unsafePayload
                        }
                        try fileManager.createDirectory(
                            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try file.data.write(to: destination, options: [.atomic, .completeFileProtection])
                    }
                    let snapshot = try Self.snapshotDirectoryPayload(
                        at: source, expectedExtension: item.kind,
                        requiresDynamicExecutable: item.kind == "framework",
                        requiresAppExtensionValidation: item.kind == "appex",
                        containingBundleIdentifier: item.assignedBundleIdentifiers.first)
                    guard snapshot.digest == item.sha256, snapshot.byteCount == item.byteCount
                    else { throw VaultError.integrityFailure }
                } else {
                    try item.files[0].data.write(to: source, options: [.atomic, .completeFileProtection])
                }
                for bundleIdentifier in item.assignedBundleIdentifiers {
                    let restored = try add(source, bundleIdentifier: bundleIdentifier)
                    if !item.enabledBundleIdentifiers.contains(bundleIdentifier) {
                        try setEnabled(false, entryID: restored.id, bundleIdentifier: bundleIdentifier)
                    }
                }
            }
        } catch {
            manifest = previous
            do {
                try persist(previous)
            } catch {
                throw VaultError.rollbackFailed
            }
            throw error
        }
    }

    func entries(for bundleIdentifier: String) -> [Entry] {
        guard Self.isValidBundleIdentifier(bundleIdentifier) else { return [] }
        return manifest.entries.filter { $0.assignedBundleIdentifiers.contains(bundleIdentifier) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func add(_ source: URL, bundleIdentifier: String) throws -> Entry {
        guard Self.isValidBundleIdentifier(bundleIdentifier) else { throw VaultError.invalidBundleIdentifier }
        let kind = source.pathExtension.lowercased()
        let digest: String
        let byteCount: Int64
        let frameworkSnapshot: FrameworkSnapshot?
        let fileData: Data?

        if kind == "framework" || kind == "bundle" || kind == "appex" {
            let snapshot = try Self.snapshotDirectoryPayload(
                at: source, expectedExtension: kind,
                requiresDynamicExecutable: kind == "framework",
                requiresAppExtensionValidation: kind == "appex",
                containingBundleIdentifier: bundleIdentifier)
            frameworkSnapshot = snapshot
            fileData = nil
            digest = snapshot.digest
            byteCount = snapshot.byteCount
        } else {
            let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                let size = values.fileSize, size > 0, size <= 512 * 1_024 * 1_024,
                ["dylib", "deb"].contains(kind)
            else { throw VaultError.unsafePayload }
            let data = try Data(contentsOf: source, options: .mappedIfSafe)
            if kind == "dylib" {
                do {
                    let image = try MachOImage(data: data)
                    guard image.fileType == 6 else { throw VaultError.unsafePayload }
                } catch {
                    throw VaultError.unsafePayload
                }
            }
            frameworkSnapshot = nil
            fileData = data
            digest = Self.sha256(data)
            byteCount = Int64(data.count)
        }

        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        var updated = manifest
        if let index = updated.entries.firstIndex(where: { $0.sha256 == digest && $0.kind == kind }) {
            updated.entries[index].assignedBundleIdentifiers.insert(bundleIdentifier)
            updated.entries[index].enabledBundleIdentifiers.insert(bundleIdentifier)
            try persist(updated)
            manifest = updated
            return updated.entries[index]
        }

        guard updated.entries.count < 500 else { throw VaultError.storageLimit }
        let relative = "payloads/\(digest).\(kind)"
        let destination = root.appendingPathComponent(relative)
        try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fileManager.fileExists(atPath: destination.path) {
            if let frameworkSnapshot {
                guard
                    let existing = try? Self.snapshotDirectoryPayload(
                        at: destination, expectedExtension: kind,
                        requiresDynamicExecutable: kind == "framework",
                        requiresAppExtensionValidation: kind == "appex",
                        containingBundleIdentifier: bundleIdentifier),
                    existing.digest == digest, existing.byteCount == byteCount
                else { throw VaultError.integrityFailure }
            } else {
                guard let values = try? destination.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                    values.isRegularFile == true, values.isSymbolicLink != true,
                    let existing = try? Data(contentsOf: destination, options: [.mappedIfSafe]),
                    Self.sha256(existing) == digest
                else { throw VaultError.integrityFailure }
            }
        } else if let frameworkSnapshot {
            try Self.writeFramework(frameworkSnapshot, to: destination, fileManager: fileManager)
        } else if let fileData {
            try fileData.write(to: destination, options: [.atomic, .completeFileProtection])
        }
        let entry = Entry(
            id: UUID(), name: source.lastPathComponent, kind: kind,
            relativePath: relative, sha256: digest, byteCount: byteCount,
            assignedBundleIdentifiers: [bundleIdentifier], enabledBundleIdentifiers: [bundleIdentifier])
        updated.entries.append(entry)
        try persist(updated)
        manifest = updated
        return entry
    }

    func setEnabled(_ enabled: Bool, entryID: UUID, bundleIdentifier: String) throws {
        guard Self.isValidBundleIdentifier(bundleIdentifier),
            let index = manifest.entries.firstIndex(where: { $0.id == entryID && $0.assignedBundleIdentifiers.contains(bundleIdentifier) })
        else { return }
        var updated = manifest
        if enabled {
            updated.entries[index].enabledBundleIdentifiers.insert(bundleIdentifier)
        } else {
            updated.entries[index].enabledBundleIdentifiers.remove(bundleIdentifier)
        }
        try persist(updated)
        manifest = updated
    }

    func remove(entryID: UUID, bundleIdentifier: String) throws {
        guard let index = manifest.entries.firstIndex(where: { $0.id == entryID }) else { return }
        var updated = manifest
        updated.entries[index].assignedBundleIdentifiers.remove(bundleIdentifier)
        updated.entries[index].enabledBundleIdentifiers.remove(bundleIdentifier)
        var orphanedPayload: URL?
        if updated.entries[index].assignedBundleIdentifiers.isEmpty {
            let relative = updated.entries[index].relativePath
            updated.entries.remove(at: index)
            let file = root.appendingPathComponent(relative).standardizedFileURL
            guard file.path.hasPrefix(root.path + "/") else { throw VaultError.unsafePayload }
            orphanedPayload = file
        }
        try persist(updated)
        manifest = updated
        if let orphanedPayload {
            try? fileManager.removeItem(at: orphanedPayload)
        }
    }

    func verifiedPayloads(for bundleIdentifier: String) -> [URL] {
        guard Self.isValidBundleIdentifier(bundleIdentifier) else { return [] }
        return manifest.entries.compactMap { entry in
            guard entry.enabledBundleIdentifiers.contains(bundleIdentifier),
                entry.assignedBundleIdentifiers.contains(bundleIdentifier),
                entry.relativePath.hasPrefix("payloads/"),
                !entry.relativePath.contains("..")
            else { return nil }
            let url = root.appendingPathComponent(entry.relativePath).standardizedFileURL
            guard url.path.hasPrefix(root.path + "/") else { return nil }

            if entry.kind == "framework" || entry.kind == "bundle" || entry.kind == "appex" {
                guard
                    let snapshot = try? Self.snapshotDirectoryPayload(
                        at: url, expectedExtension: entry.kind,
                        requiresDynamicExecutable: entry.kind == "framework",
                        requiresAppExtensionValidation: entry.kind == "appex",
                        containingBundleIdentifier: bundleIdentifier),
                    snapshot.digest == entry.sha256, snapshot.byteCount == entry.byteCount
                else { return nil }
                return url
            }

            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                values.isRegularFile == true, values.isSymbolicLink != true,
                values.fileSize == Int(exactly: entry.byteCount),
                let data = try? Data(contentsOf: url, options: .mappedIfSafe),
                Self.sha256(data) == entry.sha256
            else { return nil }
            return url
        }
    }

    private static func snapshotDirectoryPayload(
        at url: URL,
        expectedExtension: String,
        requiresDynamicExecutable: Bool,
        requiresAppExtensionValidation: Bool = false,
        containingBundleIdentifier: String? = nil
    ) throws -> FrameworkSnapshot {
        let rootValues = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard rootValues.isDirectory == true, rootValues.isSymbolicLink != true,
            url.pathExtension.lowercased() == expectedExtension
        else { throw VaultError.unsafePayload }

        var enumerationError: Error?
        guard
            let enumerator = FileManager.default.enumerator(
                at: url, includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
                options: [],
                errorHandler: { _, error in
                    enumerationError = error
                    return false
                }
            )
        else { throw VaultError.unsafePayload }

        var files: [FrameworkFile] = []
        var totalBytes: Int64 = 0
        for case let item as URL in enumerator {
            let values = try item.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard values.isSymbolicLink != true else { throw VaultError.unsafePayload }
            if values.isDirectory == true { continue }
            guard values.isRegularFile == true else { throw VaultError.unsafePayload }

            let relative = String(item.path.dropFirst(url.path.count + 1))
            let components = relative.split(separator: "/", omittingEmptySubsequences: false)
            guard !relative.isEmpty, !relative.hasPrefix("/"),
                components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." })
            else { throw VaultError.unsafePayload }

            let data = try Data(contentsOf: item, options: .mappedIfSafe)
            let (nextTotal, overflow) = totalBytes.addingReportingOverflow(Int64(data.count))
            guard !overflow, nextTotal <= 512 * 1_024 * 1_024, files.count < 10_000 else {
                throw VaultError.storageLimit
            }
            totalBytes = nextTotal
            files.append(FrameworkFile(relativePath: relative, data: data))
        }
        if enumerationError != nil { throw VaultError.unsafePayload }
        guard !files.isEmpty else { throw VaultError.unsafePayload }
        files.sort { $0.relativePath < $1.relativePath }
        var hasher = CryptoKit.SHA256()
        var infoDictionary: [String: Any]?
        for file in files where file.relativePath == "Info.plist" {
            infoDictionary = try? PropertyListSerialization.propertyList(from: file.data, options: [], format: nil) as? [String: Any]
            break
        }
        guard let infoDictionary else { throw VaultError.unsafePayload }
        if expectedExtension == "bundle" {
            guard infoDictionary["CFBundlePackageType"] as? String == "BNDL" else {
                throw VaultError.unsafePayload
            }
        }
        if requiresAppExtensionValidation {
            guard infoDictionary["CFBundlePackageType"] as? String == "XPC!",
                let containingBundleIdentifier,
                let extensionIdentifier = infoDictionary["CFBundleIdentifier"] as? String,
                extensionIdentifier.hasPrefix(containingBundleIdentifier + "."),
                extensionIdentifier != containingBundleIdentifier,
                let extensionPoint = (infoDictionary["NSExtension"] as? [String: Any])?["NSExtensionPointIdentifier"] as? String,
                !extensionPoint.isEmpty
            else { throw VaultError.unsafePayload }
        }
        if requiresDynamicExecutable || requiresAppExtensionValidation {
            guard let executable = infoDictionary["CFBundleExecutable"] as? String,
                !executable.isEmpty,
                let binary = files.first(where: {
                    $0.relativePath == executable || $0.relativePath.hasSuffix("/" + executable)
                })
            else { throw VaultError.unsafePayload }
            do {
                let image = try MachOImage(data: binary.data)
                let expectedFileType: UInt32 = requiresAppExtensionValidation ? 2 : 6
                guard image.fileType == expectedFileType else { throw VaultError.unsafePayload }
            } catch {
                throw VaultError.unsafePayload
            }
        }
        for file in files {
            let pathData = Data(file.relativePath.utf8)
            var pathLength = UInt64(pathData.count).bigEndian
            var contentLength = UInt64(file.data.count).bigEndian
            let pathLengthData = withUnsafeBytes(of: &pathLength) { Data($0) }
            let contentLengthData = withUnsafeBytes(of: &contentLength) { Data($0) }
            hasher.update(data: pathLengthData)
            hasher.update(data: pathData)
            hasher.update(data: contentLengthData)
            hasher.update(data: file.data)
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return FrameworkSnapshot(files: files, digest: digest, byteCount: totalBytes)
    }

    private static func writeFramework(
        _ snapshot: FrameworkSnapshot, to destination: URL, fileManager: FileManager
    ) throws {
        try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
        for file in snapshot.files {
            let output = destination.appendingPathComponent(file.relativePath)
            try fileManager.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
            try file.data.write(to: output, options: [.atomic, .completeFileProtection])
        }
    }

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func persist(_ value: Manifest) throws {
        let data = try encoder.encode(value)
        guard data.count <= 2 * 1_024 * 1_024 else { throw VaultError.storageLimit }
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        try data.write(to: manifestURL, options: [.atomic, .completeFileProtection])
    }

    private static func isValidBundleIdentifier(_ value: String) -> Bool {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count >= 2
            && parts.allSatisfy { part in
                !part.isEmpty && part.first!.isLetter
                    && part.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
            } && value.utf8.count <= 255
    }
}
