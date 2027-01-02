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
    /// What the last device listing did, and the presence it established.
    ///
    /// Shared with the installation queue through one refresh: the Library and
    /// the queue read the same page, so they cannot disagree about a device.
    @Published private(set) var devicePresence: DevicePresenceSnapshot = .empty
    /// Secret-free diagnostics of the device link, for the section that explains
    /// why presence is unknown.
    @Published private(set) var deviceListingDiagnostics: DeviceLinkDiagnostics = .unavailable
    /// Per-device app observations survive switching between paired devices.
    @Published private(set) var deviceAppLedger = DeviceAppLedger()

    private let inspector: IPAInspector
    private let log: StoreLog
    private let fileURL: URL
    private var listingRecordURL: URL
    private var deviceAppLedgerURL: URL
    private let workspaceDirectory: URL
    private var packageTransactions = Set<String>()
    private var operationHistory: LibraryManagementStore?

    /// A corrupt or hostile index must not trigger unbounded allocation or
    /// create ambiguous duplicate bundle-identifier rows during restoration.
    private static let maximumPersistedIndexBytes = 16 * 1_024 * 1_024
    private static let maximumPersistedEntries = 10_000
    private static let maximumPersistedDeviceLedgerBytes = 8 * 1_024 * 1_024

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
        self.listingRecordURL = self.fileURL.deletingLastPathComponent()
            .appendingPathComponent("device-listing.json")
        self.deviceAppLedgerURL = self.fileURL.deletingLastPathComponent()
            .appendingPathComponent("device-app-ledger.json")
    }

    func configureOperationHistory(_ history: LibraryManagementStore) {
        operationHistory = history
    }

    // MARK: - Persistence

    func load() {
        loadDeviceAppLedger()
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            let values = try fileURL.resourceValues(forKeys: [
                .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
            ])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                let fileSize = values.fileSize, fileSize >= 0,
                fileSize <= Self.maximumPersistedIndexBytes
            else {
                throw CocoaError(.fileReadCorruptFile)
            }

            let data = try Data(contentsOf: fileURL, options: [.mappedIfSafe])
            guard data.count <= Self.maximumPersistedIndexBytes else {
                throw CocoaError(.fileReadTooLarge)
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let restored = try decoder.decode([LibraryEntry].self, from: data)
            guard restored.count <= Self.maximumPersistedEntries,
                Set(restored.map(\.bundleIdentifier)).count == restored.count
            else {
                throw CocoaError(.fileReadCorruptFile)
            }

            // Publish only after the entire index passes structural checks.
            entries = restored
            loadDeviceListingRecord()
            revision &+= 1
            persistenceError = nil
        } catch {
            persistenceError = "The saved Library could not be read safely. The original index and package files were left untouched."
            log.error("library", "Library index failed bounded structural validation.")
        }
    }

    @discardableResult
    func save() -> Bool {
        revision &+= 1
        do {
            guard entries.count <= Self.maximumPersistedEntries else {
                throw CocoaError(.fileWriteOutOfSpace)
            }
            if FileManager.default.fileExists(atPath: fileURL.path) {
                let values = try fileURL.resourceValues(forKeys: [
                    .isRegularFileKey, .isSymbolicLinkKey,
                ])
                guard values.isRegularFile == true, values.isSymbolicLink != true else {
                    throw CocoaError(.fileWriteInvalidFileName)
                }
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(entries)
            guard data.count <= Self.maximumPersistedIndexBytes else {
                throw CocoaError(.fileWriteOutOfSpace)
            }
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

    /// Runs the production package validator against the currently indexed,
    /// managed archive and records the result only if its digest stayed stable.
    func validateRetainedPackage(bundleIdentifier: String) async -> IPAPackageIntegrityValidator.Result? {
        guard let entry = entries.first(where: { $0.bundleIdentifier == bundleIdentifier }),
            let url = entry.packageURL, Self.isSafePackageURL(url),
            url.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(
                workspaceDirectory.standardizedFileURL.resolvingSymlinksInPath().path + "/"),
            packageTransactions.insert(bundleIdentifier).inserted
        else {
            operationHistory?.record(
                .validatePackage, outcome: .skipped,
                packageIdentifier: bundleIdentifier,
                detail: "No safe retained package is available, or another transaction is active.")
            return nil
        }
        defer { packageTransactions.remove(bundleIdentifier) }
        let digestBefore = await digest(of: url)
        let result = await IPAPackageIntegrityValidator().validateInBackground(url)
        guard !Task.isCancelled else {
            operationHistory?.record(
                .validatePackage, outcome: .cancelled,
                packageIdentifier: bundleIdentifier, packageSHA256: digestBefore,
                sourceName: url.lastPathComponent,
                detail: "Retained-package validation was cancelled; no validation state was inferred.", retryEligible: true)
            return result
        }
        let digestAfter = await digest(of: url)
        guard digestBefore != nil, digestBefore == digestAfter,
            entries.first(where: { $0.bundleIdentifier == bundleIdentifier }) == entry
        else {
            operationHistory?.record(
                .validatePackage, outcome: .failed,
                packageIdentifier: bundleIdentifier, packageSHA256: digestBefore,
                sourceName: url.lastPathComponent,
                detail: "The package bytes or Library pointer changed during validation; no result was associated with the current entry.",
                retryEligible: true)
            return result
        }
        operationHistory?.recordValidation(result, entry: entry, digest: digestAfter)
        return result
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
        importError = nil
        var historyOperation: LibraryManagementStore.Operation =
            replaceExisting
            ? .replacePackage : .importPackage
        var historyOutcome: LibraryManagementStore.Outcome = .failed
        var historyIdentifier = expectedBundleIdentifier
        var historyDigest: String?
        var historyDestination: String?
        defer {
            let detail =
                importError
                ?? (historyOutcome == .succeeded
                    ? "Package validated, adopted, and persisted in the Library index."
                    : historyOutcome == .skipped
                        ? "The exact package bytes were already retained; no replacement was performed."
                        : "Package import or replacement did not complete; inspect the Library error and retry only after review.")
            operationHistory?.record(
                historyOperation, outcome: historyOutcome,
                packageIdentifier: historyIdentifier, packageSHA256: historyDigest,
                sourceName: url.lastPathComponent, destinationName: historyDestination,
                detail: detail, retryEligible: historyOutcome == .failed)
        }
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
            historyIdentifier = info.bundleIdentifier
            historyDigest = packageDigest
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
            guard
                (expectedBundleIdentifier == nil && expectedVersion == nil)
                    || expectedIdentity?.matches(
                        bundleIdentifier: info.bundleIdentifier, version: info.versionString) == true
            else {
                importError = "The downloaded package does not match the selected bundle/version. Nothing was replaced."
                return nil
            }
            let existing = entries.first { $0.bundleIdentifier == info.bundleIdentifier }
            if existing != nil, sourceProvenance != nil { historyOperation = .updatePackage }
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
                historyOutcome = .skipped
                historyDestination = existingURL.lastPathComponent
                return existingURL
            }
            if existing != nil, !replaceExisting {
                importError =
                    "A different package for this bundle is already in your Library. Explicitly confirm replacement first; the existing package remains unchanged."
                return nil
            }
            // Preserve the exact previous package before publishing a replacement.
            // If the copy cannot be made, abort rather than leave the user without rollback.
            if let existing, replaceExisting, let previousArchive = existing.packageURL {
                do {
                    _ = try await UpdateRollbackStore().createBackup(
                        bundleIdentifier: existing.bundleIdentifier,
                        appName: existing.name,
                        version: existing.versionString,
                        archiveURL: previousArchive)
                } catch {
                    importError =
                        "The previous build could not be secured as a rollback copy. The update was not applied: \(error.localizedDescription)"
                    return nil
                }
            }
            let destination = uniqueDestination(for: url)
            historyDestination = destination.lastPathComponent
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
                    importError =
                        "The package failed post-move revalidation. The staged candidate was restored; the current Library entry remains unchanged."
                } catch {
                    importError =
                        "The package failed post-move revalidation and could not be restored. It remains in Library storage for recovery."
                }
                return nil
            }
            let latestExistingDigest = await digest(of: existing?.packageURL)
            guard
                entries.first(where: { $0.bundleIdentifier == info.bundleIdentifier })?.packageURL
                    == existing?.packageURL,
                latestExistingDigest == existingDigest
            else {
                do {
                    try await Task.detached(priority: .utility) {
                        try FileManager.default.moveItem(at: destination, to: url)
                    }.value
                    importError =
                        "The retained package changed during replacement. The validated staged package was restored; retry after reviewing the Library."
                } catch {
                    importError =
                        "The retained package changed during replacement and the staged archive could not be restored. It remains in Library storage at \(destination.lastPathComponent)."
                }
                return nil
            }
            let operation: LibraryEntry.PackageLineage.Operation
            if existing != nil {
                operation = .replaced
            } else if case .source = origin {
                operation = .downloaded
            } else {
                operation = .imported
            }
            guard
                adopt(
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
            historyOutcome = .succeeded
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
        importError = nil
        var operationOutcome: LibraryManagementStore.Outcome = .failed
        var editedDigest: String?
        defer {
            operationHistory?.record(
                .editPackage, outcome: operationOutcome,
                packageIdentifier: bundleIdentifier, packageSHA256: editedDigest,
                sourceName: url.lastPathComponent, destinationName: url.lastPathComponent,
                detail: importError
                    ?? (operationOutcome == .succeeded
                        ? "Edited package validated and recorded in package lineage."
                        : "Edited package validation or lineage persistence failed."),
                retryEligible: operationOutcome == .failed)
        }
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
        editedDigest = outputDigest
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
        operationOutcome = .succeeded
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
        operationHistory?.record(
            .updatePackage, outcome: .succeeded,
            packageIdentifier: bundleIdentifier, packageSHA256: downloadedDigest,
            sourceName: downloadedURL.lastPathComponent, destinationName: retainedURL.lastPathComponent,
            provenanceSummary:
                "\(sourceProvenance.feedID.host ?? "source") · \(sourceProvenance.appRecordID) · \(sourceProvenance.version) · \(sourceProvenance.linkID)",
            detail: "A byte-identical publication was observed; existing package bytes and original attribution were preserved.")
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
        guard
            let lineage = LibraryEntry.PackageLineage(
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
            entries[index].isOffloaded = false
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
        let fileExtension =
            ["ipa", "tipa"].contains(incomingExtension)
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
            managedDirectories.contains(where: {
                $0.path.hasPrefix(workspace.path + "/")
                    && resolved.path.hasPrefix($0.path + "/")
            }),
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

    /// Saves or clears the publisher preference used to rank this app's update candidates.
    /// This does not start a download or bypass the explicit release-selection flow.
    func setPreferredUpdateSource(bundleIdentifier: String, sourceURL: URL?) {
        guard let index = entries.firstIndex(where: { $0.bundleIdentifier == bundleIdentifier }) else {
            return
        }
        let identity: URL?
        if let sourceURL {
            guard let stable = LibraryEntry.stableFeedIdentity(for: sourceURL) else { return }
            identity = stable
        } else {
            identity = nil
        }
        guard entries[index].preferredUpdateSourceURL != identity else { return }
        entries[index].preferredUpdateSourceURL = identity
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

    // MARK: - Device presence

    /// Applies the outcome and snapshot of one device listing.
    ///
    /// The caller performs exactly one listing fetch and hands the same result to
    /// the installation queue; this method only interprets it. A page that was
    /// unavailable, refused, incomplete, stale or a duplicate changes nothing, and
    /// no application looks absent because a listing failed.
    @discardableResult
    func applyDevicePresence(
        _ apply: DeviceListingApply,
        snapshot: DevicePresenceSnapshot,
        diagnostics: DeviceLinkDiagnostics? = nil,
        now: Date = Date()
    ) -> DeviceListingApply {
        devicePresence = snapshot
        if let diagnostics { deviceListingDiagnostics = diagnostics }
        persistDeviceListingRecord()
        guard case .applied(let page) = apply else { return apply }
        reconcile(page: page)
        return apply
    }

    /// What the Library may say about one app's presence on the device.
    func presence(for bundleIdentifier: String, now: Date = Date()) -> AppPresence {
        devicePresence.presence(of: bundleIdentifier, now: now)
    }

    /// Presence together with its currency, for rows and detail screens.
    ///
    /// A row may only show a historical answer through this call, so the badge
    /// and the "Last known" wording always come from the same snapshot.
    func presenceAnswer(for bundleIdentifier: String, now: Date = Date()) -> DevicePresenceAnswer {
        devicePresence.presenceAnswer(of: bundleIdentifier, now: now)
    }

    /// What a restart may still say about the last successful listing.
    var deviceListingHistory: DeviceListingHistory? { devicePresence.history }

    /// Per-device installation observations for this app, newest device first.
    func deviceInstallations(for bundleIdentifier: String) -> [DeviceAppLedger.Installation] {
        deviceAppLedger.installations(for: bundleIdentifier)
    }

    /// One line about the most recent listing attempt.
    func deviceListingStatus(now: Date = Date()) -> String {
        devicePresence.refreshStatus(now: now)
    }

    /// Presence for every indexed entry, for list rows.
    func presenceByBundleIdentifier(now: Date = Date()) -> [String: AppPresence] {
        var result: [String: AppPresence] = [:]
        for entry in entries {
            result[entry.bundleIdentifier] = devicePresence.presence(
                of: entry.bundleIdentifier, now: now)
        }
        return result
    }

    /// Reconciles a retrieved page into the existing library records.
    ///
    /// It never removes local entries or overwrites package paths. Presence on the
    /// device sets `.installed`; absence from a *complete* page clears it back to
    /// something the library can support, without inventing an error.
    @discardableResult
    func reconcile(page: DeviceListingPage) -> Int {
        do {
            if try deviceAppLedger.apply(page: page) { persistDeviceAppLedger() }
        } catch {
            log.error("library", "Device-scoped app history rejected a listing outside its safe bounds.")
        }
        var changed = 0
        // Only valid, sideloaded records establish presence. A system/App Store
        // record with the same bundle identifier must not keep a sideloaded
        // Library entry marked as installed.
        var observedSideloaded = Set<String>()

        for app in page.apps where app.isSideloaded {
            let identifier = app.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = app.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !identifier.isEmpty, identifier.contains("."),
                !name.isEmpty, observedSideloaded.insert(identifier).inserted
            else { continue }

            let version = app.versionString.trimmingCharacters(in: .whitespacesAndNewlines)
            if let index = entries.firstIndex(where: { $0.bundleIdentifier == identifier }) {
                let previous = entries[index]
                entries[index].name = name
                if entries[index].packageURL == nil, !version.isEmpty {
                    entries[index].versionString = version
                }
                if !version.isEmpty {
                    entries[index].installedVersionString = version
                }
                if let observedBuild = app.buildVersion,
                    let recordedBuild = entries[index].installedBuildProvenance,
                    observedBuild != recordedBuild.buildVersion
                {
                    // The device now reports a different CFBundleVersion. The
                    // previous artifact must not be presented as this installed build.
                    entries[index].installedBuildProvenance = nil
                }
                entries[index].status = .installed
                entries[index].lastError = nil
                if entries[index] != previous { changed += 1 }
            } else {
                entries.append(
                    LibraryEntry(
                        bundleIdentifier: identifier,
                        name: name,
                        versionString: version.isEmpty ? "Unknown" : version,
                        origin: .link,
                        packageURL: nil,
                        status: .installed,
                        installedVersionString: version.isEmpty ? nil : version))
                changed += 1
            }
        }

        // Absence is authoritative only after a complete successful listing.
        // Compare against the validated sideloaded set, never the raw page (which
        // can also contain non-sideloaded/system records).
        if page.isComplete {
            for index in entries.indices where entries[index].status == .installed {
                let identifier = entries[index].bundleIdentifier
                guard !observedSideloaded.contains(identifier) else { continue }

                let previous = entries[index]
                entries[index].installedVersionString = nil
                entries[index].status = entries[index].packageURL == nil ? .imported : .ready
                if entries[index] != previous { changed += 1 }
            }
        }

        if changed > 0 { save() }
        return changed
    }

    private func loadDeviceListingRecord() {
        guard FileManager.default.fileExists(atPath: listingRecordURL.path) else { return }
        guard let data = try? Data(contentsOf: listingRecordURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let record = try? decoder.decode(DeviceListingRecord.self, from: data) else {
            return
        }
        devicePresence = record.restoredSnapshot
    }

    private func loadDeviceAppLedger() {
        guard FileManager.default.fileExists(atPath: deviceAppLedgerURL.path),
            let values = try? deviceAppLedgerURL.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
            values.isRegularFile == true, values.isSymbolicLink != true,
            let size = values.fileSize, size >= 0,
            size <= Self.maximumPersistedDeviceLedgerBytes,
            let data = try? Data(contentsOf: deviceAppLedgerURL),
            data.count <= Self.maximumPersistedDeviceLedgerBytes
        else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let restored = try? decoder.decode(DeviceAppLedger.self, from: data),
            restored.isStructurallyValid
        else {
            log.error("library", "Device-scoped app history failed bounded structural validation.")
            return
        }
        deviceAppLedger = restored
    }

    private func persistDeviceAppLedger() {
        do {
            if FileManager.default.fileExists(atPath: deviceAppLedgerURL.path) {
                let values = try deviceAppLedgerURL.resourceValues(
                    forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true else {
                    throw CocoaError(.fileWriteInvalidFileName)
                }
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(deviceAppLedger)
            guard data.count <= Self.maximumPersistedDeviceLedgerBytes else {
                throw CocoaError(.fileWriteOutOfSpace)
            }
            try FileManager.default.createDirectory(
                at: deviceAppLedgerURL.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try data.write(to: deviceAppLedgerURL, options: .atomic)
        } catch {
            log.error("library", "Device-scoped app history could not be persisted.")
        }
    }

    private func persistDeviceListingRecord() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        do {
            let data = try encoder.encode(DeviceListingRecord(snapshot: devicePresence))
            try FileManager.default.createDirectory(
                at: listingRecordURL.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try data.write(to: listingRecordURL, options: .atomic)
        } catch {
            log.error("library", "Device listing metadata could not be persisted.")
        }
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

    /// Records build provenance only after an authenticated device listing has
    /// independently confirmed the exact installed bundle and version.
    @discardableResult
    func recordVerifiedInstall(
        artifactURL: URL,
        deviceUDID: String,
        listing: DeviceAppListing,
        bundleIdentifier: String
    ) -> Bool {
        guard Self.isSafePackageURL(artifactURL),
            let index = entries.firstIndex(where: { $0.bundleIdentifier == bundleIdentifier }),
            let info = try? inspector.inspect(contentsOf: artifactURL),
            info.bundleIdentifier == bundleIdentifier,
            let digest = try? InstallPipeline.artifactSHA256(at: artifactURL)
        else { return false }

        do {
            _ = try DeviceInstallVerification.verify(
                listing: listing,
                deviceUDID: deviceUDID,
                bundleIdentifier: bundleIdentifier,
                expectedVersion: info.versionString,
                expectedBuildVersion: info.buildVersion)
        } catch {
            return false
        }

        guard
            let provenance = LibraryEntry.InstalledBuildProvenance(
                packageSHA256: digest,
                versionString: info.versionString,
                buildVersion: info.buildVersion,
                signedWith: entries[index].signedWith,
                deviceUDID: deviceUDID)
        else { return false }

        let previous = entries[index]
        entries[index].status = .installed
        entries[index].installedVersionString = info.versionString
        entries[index].installedBuildProvenance = provenance
        entries[index].lastError = nil
        guard save() else {
            entries[index] = previous
            return false
        }
        let verifiedRecord = DeviceAppRecord(
            bundleIdentifier: info.bundleIdentifier,
            name: info.displayName,
            versionString: info.versionString,
            buildVersion: info.buildVersion,
            isSideloaded: true)
        do {
            if try deviceAppLedger.recordVerifiedInstallation(
                verifiedRecord, deviceUDID: deviceUDID)
            {
                persistDeviceAppLedger()
            }
        } catch {
            log.error("library", "Verified install provenance could not be added to device history.")
        }
        return true
    }

    @discardableResult
    func recordProfileRefresh(
        bundleIdentifier: String,
        profileExpiries: [LibraryEntry.ProfileExpiryRecord]
    ) -> Bool {
        guard
            let index = entries.firstIndex(where: {
                $0.bundleIdentifier == bundleIdentifier
            }), !profileExpiries.isEmpty,
            profileExpiries.count <= 32,
            Set(profileExpiries.map(\.bundleIdentifier)).count == profileExpiries.count,
            profileExpiries.allSatisfy({
                BundleIdentifierPolicy.isValid($0.bundleIdentifier)
                    && $0.expiresAt > Date()
            })
        else { return false }
        let previous = entries[index]
        entries[index].embeddedProfileExpiries = profileExpiries
        entries[index].profileExpiry = profileExpiries.map(\.expiresAt).min()
        entries[index].lastError = nil
        guard save() else {
            entries[index] = previous
            return false
        }
        return true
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

    /// Holds a retained package against offload/removal while an install or
    /// export pipeline is reading it. Call `endPackageUse` on every exit path.
    @discardableResult
    func beginPackageUse(bundleIdentifier: String) -> Bool {
        guard
            entries.contains(where: {
                $0.bundleIdentifier == bundleIdentifier && $0.packageURL != nil && !$0.isOffloaded
            })
        else { return false }
        return packageTransactions.insert(bundleIdentifier).inserted
    }

    func endPackageUse(bundleIdentifier: String) {
        packageTransactions.remove(bundleIdentifier)
    }

    /// Frees the retained IPA while preserving the Library row, package
    /// identity, installed-device facts and source provenance. The operation
    /// is journaled before the index changes; only a safe, unshared managed
    /// package file can be removed.
    @discardableResult
    func offloadPackage(bundleIdentifier: String) -> Bool {
        guard let index = entries.firstIndex(where: { $0.bundleIdentifier == bundleIdentifier }),
            !packageTransactions.contains(bundleIdentifier),
            let packageURL = entries[index].packageURL,
            !entries[index].isOffloaded,
            Self.isSafePackageURL(packageURL)
        else { return false }

        let workspace = workspaceDirectory.standardizedFileURL.resolvingSymlinksInPath()
        let resolved = packageURL.standardizedFileURL.resolvingSymlinksInPath()
        guard resolved.path.hasPrefix(workspace.path + "/"),
            !entries.contains(where: {
                $0.bundleIdentifier != bundleIdentifier
                    && $0.packageURL?.standardizedFileURL == packageURL.standardizedFileURL
            }),
            let values = try? resolved.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
            values.isRegularFile == true, values.isSymbolicLink != true,
            let digest = try? InstallPipeline.artifactSHA256(at: resolved)
        else { return false }

        guard packageTransactions.insert(bundleIdentifier).inserted else { return false }
        defer { packageTransactions.remove(bundleIdentifier) }

        let previous = entries[index]
        let operationID = UUID()
        _ = operationHistory?.record(
            .offloadPackage, outcome: .interrupted,
            packageIdentifier: bundleIdentifier, packageSHA256: digest,
            sourceName: resolved.lastPathComponent,
            detail: "Package offload started; the retained archive will be removed only after the Library index is durably updated.",
            retryEligible: true, id: operationID)
        guard operationHistory?.persistenceError == nil else {
            persistenceError =
                operationHistory?.persistenceError
                ?? "The offload journal could not be persisted; no package bytes were removed."
            return false
        }

        entries[index].packageURL = nil
        entries[index].isOffloaded = true
        if entries[index].status != .installed {
            entries[index].status = .imported
        }
        guard save() else {
            entries[index] = previous
            _ = operationHistory?.record(
                .offloadPackage, outcome: .failed,
                packageIdentifier: bundleIdentifier, packageSHA256: digest,
                sourceName: resolved.lastPathComponent,
                detail: "The Library index could not persist the offloaded state; the package was preserved.",
                retryEligible: true, id: operationID)
            return false
        }

        removeRetainedPackageIfSafe(resolved)
        guard !FileManager.default.fileExists(atPath: resolved.path) else {
            entries[index] = previous
            let rolledBack = save()
            _ = operationHistory?.record(
                .offloadPackage, outcome: .failed,
                packageIdentifier: bundleIdentifier, packageSHA256: digest,
                sourceName: resolved.lastPathComponent,
                detail: rolledBack
                    ? "The package file could not be removed; the original Library entry was restored."
                    : "Package removal failed and the Library index rollback also failed. Inspect the package and Library record before retrying.",
                retryEligible: true, id: operationID)
            return false
        }

        _ = operationHistory?.record(
            .offloadPackage, outcome: .succeeded,
            packageIdentifier: bundleIdentifier, packageSHA256: digest,
            sourceName: resolved.lastPathComponent,
            detail: "The local IPA was removed; Library metadata, installed-device facts and source provenance were retained.",
            id: operationID)
        if operationHistory?.persistenceError != nil {
            persistenceError = "The package was offloaded, but its final operation-journal entry could not be saved."
        }
        return true
    }

    func remove(bundleIdentifier: String, deleteManagedPackage: Bool = false) {
        guard let removed = entries.first(where: { $0.bundleIdentifier == bundleIdentifier }) else { return }
        guard !packageTransactions.contains(bundleIdentifier) else {
            operationHistory?.record(
                .removePackage, outcome: .skipped,
                packageIdentifier: bundleIdentifier,
                detail: "A package transaction is active; removal was not attempted.", retryEligible: true)
            return
        }
        let previous = entries
        _ = deleteManagedPackage  // Package bytes are preserved; archive cleanup is a separate confirmed action.
        let events = removalHistoryRecords(for: removed)
        let interruptedEvents = removalEvents(
            events, outcome: .interrupted,
            detail: "Library removal started; inspect the index and retained archives before retrying.")
        guard operationHistory?.recordBatch(interruptedEvents) != false else {
            persistenceError =
                operationHistory?.persistenceError
                ?? "Removal intent could not be persisted; the Library record and package files were left unchanged."
            return
        }
        entries.removeAll { $0.bundleIdentifier == bundleIdentifier }
        guard save() else {
            entries = previous
            let failed = removalEvents(
                events, outcome: .failed,
                detail: "The Library index save failed; the record was restored in memory and package files were preserved.")
            _ = operationHistory?.recordBatch(failed)
            return
        }
        let completed = removalEvents(
            events, outcome: .succeeded,
            detail: "Library record removed transactionally; package artifacts and lineage were preserved.")
        guard operationHistory?.recordBatch(completed) != false else {
            entries = previous
            let rollbackSucceeded = save()
            let failed = removalEvents(
                events, outcome: rollbackSucceeded ? .failed : .interrupted,
                detail: rollbackSucceeded
                    ? "Removal history finalization failed; the Library index was rolled back and package files were preserved."
                    : "Removal history finalization and Library rollback failed; inspect the Library index and preserved package archives before retrying."
            )
            _ = operationHistory?.recordBatch(failed)
            if !rollbackSucceeded {
                persistenceError =
                    "Removal journal and index are not in agreement. Package files remain untouched; reconcile before retrying."
            }
            return
        }
    }

    /// Removes selected Library records in one atomic index save. Archives are
    /// deliberately retained; bulk removal never deletes package bytes.
    func removeBatch(bundleIdentifiers: [String]) -> [BatchRemovalResult] {
        var seen = Set<String>()
        let requested = bundleIdentifiers.filter { seen.insert($0).inserted }
        guard !requested.isEmpty else { return [] }
        let bounded = Array(requested.prefix(64))
        let busy = Set(bounded.filter { packageTransactions.contains($0) })
        let present = Set(entries.map(\.bundleIdentifier))
        let eligible = bounded.filter { present.contains($0) && !busy.contains($0) }
        var results = bounded.filter { !present.contains($0) || busy.contains($0) }.map { identifier in
            BatchRemovalResult(
                bundleIdentifier: identifier, status: .skipped,
                detail: busy.contains(identifier)
                    ? "A package transaction is active; retry after it finishes." : "The Library entry no longer exists.")
        }
        if requested.count > bounded.count {
            results.append(
                BatchRemovalResult(
                    bundleIdentifier: "batch-limit", status: .skipped,
                    detail: "\(requested.count - bounded.count) additional records were not processed; the batch limit is 64."))
        }
        guard !eligible.isEmpty else {
            operationHistory?.record(
                .batchOperation, outcome: .skipped,
                detail:
                    "Batch Library removal did not change any records: \(results.count) request(s) were skipped or outside the supported bound."
            )
            return results
        }
        let removed = entries.filter { eligible.contains($0.bundleIdentifier) }
        let previous = entries
        let removing = Set(eligible)
        var historyEvents = [
            LibraryManagementStore.Record(
                id: UUID(), operation: .batchOperation, outcome: .succeeded,
                packageIdentifier: nil, packageSHA256: nil, timestamp: Date(),
                sourceName: nil, destinationName: nil, provenanceSummary: nil, packagePaths: nil,
                detail:
                    "Batch removal request: \(eligible.count) eligible and \(results.filter { $0.status == .skipped }.count) skipped; \(requested.count - bounded.count) beyond the supported batch bound.",
                retryEligible: true)
        ]
        historyEvents += removed.flatMap(removalHistoryRecords(for:))
        let interruptedEvents = removalEvents(
            historyEvents, outcome: .interrupted,
            detail: "Batch removal started; inspect the Library index and preserved package archives before retrying.")
        guard operationHistory?.recordBatch(interruptedEvents) != false else {
            let reason =
                operationHistory?.persistenceError
                ?? "The removal journal could not be saved; no Library records or package files were changed."
            return results
                + eligible.map {
                    BatchRemovalResult(bundleIdentifier: $0, status: .failed, detail: reason)
                }
        }
        entries.removeAll { removing.contains($0.bundleIdentifier) }
        guard save() else {
            entries = previous
            let failedEvents = removalEvents(
                historyEvents, outcome: .failed,
                detail: "The Library index save failed; all selected records remain and package files were preserved.")
            _ = operationHistory?.recordBatch(failedEvents)
            return results
                + eligible.map {
                    BatchRemovalResult(
                        bundleIdentifier: $0, status: .failed,
                        detail: persistenceError ?? "The Library index save failed; no selected records were removed.")
                }
        }
        let completedEvents = removalEvents(
            historyEvents, outcome: .succeeded,
            detail: "Batch removal committed in the Library index; all package files and lineage were preserved.")
        if operationHistory?.recordBatch(completedEvents) == false {
            entries = previous
            let rollbackSucceeded = save()
            let reason =
                rollbackSucceeded
                ? "Operation history finalization failed; the Library index was rolled back and package files were preserved."
                : "Operation history finalization and index rollback both failed. Package files were preserved; reconcile the Library before retrying."
            let failedEvents = removalEvents(
                historyEvents,
                outcome: rollbackSucceeded ? .failed : .interrupted, detail: reason)
            _ = operationHistory?.recordBatch(failedEvents)
            return results
                + eligible.map {
                    BatchRemovalResult(bundleIdentifier: $0, status: .failed, detail: reason)
                }
        }
        results += eligible.map {
            BatchRemovalResult(
                bundleIdentifier: $0, status: .succeeded,
                detail: "Removed from the Library index. Package files and historical artifacts were preserved.")
        }
        return results
    }

    private func removalEvents(
        _ events: [LibraryManagementStore.Record],
        outcome: LibraryManagementStore.Outcome, detail: String
    ) -> [LibraryManagementStore.Record] {
        events.map { event in
            LibraryManagementStore.Record(
                id: event.id, operation: event.operation, outcome: outcome,
                packageIdentifier: event.packageIdentifier, packageSHA256: event.packageSHA256,
                timestamp: event.timestamp, sourceName: event.sourceName,
                destinationName: event.destinationName, provenanceSummary: event.provenanceSummary,
                packagePaths: event.packagePaths, detail: "\(detail) \(event.detail)",
                retryEligible: outcome != .succeeded)
        }
    }

    private func removalHistoryRecords(for entry: LibraryEntry) -> [LibraryManagementStore.Record] {
        let now = Date()
        var seen = Set<String>()
        var records = entry.packageLineage.compactMap { lineage -> LibraryManagementStore.Record? in
            let path = lineage.packageURL?.standardizedFileURL.path
            let key = "\(lineage.packageSHA256)|\(path ?? "")"
            guard seen.insert(key).inserted else { return nil }
            let provenance = lineage.sourceProvenance.map {
                "\($0.feedID.host ?? "source") · \($0.appRecordID) · \($0.version) · \($0.linkID)"
            }
            return LibraryManagementStore.Record(
                id: UUID(), operation: .removePackage, outcome: .succeeded,
                packageIdentifier: entry.bundleIdentifier, packageSHA256: lineage.packageSHA256,
                timestamp: now, sourceName: lineage.packageURL?.lastPathComponent,
                destinationName: nil, provenanceSummary: provenance,
                packagePaths: path.map { [$0] },
                detail:
                    "Library record removed; package artifact and lineage digest retained for recovery. Original operation: \(lineage.operation.rawValue).",
                retryEligible: false)
        }
        if let currentURL = entry.packageURL {
            let matching = entry.packageLineage.last {
                $0.packageURL?.standardizedFileURL.path == currentURL.standardizedFileURL.path
            }
            let digest = matching?.packageSHA256
            let key = "\(digest ?? "")|\(currentURL.standardizedFileURL.path)"
            if seen.insert(key).inserted {
                records.append(
                    LibraryManagementStore.Record(
                        id: UUID(), operation: .removePackage, outcome: .succeeded,
                        packageIdentifier: entry.bundleIdentifier, packageSHA256: digest,
                        timestamp: now, sourceName: currentURL.lastPathComponent,
                        destinationName: nil,
                        provenanceSummary: entry.sourceProvenance.map {
                            "\($0.feedID.host ?? "source") · \($0.appRecordID) · \($0.version) · \($0.linkID)"
                        }, packagePaths: [currentURL.standardizedFileURL.path],
                        detail: "Current retained package reference removed; archive bytes were preserved.",
                        retryEligible: false))
            }
        }
        if records.isEmpty {
            records.append(
                LibraryManagementStore.Record(
                    id: UUID(), operation: .removePackage, outcome: .succeeded,
                    packageIdentifier: entry.bundleIdentifier, packageSHA256: nil,
                    timestamp: now, sourceName: nil, destinationName: nil,
                    provenanceSummary: entry.sourceProvenance.map {
                        "\($0.feedID.host ?? "source") · \($0.appRecordID) · \($0.version) · \($0.linkID)"
                    }, packagePaths: nil,
                    detail: "Library record removed; no retained package archive was present.",
                    retryEligible: false))
        }
        return records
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
