//
//  LibraryStore.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import SwiftUI
import KagiStoreKit

/// The local app library: imports, statuses, expiry, and updates.
@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var entries: [LibraryEntry] = []
    @Published private(set) var revision: UInt64 = 0
    @Published var importError: String?
    @Published private(set) var persistenceError: String?

    private let inspector: IPAInspector
    private let log: StoreLog
    private let fileURL: URL

    init(inspector: IPAInspector, log: StoreLog = .shared, fileURL: URL? = nil) {
        self.inspector = inspector
        self.log = log
        if let fileURL {
            self.fileURL = fileURL
        } else {
            self.fileURL = AppEnvironment.workspaceDirectory
                .appendingPathComponent("library.json")
        }
    }

    // MARK: - Persistence

    func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            entries = try decoder.decode([LibraryEntry].self, from: data)
            revision &+= 1
            persistenceError = nil
        } catch {
            persistenceError = "The saved Library could not be read. Existing package files were left untouched."
            log.error("library", "Library index could not be loaded.")
        }
    }

    @discardableResult
    func save() -> Bool {
        revision &+= 1
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(entries)
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
            persistenceError = nil
            return true
        } catch {
            persistenceError = "The Library index could not be saved. Your current session remains available; free storage and retry."
            log.error("library", "Library index could not be persisted.")
            return false
        }
    }

    // MARK: - Imports

    /// Inspects a retained package through the store-owned inspector.
    func inspectPackage(at url: URL) -> AppBundleInfo? {
        guard url.isFileURL,
            let values = try? url.resourceValues(forKeys: [
                .isRegularFileKey, .isSymbolicLinkKey,
            ]),
            values.isRegularFile == true, values.isSymbolicLink != true
        else {
            return nil
        }
        return try? inspector.inspect(contentsOf: url)
    }

    /// Inspects a package from Files and adds it to the library.
    func importPackage(at url: URL) async {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        do {
            let info = try inspector.inspect(contentsOf: url)
            adopt(info: info, packageURL: copyIntoWorkspace(url))
        } catch {
            importError = "Could not read that package: \(error.localizedDescription)"
            log.error("library", "Import failed: \(error.localizedDescription)")
        }
    }

    /// Adds a package that has already been staged inside app storage,
    /// moving it into the workspace under a unique name.
    @discardableResult
    func importStagedPackage(at url: URL) -> URL? {
        do {
            let info = try inspector.inspect(contentsOf: url)
            let destination = uniqueDestination(for: url)
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: url, to: destination)
            adopt(info: info, packageURL: destination)
            return destination
        } catch {
            importError = "Could not read that package: \(error.localizedDescription)"
            log.error("library", "Import failed: \(error.localizedDescription)")
            try? FileManager.default.removeItem(at: url)
            return nil
        }
    }

    /// Inserts the entry or refreshes the existing one for the same bundle.
    private func adopt(info: AppBundleInfo, packageURL: URL?) {
        if let index = entries.firstIndex(where: { $0.bundleIdentifier == info.bundleIdentifier }) {
            entries[index].versionString = info.versionString
            entries[index].name = info.displayName
            entries[index].importedAt = Date()
            entries[index].packageURL = packageURL
            entries[index].status = .imported
        } else {
            var entry = LibraryEntry(
                bundleIdentifier: info.bundleIdentifier,
                name: info.displayName,
                versionString: info.versionString,
                origin: .file,
                packageURL: packageURL)
            entry.updateAvailableVersion = nil
            entries.append(entry)
        }
        save()
        log.info("library", "Imported \(info.displayName) \(info.versionString)")
    }

    /// A collision-free name inside the workspace Imports directory.
    private func uniqueDestination(for url: URL) -> URL {
        let directory = AppEnvironment.workspaceDirectory
            .appendingPathComponent("Imports", isDirectory: true)
        let candidate = directory.appendingPathComponent(url.lastPathComponent)
        guard FileManager.default.fileExists(atPath: candidate.path) else { return candidate }
        let stem = candidate.deletingPathExtension().lastPathComponent
        let fileExtension = candidate.pathExtension.isEmpty ? "ipa" : candidate.pathExtension
        return directory.appendingPathComponent(
            "\(stem)-\(UUID().uuidString.prefix(8)).\(fileExtension)")
    }

    private func copyIntoWorkspace(_ url: URL) -> URL? {
        let destination = AppEnvironment.workspaceDirectory
            .appendingPathComponent("Imports", isDirectory: true)
            .appendingPathComponent(url.lastPathComponent)
        try? FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: destination)
        do {
            try FileManager.default.copyItem(at: url, to: destination)
            return destination
        } catch {
            return nil
        }
    }

    // MARK: - Updates

    /// Marks an entry with a newer version found in the catalog.
    ///
    /// The identity gate is explicit: without a usable identity the
    /// badge would promise a completion the signing preflight later
    /// refuses.
    func checkForUpdate(
        bundleIdentifier: String, catalog: SourceCatalog,
        hasUsableIdentity: Bool
    ) {
        guard hasUsableIdentity else {
            if let index = entries.firstIndex(where: { $0.bundleIdentifier == bundleIdentifier }),
                entries[index].updateAvailableVersion != nil
            {
                entries[index].updateAvailableVersion = nil
                save()
            }
            return
        }
        guard let index = entries.firstIndex(where: { $0.bundleIdentifier == bundleIdentifier }) else {
            return
        }
        guard let newest = catalog.entry(bundleIdentifier: bundleIdentifier)?.newestVersion,
            newest.parsedVersion > entries[index].parsedVersion
        else {
            if entries[index].updateAvailableVersion != nil {
                entries[index].updateAvailableVersion = nil
                save()
            }
            return
        }
        entries[index].updateAvailableVersion = newest.versionString
        save()
    }

    /// Marks every entry against the current catalog. A revoked or
    /// expired identity clears every flag it could not sign.
    func checkForUpdates(catalog: SourceCatalog, hasUsableIdentity: Bool) {
        var updatedEntries = entries
        for index in updatedEntries.indices {
            guard hasUsableIdentity else {
                updatedEntries[index].updateAvailableVersion = nil
                continue
            }
            guard
                let newest = catalog.entry(
                    bundleIdentifier: updatedEntries[index].bundleIdentifier)?.newestVersion,
                newest.parsedVersion > updatedEntries[index].parsedVersion
            else {
                updatedEntries[index].updateAvailableVersion = nil
                continue
            }
            updatedEntries[index].updateAvailableVersion = newest.versionString
        }
        // Publish once, and only when the result changed. A refresh that
        // finds the same catalog should not trigger another library graph
        // update or redundant synchronous persistence write.
        guard updatedEntries != entries else { return }
        entries = updatedEntries
        save()
    }

    /// Stops this build from counting as an update until the catalog
    /// moves past it.
    func skipUpdate(bundleIdentifier: String, version: String) {
        guard let index = entries.firstIndex(where: { $0.bundleIdentifier == bundleIdentifier }) else { return }
        entries[index].skippedVersion = version
        save()
    }

    /// Mutes update notifications for the entry; manual refresh still works.
    func ignoreUpdates(bundleIdentifier: String) {
        guard let index = entries.firstIndex(where: { $0.bundleIdentifier == bundleIdentifier }) else { return }
        entries[index].updatesIgnored = true
        save()
    }

    /// Restarts update notifications for the entry and clears any skip.
    func resumeUpdates(bundleIdentifier: String) {
        guard let index = entries.firstIndex(where: { $0.bundleIdentifier == bundleIdentifier }) else { return }
        entries[index].updatesIgnored = false
        entries[index].skippedVersion = nil
        save()
    }

    // MARK: - Status

    func updateStatus(
        _ status: LibraryEntry.Status,
        bundleIdentifier: String, error: String? = nil
    ) {
        guard let index = entries.firstIndex(where: { $0.bundleIdentifier == bundleIdentifier }) else {
            return
        }
        entries[index].status = status
        entries[index].lastError = error
        save()
    }

    /// Reconciles device-owned installed-app facts into the existing library
    /// records. It never removes local entries or overwrites package paths.
    @discardableResult
    func reconcileInstalledApps(_ installedApps: [DeviceAppRecord]) -> Int {
        var changed = 0
        var seen = Set<String>()
        for app in installedApps where app.isSideloaded {
            let identifier = app.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
            guard seen.insert(identifier).inserted,
                !identifier.isEmpty, identifier.contains("."),
                !app.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                !app.versionString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else {
                continue
            }
            if let index = entries.firstIndex(where: { $0.bundleIdentifier == identifier }) {
                entries[index].name = app.name
                entries[index].versionString = app.versionString
                entries[index].status = .installed
                entries[index].lastError = nil
            } else {
                entries.append(
                    LibraryEntry(
                        bundleIdentifier: identifier,
                        name: app.name,
                        versionString: app.versionString,
                        origin: .link,
                        packageURL: nil,
                        status: .installed))
            }
            changed += 1
        }
        if changed > 0 { save() }
        return changed
    }

    func recordInstall(
        bundleIdentifier: String, signedWith: String?,
        profileExpiry: Date?
    ) {
        guard let index = entries.firstIndex(where: { $0.bundleIdentifier == bundleIdentifier }) else {
            return
        }
        entries[index].status = .installed
        entries[index].signedWith = signedWith
        entries[index].profileExpiry = profileExpiry
        entries[index].lastError = nil
        save()
    }

    func remove(bundleIdentifier: String) {
        entries.removeAll { $0.bundleIdentifier == bundleIdentifier }
        save()
    }

    // MARK: - Queries

    var expiringSoon: [LibraryEntry] {
        entries.filter { $0.expiryHealth == .expiringSoon }
    }

    var expired: [LibraryEntry] {
        entries.filter { $0.expiryHealth == .expired }
    }

    var updatesAvailable: [LibraryEntry] {
        entries.filter(\.hasUpdate)
    }

    /// Entries that need a refresh pass right now.
    var needsRefresh: [LibraryEntry] {
        entries.filter(\.needsRefresh)
    }
}
