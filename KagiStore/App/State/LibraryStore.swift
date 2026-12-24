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

    /// True only when one existing retained package has identical bytes.
    /// Bundle ID/version equality alone is not treated as a content duplicate.
    func hasIdenticalPackage(bundleIdentifier: String, to sourceURL: URL) -> Bool {
        guard let sourceDigest = try? InstallPipeline.artifactSHA256(at: sourceURL) else {
            return false
        }
        return entries.contains { entry in
            guard entry.bundleIdentifier == bundleIdentifier,
                let packageURL = entry.packageURL,
                let existingDigest = try? InstallPipeline.artifactSHA256(at: packageURL)
            else { return false }
            return existingDigest == sourceDigest
        }
    }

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
            let integrity = await IPAPackageIntegrityValidator().validateInBackground(url)
            guard integrity.status != .blocked, integrity.status != .unavailable else {
                importError = integrity.findings.map(\.message).joined(separator: " ")
                return
            }
            let info = try inspector.inspect(contentsOf: url)
            if entries.contains(where: { $0.bundleIdentifier == info.bundleIdentifier }) {
                if hasIdenticalPackage(bundleIdentifier: info.bundleIdentifier, to: url) {
                    importError = "This exact package is already stored in your Library."
                    return
                }
                importError = "A different package for this bundle is already in your Library. Review and explicitly replace it before importing. The existing package was not changed."
                return
            }
            guard let retainedURL = copyIntoWorkspace(url) else {
                importError = "The package was inspected but could not be copied into KagiStore storage. Check available space and try again."
                return
            }
            adopt(info: info, packageURL: retainedURL)
        } catch {
            importError = "Could not read that package: \(error.localizedDescription)"
            log.error("library", "Import failed: \(error.localizedDescription)")
        }
    }

    /// Adds a package that has already been staged inside app storage,
    /// moving it into the workspace under a unique name.
    @discardableResult
    func importStagedPackage(
        at url: URL,
        origin: LibraryEntry.Origin = .file,
        sourceProvenance: LibraryEntry.SourceProvenance? = nil,
        replaceExisting: Bool = false,
        expectedBundleIdentifier: String? = nil,
        expectedVersion: String? = nil
    ) async -> URL? {
        do {
            let integrity = await IPAPackageIntegrityValidator().validateInBackground(url)
            guard integrity.status != .blocked, integrity.status != .unavailable else {
                importError = integrity.findings.map(\.message).joined(separator: " ")
                return nil
            }
            let info = try inspector.inspect(contentsOf: url)
            let expectedIdentity: ExpectedPackageIdentity? = {
                guard let expectedBundleIdentifier, let expectedVersion else { return nil }
                return ExpectedPackageIdentity(
                    bundleIdentifier: expectedBundleIdentifier, version: expectedVersion)
            }()
            guard (expectedBundleIdentifier == nil && expectedVersion == nil)
                || (expectedIdentity?.matches(
                    bundleIdentifier: info.bundleIdentifier, version: info.versionString) == true)
            else {
                importError = "The downloaded package identity or version does not match the selected source release. The existing Library package was not changed; keep the download for inspection or retry from a verified publication."
                return nil
            }
            if let existing = entries.first(where: { $0.bundleIdentifier == info.bundleIdentifier }) {
                if hasIdenticalPackage(bundleIdentifier: info.bundleIdentifier, to: url),
                    let existingURL = existing.packageURL
                {
                    importError = "This exact package is already stored in your Library."
                    return existingURL
                }
                guard replaceExisting else {
                    importError = "A different package for this bundle is already in your Library. Review and explicitly replace it before importing. The existing package was not changed."
                    return nil
                }
            }
            let destination = uniqueDestination(for: url)
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: url, to: destination)
            guard adopt(
                info: info, packageURL: destination,
                origin: origin, sourceProvenance: sourceProvenance,
                removePackageOnFailure: false)
            else {
                let reason = persistenceError ?? "The Library index could not be saved."
                do {
                    try FileManager.default.moveItem(at: destination, to: url)
                    importError = reason + " The staged package was restored for retry."
                } catch {
                    importError = reason
                        + " The package remains in KagiStore storage for recovery."
                }
                return nil
            }
            return destination
        } catch {
            importError = "Could not read that package: \(error.localizedDescription)"
            log.error("library", "Import failed: \(error.localizedDescription)")
            return nil
        }
    }

    /// Inserts the entry or refreshes the existing one for the same bundle.
    @discardableResult
    private func adopt(
        info: AppBundleInfo,
        packageURL: URL?,
        origin: LibraryEntry.Origin = .file,
        sourceProvenance: LibraryEntry.SourceProvenance? = nil,
        removePackageOnFailure: Bool = true
    ) -> Bool {
        let oldEntries = entries
        if let index = entries.firstIndex(where: { $0.bundleIdentifier == info.bundleIdentifier }) {
            entries[index].versionString = info.versionString
            entries[index].name = info.displayName
            entries[index].origin = origin
            entries[index].sourceProvenance = sourceProvenance
            entries[index].importedAt = Date()
            entries[index].packageURL = packageURL
            // A newer local package does not change the device's installed state.
            if entries[index].status != .installed {
                entries[index].status = .imported
                entries[index].signedWith = nil
                entries[index].profileExpiry = nil
            }
            entries[index].lastError = nil
        } else {
            entries.append(
                LibraryEntry(
                    bundleIdentifier: info.bundleIdentifier,
                    name: info.displayName,
                    versionString: info.versionString,
                    origin: origin,
                    packageURL: packageURL))
            entries[entries.count - 1].sourceProvenance = sourceProvenance
        }
        guard save() else {
            entries = oldEntries
            if removePackageOnFailure, let packageURL,
                !oldEntries.contains(where: { $0.packageURL == packageURL })
            {
                removeRetainedPackageIfSafe(packageURL)
            }
            return false
        }
        if let oldURL = oldEntries.first(where: {
            $0.bundleIdentifier == info.bundleIdentifier
        })?.packageURL, oldURL != packageURL {
            removeRetainedPackageIfSafe(oldURL)
        }
        log.info("library", "Imported \(info.displayName) \(info.versionString)")
        return true
    }

    /// A collision-free name inside the workspace Imports directory.
    private func uniqueDestination(for url: URL) -> URL {
        let directory = AppEnvironment.workspaceDirectory
            .appendingPathComponent("Imports", isDirectory: true)
        let incoming = URL(fileURLWithPath: url.lastPathComponent)
        let rawStem = incoming.deletingPathExtension().lastPathComponent
        let stem = rawStem.isEmpty || rawStem == "." || rawStem == ".."
            ? "Imported App" : rawStem
        let incomingExtension = incoming.pathExtension.lowercased()
        let fileExtension = ["ipa", "tipa"].contains(incomingExtension)
            ? incomingExtension : "ipa"
        let candidate = directory.appendingPathComponent("\(stem).\(fileExtension)")
        guard FileManager.default.fileExists(atPath: candidate.path) else { return candidate }
        return directory.appendingPathComponent(
            "\(stem)-\(UUID().uuidString.prefix(8)).\(fileExtension)")
    }

    private func copyIntoWorkspace(_ url: URL) -> URL? {
        let destination = uniqueDestination(for: url)
        do {
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: destination)
            return destination
        } catch {
            return nil
        }
    }

    /// Only remove a superseded library-owned IPA/TIPA, never an arbitrary
    /// path restored from an old or malformed Library record.
    private func removeRetainedPackageIfSafe(_ url: URL) {
        let workspace = AppEnvironment.workspaceDirectory.standardizedFileURL
            .resolvingSymlinksInPath()
        let importsDirectory = workspace.appendingPathComponent("Imports", isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath()
        let originalValues = try? url.resourceValues(
            forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        guard originalValues?.isRegularFile == true,
            originalValues?.isSymbolicLink != true,
            importsDirectory.path.hasPrefix(workspace.path + "/"),
            resolved.isFileURL,
            resolved.path.hasPrefix(importsDirectory.path + "/"),
            ["ipa", "tipa"].contains(resolved.pathExtension.lowercased()),
            let values = try? resolved.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
            values.isRegularFile == true, values.isSymbolicLink != true
        else { return }
        try? FileManager.default.removeItem(at: resolved)
    }

    // MARK: - Updates

    /// Marks an entry with a newer version found in the catalog.
    ///
    /// Update discovery reflects published source metadata independently of
    /// signing readiness; export/sign actions enforce identity prerequisites.
    func checkForUpdate(bundleIdentifier: String, catalog: SourceCatalog) {
        guard let index = entries.firstIndex(where: { $0.bundleIdentifier == bundleIdentifier }) else {
            return
        }
        guard entries[index].updateComparisonVersion.isValid,
            let newest = newestPublishedVersion(
                bundleIdentifier: bundleIdentifier, catalog: catalog,
                excluding: entries[index].skippedVersion),
            newest.parsedVersion > entries[index].updateComparisonVersion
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

    /// Marks every entry against the current source catalog. Identity
    /// readiness is checked only when the user starts a signing action.
    func checkForUpdates(catalog: SourceCatalog) {
        var updatedEntries = entries
        for index in updatedEntries.indices {
            guard updatedEntries[index].updateComparisonVersion.isValid,
                let newest = newestPublishedVersion(
                    bundleIdentifier: updatedEntries[index].bundleIdentifier,
                    catalog: catalog,
                    excluding: updatedEntries[index].skippedVersion),
                newest.parsedVersion > updatedEntries[index].updateComparisonVersion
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

    private func newestPublishedVersion(
        bundleIdentifier: String, catalog: SourceCatalog, excluding skippedVersion: String? = nil
    ) -> AppVersion? {
        let skipped = skippedVersion.map { VersionNumber($0) }
        return catalog.sources
            .flatMap { source in
                source.apps.filter { $0.bundleIdentifier == bundleIdentifier }
                    .flatMap(\.versions)
            }
            .filter { version in
                version.parsedVersion.isValid
                    && (skipped.map { version.parsedVersion != $0 } ?? true)
            }
            .max { lhs, rhs in
                if lhs.parsedVersion != rhs.parsedVersion {
                    return lhs.parsedVersion < rhs.parsedVersion
                }
                if lhs.channel != rhs.channel { return lhs.channel != nil }
                return (lhs.date ?? .distantPast) < (rhs.date ?? .distantPast)
            }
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
                if entries[index].packageURL == nil {
                    entries[index].versionString = app.versionString
                }
                entries[index].installedVersionString = app.versionString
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
                        status: .installed,
                        installedVersionString: app.versionString))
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
        entries[index].installedVersionString = entries[index].versionString
        entries[index].signedWith = signedWith
        entries[index].profileExpiry = profileExpiry
        entries[index].lastError = nil
        save()
    }

    func toggleFavorite(bundleIdentifier: String) {
        guard let index = entries.firstIndex(where: { $0.bundleIdentifier == bundleIdentifier }) else { return }
        entries[index].isFavorite.toggle()
        save()
    }

    func togglePinned(bundleIdentifier: String) {
        guard let index = entries.firstIndex(where: { $0.bundleIdentifier == bundleIdentifier }) else { return }
        entries[index].isPinned.toggle()
        save()
    }

    func remove(bundleIdentifier: String, deleteManagedPackage: Bool = false) {
        guard let removed = entries.first(where: { $0.bundleIdentifier == bundleIdentifier }) else { return }
        let previous = entries
        entries.removeAll { $0.bundleIdentifier == bundleIdentifier }
        guard save() else {
            entries = previous
            return
        }
        if deleteManagedPackage, let packageURL = removed.packageURL,
            !entries.contains(where: { $0.packageURL == packageURL })
        {
            removeRetainedPackageIfSafe(packageURL)
        }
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
