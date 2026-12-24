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
    private let workspaceDirectory: URL
    private var packageTransactions = Set<String>()

    struct BatchRemovalResult: Identifiable, Equatable {
        enum Status: String, Equatable { case succeeded, failed, skipped }
        let bundleIdentifier: String
        let status: Status
        let detail: String
        var id: String { bundleIdentifier }
    }

    init(
        inspector: IPAInspector, log: StoreLog = .shared, fileURL: URL? = nil,
        workspaceDirectory: URL = AppEnvironment.workspaceDirectory
    ) {
        self.inspector = inspector
        self.log = log
        self.workspaceDirectory = workspaceDirectory
        if let fileURL {
            self.fileURL = fileURL
        } else {
            self.fileURL = workspaceDirectory.appendingPathComponent("library.json")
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
    func hasIdenticalPackage(bundleIdentifier: String, to sourceURL: URL) async -> Bool {
        let candidates = entries.filter { $0.bundleIdentifier == bundleIdentifier }
            .compactMap(\.packageURL)
        return await Task.detached(priority: .utility) {
            func digest(_ url: URL) -> String? {
                guard url.isFileURL, ["ipa", "tipa"].contains(url.pathExtension.lowercased()),
                    let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                    values.isRegularFile == true, values.isSymbolicLink != true
                else { return nil }
                return try? InstallPipeline.artifactSHA256(at: url)
            }
            guard let wanted = digest(sourceURL) else { return false }
            return candidates.contains { digest($0) == wanted }
        }.value
    }

    /// Synchronous inspection for small, noninteractive call sites.
    func inspectPackage(at url: URL) -> AppBundleInfo? {
        guard url.isFileURL,
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
            values.isRegularFile == true, values.isSymbolicLink != true
        else { return nil }
        return try? inspector.inspect(contentsOf: url)
    }

    /// Performs package inspection away from the UI actor and forwards
    /// cancellation into the archive reader.
    func inspectPackageInBackground(at url: URL) async -> AppBundleInfo? {
        guard url.isFileURL,
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
            values.isRegularFile == true, values.isSymbolicLink != true
        else { return nil }
        let inspector = self.inspector
        let task = Task.detached(priority: .utility) { try? inspector.inspect(contentsOf: url) }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Coordinates a Files selection into app-owned staging and routes it through
    /// the same validated, transactional adoption path as storefront downloads.
    func importPackage(at url: URL) async {
        guard Self.isSafePackageURL(url) else {
            importError = "Select a readable regular IPA/TIPA package."
            return
        }
        let staging = workspaceDirectory.appendingPathComponent("IncomingImports", isDirectory: true)
        let staged: URL
        do {
            staged = try await Task.detached(priority: .utility) {
                try SecurityScopedFileCopier.copy(
                    from: url, to: staging, maximumSize: 8_589_934_592)
            }.value
        } catch {
            importError = "The package could not be staged safely: \(error.localizedDescription)"
            return
        }
        guard await importStagedPackage(at: staged) != nil else {
            removeRetainedPackageIfSafe(staged)
            return
        }
    }

    /// Validates and adopts an app-owned staged IPA/TIPA. Replacements append
    /// lineage and preserve the prior managed archive after the index commits.
    @discardableResult
    func importStagedPackage(
        at url: URL,
        origin: LibraryEntry.Origin = .file,
        sourceProvenance: LibraryEntry.SourceProvenance? = nil,
        replaceExisting: Bool = false,
        expectedBundleIdentifier: String? = nil,
        expectedVersion: String? = nil,
        expectedPackageSHA256: String? = nil,
        expectedExistingSHA256: String? = nil
    ) async -> URL? {
        guard Self.isSafePackageURL(url),
            let fileSize = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
            fileSize >= 0, Int64(fileSize) <= 8_589_934_592
        else {
            importError = "The staged input must be a regular IPA/TIPA within the 8 GiB limit."
            return nil
        }
        do {
            let integrity = await IPAPackageIntegrityValidator().validateInBackground(url)
            guard integrity.status != .blocked, integrity.status != .unavailable,
                let verifiedReport = integrity.inspection
            else {
                importError = integrity.findings.map(\.message).joined(separator: " ")
                return nil
            }
            let inspector = self.inspector
            let (info, packageDigest) = try await Task.detached(priority: .utility) {
                (try inspector.inspect(contentsOf: url), try InstallPipeline.artifactSHA256(at: url))
            }.value
            guard packageDigest.lowercased() == verifiedReport.packageSHA256.lowercased() else {
                importError = "The package changed while validation was running. Nothing was adopted."
                return nil
            }
            if let expectedPackageSHA256,
                packageDigest.caseInsensitiveCompare(expectedPackageSHA256) != .orderedSame
            {
                importError = "The candidate bytes changed after review. Reinspect before replacing anything."
                return nil
            }
            guard packageTransactions.insert(info.bundleIdentifier).inserted else {
                importError = "Another package transaction for this bundle is in progress. The staged package remains available for retry."
                return nil
            }
            defer { packageTransactions.remove(info.bundleIdentifier) }
            let expectedIdentity: ExpectedPackageIdentity? = {
                guard let expectedBundleIdentifier, let expectedVersion else { return nil }
                return ExpectedPackageIdentity(
                    bundleIdentifier: expectedBundleIdentifier, version: expectedVersion)
            }()
            guard (expectedBundleIdentifier == nil && expectedVersion == nil)
                || expectedIdentity?.matches(
                    bundleIdentifier: info.bundleIdentifier, version: info.versionString) == true
            else {
                importError = "The downloaded package does not match the selected bundle/version. Nothing was replaced."
                return nil
            }
            let existing = entries.first { $0.bundleIdentifier == info.bundleIdentifier }
            let existingDigest = await digest(of: existing?.packageURL)
            if let expectedExistingSHA256,
                existingDigest?.caseInsensitiveCompare(expectedExistingSHA256) != .orderedSame
            {
                importError = "The retained package changed after review. The replacement was not applied."
                return nil
            }
            guard entries.first(where: { $0.bundleIdentifier == info.bundleIdentifier }) == existing else {
                importError = "The Library entry changed during validation. Review it and retry."
                return nil
            }
            if let existing, existingDigest == packageDigest, let existingURL = existing.packageURL {
                if url.standardizedFileURL != existingURL.standardizedFileURL {
                    removeRetainedPackageIfSafe(url)
                }
                importError = "This exact package is already stored in your Library."
                return existingURL
            }
            if existing != nil, !replaceExisting {
                importError = "A different package for this bundle is already in your Library. Explicitly confirm replacement first; the existing package remains unchanged."
                return nil
            }
            let destination = uniqueDestination(for: url)
            do {
                try await Task.detached(priority: .utility) {
                    try FileManager.default.createDirectory(
                        at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try FileManager.default.moveItem(at: url, to: destination)
                }.value
            } catch {
                importError = "The validated package could not be moved into Library storage: \(error.localizedDescription)"
                return nil
            }
            let movedIntegrity = await IPAPackageIntegrityValidator().validateInBackground(destination)
            let movedDigest = await digest(of: destination)
            guard movedIntegrity.status == .valid || movedIntegrity.status == .warnings,
                movedIntegrity.inspection?.packageSHA256.caseInsensitiveCompare(packageDigest) == .orderedSame,
                movedDigest?.caseInsensitiveCompare(packageDigest) == .orderedSame
            else {
                do {
                    try await Task.detached(priority: .utility) {
                        try FileManager.default.moveItem(at: destination, to: url)
                    }.value
                    importError = "The package failed post-move revalidation. The staged candidate was restored; the current Library entry remains unchanged."
                } catch {
                    importError = "The package failed post-move revalidation and could not be restored. It remains in Library storage for recovery."
                }
                return nil
            }
            let latestExistingDigest = await digest(of: existing?.packageURL)
            guard entries.first(where: { $0.bundleIdentifier == info.bundleIdentifier })?.packageURL
                    == existing?.packageURL,
                latestExistingDigest == existingDigest
            else {
                do {
                    try await Task.detached(priority: .utility) {
                        try FileManager.default.moveItem(at: destination, to: url)
                    }.value
                    importError = "The retained package changed during replacement. The validated staged package was restored; retry after reviewing the Library."
                } catch {
                    importError = "The retained package changed during replacement and the staged archive could not be restored. It remains in Library storage at \(destination.lastPathComponent)."
                }
                return nil
            }
            let operation: LibraryEntry.PackageLineage.Operation
            if existing != nil { operation = .replaced }
            else if case .source = origin { operation = .downloaded }
            else { operation = .imported }
            guard adopt(
                info: info, packageURL: destination, origin: origin,
                sourceProvenance: sourceProvenance,
                packageSHA256: packageDigest, parentSHA256: existingDigest,
                operation: operation, removePackageOnFailure: false)
            else {
                let reason = persistenceError ?? "The Library index could not be saved."
                do {
                    try await Task.detached(priority: .utility) {
                        try FileManager.default.moveItem(at: destination, to: url)
                    }.value
                    importError = reason + " The staged package was restored for retry."
                } catch {
                    importError = reason + " The validated package remains in Library storage for recovery."
                }
                return nil
            }
            importError = nil
            return destination
        } catch {
            importError = "Could not validate that package: \(error.localizedDescription)"
            log.error("library", "Staged package import failed: \(error.localizedDescription)")
            return nil
        }
    }

    /// Records a re-packed derivative only after the production validator,
    /// inspected bundle identity, package digest, and current parent digest agree.
    func recordEditedPackage(bundleIdentifier: String, at url: URL) async -> Bool {
        guard let original = entries.first(where: { $0.bundleIdentifier == bundleIdentifier }),
            let parentURL = original.packageURL,
            Self.isSafePackageURL(url),
            packageTransactions.insert(bundleIdentifier).inserted
        else { return false }
        defer { packageTransactions.remove(bundleIdentifier) }
        let workspace = workspaceDirectory.standardizedFileURL.resolvingSymlinksInPath()
        let exports = workspace.appendingPathComponent("IPAExports", isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath()
        let output = url.standardizedFileURL.resolvingSymlinksInPath()
        guard exports.path.hasPrefix(workspace.path + "/"),
            output.path.hasPrefix(exports.path + "/")
        else {
            importError = "Edited exports must remain inside KagiStore's IPAExports workspace."
            return false
        }
        guard let parentDigest = await digest(of: parentURL) else {
            importError = "The retained parent package could not be hashed; no edit lineage was recorded."
            return false
        }
        let validation = await IPAPackageIntegrityValidator().validateInBackground(output)
        guard validation.status != .blocked, validation.status != .unavailable,
            let report = validation.inspection,
            report.bundleIdentifier == bundleIdentifier,
            let outputDigest = await digest(of: output),
            outputDigest.caseInsensitiveCompare(report.packageSHA256) == .orderedSame
        else {
            importError = "The edited copy did not pass package validation or bundle/digest verification. No lineage was recorded."
            return false
        }
        guard await digest(of: parentURL) == parentDigest,
            let index = entries.firstIndex(where: { $0.bundleIdentifier == bundleIdentifier }),
            entries[index] == original,
            let lineage = LibraryEntry.PackageLineage(
                operation: .edited, packageSHA256: outputDigest,
                parentSHA256: parentDigest, packageURL: output,
                sourceProvenance: original.sourceProvenance)
        else {
            importError = "The retained parent or Library entry changed during validation. No edit lineage was recorded."
            return false
        }
        let previous = entries
        entries[index].packageLineage = Array((entries[index].packageLineage + [lineage]).suffix(100))
        guard save() else {
            entries = previous
            importError = persistenceError ?? "Edited-package lineage could not be saved."
            return false
        }
        importError = nil
        return true
    }

    /// Preserves a second publication attribution when its downloaded archive
    /// is byte-identical to the current retained package; original attribution
    /// is never silently overwritten.
    func recordIdenticalPackageObservation(
        bundleIdentifier: String, downloadedURL: URL,
        sourceProvenance: LibraryEntry.SourceProvenance
    ) async -> Bool {
        guard let original = entries.first(where: { $0.bundleIdentifier == bundleIdentifier }),
            let retainedURL = original.packageURL,
            packageTransactions.insert(bundleIdentifier).inserted
        else { return false }
        defer { packageTransactions.remove(bundleIdentifier) }
        guard sourceProvenance.appRecordID == bundleIdentifier,
            sourceProvenance.version == original.versionString,
            let downloadedDigest = await digest(of: downloadedURL),
            let retainedDigest = await digest(of: retainedURL),
            downloadedDigest == retainedDigest,
            let index = entries.firstIndex(where: { $0.bundleIdentifier == bundleIdentifier }),
            entries[index] == original,
            let lineage = LibraryEntry.PackageLineage(
                operation: .downloaded, packageSHA256: downloadedDigest,
                parentSHA256: retainedDigest, packageURL: retainedURL,
                sourceProvenance: sourceProvenance)
        else { return false }
        let previous = entries
        entries[index].packageLineage = Array((entries[index].packageLineage + [lineage]).suffix(100))
        guard save() else {
            entries = previous
            return false
        }
        return true
    }

    /// Inserts the entry or refreshes the existing one for the same bundle.
    @discardableResult
    private func adopt(
        info: AppBundleInfo,
        packageURL: URL?,
        origin: LibraryEntry.Origin = .file,
        sourceProvenance: LibraryEntry.SourceProvenance? = nil,
        packageSHA256: String,
        parentSHA256: String? = nil,
        operation: LibraryEntry.PackageLineage.Operation,
        removePackageOnFailure: Bool = true
    ) -> Bool {
        let oldEntries = entries
        guard let lineage = LibraryEntry.PackageLineage(
            operation: operation, packageSHA256: packageSHA256,
            parentSHA256: parentSHA256, packageURL: packageURL,
            sourceProvenance: sourceProvenance)
        else { return false }
        if let index = entries.firstIndex(where: { $0.bundleIdentifier == info.bundleIdentifier }) {
            var priorLineage = entries[index].packageLineage
            if operation == .replaced,
                let previousDigest = parentSHA256,
                let previousURL = entries[index].packageURL,
                !priorLineage.contains(where: {
                    $0.packageSHA256 == previousDigest
                        && $0.packageURL == previousURL
                        && $0.sourceProvenance == entries[index].sourceProvenance
                })
            {
                let previousOperation: LibraryEntry.PackageLineage.Operation = {
                    if case .source = entries[index].origin { return .downloaded }
                    return .imported
                }()
                if let previous = LibraryEntry.PackageLineage(
                    operation: previousOperation, packageSHA256: previousDigest,
                    packageURL: previousURL, sourceProvenance: entries[index].sourceProvenance)
                {
                    priorLineage.append(previous)
                }
            }
            entries[index].versionString = info.versionString
            entries[index].name = info.displayName
            entries[index].origin = origin
            entries[index].sourceProvenance = sourceProvenance
            entries[index].importedAt = Date()
            entries[index].packageURL = packageURL
            entries[index].packageLineage = Array((priorLineage + [lineage]).suffix(100))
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
                    packageURL: packageURL,
                    packageLineage: [lineage]))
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
        if operation != .replaced,
            let oldURL = oldEntries.first(where: {
                $0.bundleIdentifier == info.bundleIdentifier
            })?.packageURL,
            oldURL != packageURL
        {
            removeRetainedPackageIfSafe(oldURL)
        }
        log.info("library", "Imported \(info.displayName) \(info.versionString)")
        return true
    }

    private static func isSafePackageURL(_ url: URL) -> Bool {
        guard url.isFileURL,
            ["ipa", "tipa"].contains(url.pathExtension.lowercased()),
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
            values.isRegularFile == true, values.isSymbolicLink != true
        else { return false }
        return true
    }

    private func digest(of url: URL?) async -> String? {
        guard let url, Self.isSafePackageURL(url) else { return nil }
        return await Task.detached(priority: .utility) {
            try? InstallPipeline.artifactSHA256(at: url)
        }.value
    }

    /// A collision-free name inside the workspace Imports directory.
    private func uniqueDestination(for url: URL) -> URL {
        let directory = workspaceDirectory.appendingPathComponent("Imports", isDirectory: true)
        let incoming = URL(fileURLWithPath: url.lastPathComponent)
        let rawStem = incoming.deletingPathExtension().lastPathComponent
        let safeScalars = rawStem.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0) || $0 == " " || $0 == "-" || $0 == "_"
        }
        let sanitizedStem = safeScalars.prefix(80).map { String($0) }.joined()
        let stem = sanitizedStem.isEmpty ? "Imported App" : sanitizedStem
        let incomingExtension = incoming.pathExtension.lowercased()
        let fileExtension = ["ipa", "tipa"].contains(incomingExtension)
            ? incomingExtension : "ipa"
        var candidate = directory.appendingPathComponent("\(stem).\(fileExtension)")
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent(
                "\(stem)-\(UUID().uuidString.prefix(12)).\(fileExtension)")
        }
        return candidate
    }

    /// Only remove regular packages under managed Import staging folders,
    /// never an arbitrary path restored from an old or malformed Library record.
    private func removeRetainedPackageIfSafe(_ url: URL) {
        let workspace = workspaceDirectory.standardizedFileURL
            .resolvingSymlinksInPath()
        let managedDirectories = ["Imports", "IncomingImports"].map {
            workspace.appendingPathComponent($0, isDirectory: true)
                .standardizedFileURL.resolvingSymlinksInPath()
        }
        let originalValues = try? url.resourceValues(
            forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        guard originalValues?.isRegularFile == true,
            originalValues?.isSymbolicLink != true,
            managedDirectories.contains(where: { $0.path.hasPrefix(workspace.path + "/")
                && resolved.path.hasPrefix($0.path + "/") }),
            resolved.isFileURL,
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

    /// Removes selected Library records in one atomic index save. Archives are
    /// deliberately retained; bulk removal never deletes package bytes.
    func removeBatch(bundleIdentifiers: [String]) -> [BatchRemovalResult] {
        var seen = Set<String>()
        let requested = bundleIdentifiers.filter { seen.insert($0).inserted }
        guard !requested.isEmpty else { return [] }
        let busy = Set(requested.filter { packageTransactions.contains($0) })
        let present = Set(entries.map(\.bundleIdentifier))
        let eligible = requested.filter { present.contains($0) && !busy.contains($0) }
        let skipped = requested.filter { !present.contains($0) || busy.contains($0) }.map { identifier in
            BatchRemovalResult(bundleIdentifier: identifier, status: .skipped,
                detail: busy.contains(identifier) ? "A package transaction is active; retry after it finishes." : "The Library entry no longer exists.")
        }
        guard !eligible.isEmpty else { return skipped }
        let previous = entries
        let removing = Set(eligible)
        entries.removeAll { removing.contains($0.bundleIdentifier) }
        guard save() else {
            entries = previous
            return skipped + eligible.map {
                BatchRemovalResult(bundleIdentifier: $0, status: .failed,
                    detail: persistenceError ?? "The Library index save failed; no selected records were removed.")
            }
        }
        return skipped + eligible.map {
            BatchRemovalResult(bundleIdentifier: $0, status: .succeeded,
                detail: "Removed from the Library index. Stored package files were preserved.")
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
