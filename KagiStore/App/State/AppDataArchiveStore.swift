//
//  AppDataArchiveStore.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import SwiftUI
import KagiStoreKit

/// Owns app-data archive metadata and verifies the retained ZIP before use.
@MainActor
final class AppDataArchiveStore: ObservableObject {
    @Published private(set) var archives: [AppDataArchive] = []
    @Published private(set) var errorMessage: String?

    private let rootDirectory: URL
    private let indexURL: URL
    private let maximumRecords = 512
    private let maximumIndexBytes = 2 * 1_024 * 1_024

    init(rootDirectory: URL) {
        self.rootDirectory = rootDirectory
        self.indexURL = rootDirectory.appendingPathComponent("archives.json")
    }

    func load() {
        guard FileManager.default.fileExists(atPath: indexURL.path) else { return }
        do {
            let values = try indexURL.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                let size = values.fileSize, size >= 0, size <= maximumIndexBytes
            else { throw CocoaError(.fileReadCorruptFile) }
            let data = try Data(contentsOf: indexURL)
            guard data.count <= maximumIndexBytes else { throw CocoaError(.fileReadTooLarge) }
            let decoded = try JSONDecoder().decode([AppDataArchive].self, from: data)
            guard decoded.count <= maximumRecords,
                Set(decoded.map(\.bundleIdentifier)).count == decoded.count,
                decoded.allSatisfy(isStructurallyValid)
            else { throw CocoaError(.fileReadCorruptFile) }
            archives = decoded
            errorMessage = nil
        } catch {
            errorMessage = "Saved app-data archive records could not be read safely. Existing archives were left untouched."
        }
    }

    func archive(for bundleIdentifier: String) -> AppDataArchive? {
        archives.first { $0.bundleIdentifier == bundleIdentifier }
    }

    /// Recovers interrupted offload/restore transitions only from a complete
    /// authenticated device listing. Partial or unavailable listings are inert.
    func reconcile(with listing: DeviceAppListing) {
        guard case .listed(let page) = listing,
            page.provenance.completeness == .complete
        else { return }
        let installed = Set(page.apps.map(\.bundleIdentifier))
        let pending = archives.filter {
            $0.state == .backingUp || $0.state == .reactivating
        }
        for record in pending {
            _ = setState(
                installed.contains(record.bundleIdentifier) ? .failed : .offloaded,
                for: record.bundleIdentifier)
        }
    }

    func record(_ archive: AppDataArchive) -> Bool {
        guard isStructurallyValid(archive), archives.count < maximumRecords
                || archives.contains(where: { $0.bundleIdentifier == archive.bundleIdentifier })
        else {
            errorMessage = "The app-data archive record is invalid or the archive limit was reached."
            return false
        }
        let previous = archives
        let superseded = previous.first {
            $0.bundleIdentifier == archive.bundleIdentifier
        }
        archives.removeAll { $0.bundleIdentifier == archive.bundleIdentifier }
        archives.append(archive)
        guard persist() else {
            archives = previous
            return false
        }
        if let superseded, superseded.archivePath != archive.archivePath,
            let oldURL = safeURL(superseded.archivePath)
        {
            try? FileManager.default.removeItem(at: oldURL)
        }
        return true
    }

    @discardableResult
    func setState(_ state: AppDataArchive.State, for bundleIdentifier: String) -> Bool {
        guard let index = archives.firstIndex(where: {
            $0.bundleIdentifier == bundleIdentifier
        }) else { return false }
        let previous = archives[index]
        let changed = AppDataArchive(
            bundleIdentifier: previous.bundleIdentifier,
            appName: previous.appName,
            archivePath: previous.archivePath,
            createdAt: previous.createdAt,
            bytes: previous.bytes,
            state: state,
            access: previous.access,
            includedPaths: previous.includedPaths,
            archiveSHA256: previous.archiveSHA256)
        archives[index] = changed
        guard persist() else {
            archives[index] = previous
            return false
        }
        return true
    }

    func verifiedArchiveURL(for bundleIdentifier: String) throws -> URL {
        guard let record = archive(for: bundleIdentifier),
            let digest = record.archiveSHA256,
            let url = safeURL(record.archivePath),
            let values = try? url.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
            values.isRegularFile == true, values.isSymbolicLink != true,
            values.fileSize == record.bytes,
            let actual = try? InstallPipeline.artifactSHA256(at: url),
            actual.caseInsensitiveCompare(digest) == .orderedSame
        else {
            throw AppDataArchiveManager.Failure.archiveHashMismatch(bundleIdentifier)
        }
        _ = try RemoteServiceDiscoveryHouseArrestClient.validateArchive(
            bundleIdentifier: bundleIdentifier, archiveURL: url)
        return url
    }

    func remove(_ bundleIdentifier: String) {
        guard let record = archive(for: bundleIdentifier) else { return }
        let previous = archives
        archives.removeAll { $0.bundleIdentifier == bundleIdentifier }
        guard persist() else {
            archives = previous
            return
        }
        if let url = safeURL(record.archivePath) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func isStructurallyValid(_ record: AppDataArchive) -> Bool {
        guard BundleIdentifierPolicy.isValid(record.bundleIdentifier),
            !record.appName.isEmpty, record.appName.count <= 160,
            record.bytes > 0,
            let digest = record.archiveSHA256,
            digest.utf8.count == 64, digest.allSatisfy(\.isHexDigit),
            let archiveURL = safeURL(record.archivePath),
            record.includedPaths.count <= RemoteServiceDiscoveryHouseArrestClient.maximumFiles,
            let archiveValues = try? archiveURL.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
            archiveValues.isRegularFile == true,
            archiveValues.isSymbolicLink != true,
            archiveValues.fileSize == record.bytes
        else { return false }
        let partition = AppDataBackupRules.partition(
            record.includedPaths, access: record.access ?? .documents)
        return partition.rejected.isEmpty && partition.skipped.isEmpty
            && partition.included.count == record.includedPaths.count
            && Set(partition.included) == Set(record.includedPaths)
    }

    private func safeURL(_ path: String) -> URL? {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        let root = rootDirectory.standardizedFileURL
        guard url.isFileURL, url.pathExtension.lowercased() == "zip",
            url.deletingLastPathComponent() == root
        else { return nil }
        return url
    }

    @discardableResult
    private func persist() -> Bool {
        do {
            try FileManager.default.createDirectory(
                at: rootDirectory, withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            let values = try rootDirectory.resourceValues(
                forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true,
                archives.count <= maximumRecords
            else { throw CocoaError(.fileWriteInvalidFileName) }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(archives)
            guard data.count <= maximumIndexBytes else {
                throw CocoaError(.fileWriteOutOfSpace)
            }
            try data.write(to: indexURL, options: .atomic)
            errorMessage = nil
            return true
        } catch {
            errorMessage = "App-data archive metadata could not be saved: \(error.localizedDescription)"
            return false
        }
    }
}
