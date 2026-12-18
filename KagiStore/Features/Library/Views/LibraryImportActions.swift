// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreArchives
import KagiStoreNetwork
import Storage
import UIKit

extension LibraryView {
    @MainActor
    func ingestCompletedDownloads() {
        _ = container.downloads.removeCompletedDownloadsWithMissingFiles()
        var ingested: [StoredLibraryApp] = []
        for item in container.downloads.downloads where item.status == .completed {
            guard let localURL = item.localURL else { continue }
            let fileExtension = localURL.pathExtension.lowercased()
            if fileExtension == "zip" {
                ingestCompletedZIPDownload(localURL)
                continue
            }
            guard LibraryArchiveInbox.supportedExtensions.contains(fileExtension) else { continue }
            let durableURL = container.importedArchivesDirectory
                .appendingPathComponent("download-\(item.id.uuidString)-\(localURL.lastPathComponent)")
            guard !apps.contains(where: {
                $0.resolvedArchiveURL?.standardizedFileURL == durableURL.standardizedFileURL
                    || $0.resolvedOriginalArchiveURL?.standardizedFileURL == durableURL.standardizedFileURL
                    || $0.resolvedArchiveURL?.standardizedFileURL == localURL.standardizedFileURL
                    || $0.resolvedOriginalArchiveURL?.standardizedFileURL == localURL.standardizedFileURL
            }) else { continue }
            do {
                let persistentURL = localURL.standardizedFileURL == durableURL.standardizedFileURL
                    ? localURL
                    : try LibraryArchiveInbox.persistCompletedDownload(
                        from: localURL,
                        downloadID: item.id,
                        into: container.importedArchivesDirectory
                    )
                let imported = try inspectAndCreateLibraryRecord(from: persistentURL, originKind: "downloaded")
                let stored = upsertImportedApp(imported)
                try modelContext.save()
                ingested.append(stored)
                logImportedIPA(stored)
            } catch {
                statusMessage = "Downloaded IPA could not be added to your Library: \(error.localizedDescription)"
            }
        }
        let installRequestedAppID = consumePendingStoreInstallIfReady(from: ingested)
        guard !ingested.isEmpty else { return }
        Task { await container.indexLibraryForSpotlight() }
        runImportAutomation(for: ingested.filter { $0.id != installRequestedAppID })
    }

    @MainActor
    private func ingestCompletedZIPDownload(_ archiveURL: URL) {
        let ledger = ImportedArchiveLedger()
        guard !ledger.contains(archiveURL) else { return }
        do {
            let staged = try SecurityScopedFileCopier.copy(
                from: archiveURL,
                to: container.importedArchivesDirectory
            )
            _ = ledger.claim(archiveURL)
            Task { await classifyZIPImport(staged) }
        } catch {
            statusMessage = "Downloaded archive could not be staged: \(error.localizedDescription)"
        }
    }

    @MainActor
    func ingestTransferredIPAs() {
        let fileManager = FileManager.default
        let indexedPaths = Set(apps.flatMap { app in
            [app.resolvedArchiveURL, app.resolvedOriginalArchiveURL]
                .compactMap { $0?.standardizedFileURL.path }
        })
        let urls = (try? fileManager.contentsOfDirectory(
            at: container.importedArchivesDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        var ingested: [StoredLibraryApp] = []

        for url in urls where ["ipa", "tipa"].contains(url.pathExtension.lowercased()) {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true,
                  values.isSymbolicLink != true,
                  !indexedPaths.contains(url.standardizedFileURL.path) else {
                continue
            }
            do {
                let imported = try inspectAndCreateLibraryRecord(from: url, originKind: "imported")
                ingested.append(upsertImportedApp(imported))
            } catch {
                continue
            }
        }

        guard !ingested.isEmpty else { return }
        try? modelContext.save()
        Task { await container.indexLibraryForSpotlight() }
        runImportAutomation(for: ingested)
    }

    @MainActor
    func importIPA(from url: URL) {
        Task {
            do {
                importStagedIPA(try await stageSelection(from: url))
            } catch is CancellationError {
                return
            } catch {
                statusMessage = "Could not stage the selected app archive. Download it in Files and retry. "
                    + error.localizedDescription
            }
        }
    }

    /// Copies a picked file into app storage in chunks. A card in the Library shows the progress
    /// and lets the user pause, resume, or cancel the copy.
    @MainActor
    private func stageSelection(from url: URL) async throws -> URL {
        let directory: URL
        if LibraryArchiveInbox.supportedExtensions.contains(url.pathExtension.lowercased()) {
            directory = container.importedArchivesDirectory
        } else {
            directory = try SecurityScopedFileCopier.applicationSupportDirectory()
        }
        let controller = LibraryImportController(source: url, directory: directory)
        activeImports.append(controller)
        defer { activeImports.removeAll { $0.id == controller.id } }
        do {
            return try await controller.run()
        } catch SecurityScopedFileCopier.CopyError.notRegularFile {
            // Tweak bundles and other packages are folders, so they are copied whole instead of in chunks.
            return try SecurityScopedFileCopier.copy(from: url, to: directory)
        }
    }

    @MainActor
    func importStagedSelection(_ staged: URL) async {
        switch staged.pathExtension.lowercased() {
        case "ipa", "tipa": importStagedIPA(staged)
        case "zip": await classifyZIPImport(staged)
        default:
            do {
                let destination = try moveStagedFileToInbox(staged)
                statusMessage = "Imported \(destination.lastPathComponent) to the Library inbox."
            } catch {
                try? FileManager.default.removeItem(at: staged)
                statusMessage = "Could not move the imported file into the Library inbox: "
                    + error.localizedDescription
            }
        }
    }

    @MainActor
    private func stageAndImportSelection(from url: URL) async {
        do {
            let staged = try await stageSelection(from: url)
            switch staged.pathExtension.lowercased() {
            case "ipa", "tipa": importStagedIPA(staged)
            case "zip": await classifyZIPImport(staged)
            default:
                let destination = try moveStagedFileToInbox(staged)
                statusMessage = "Imported \(destination.lastPathComponent) to the Library inbox."
            }
        } catch is CancellationError {
            return
        } catch {
            statusMessage = "Could not import this file. Download it in Files and retry. \(error.localizedDescription)"
        }
    }

    @MainActor
    func extractZIPArchive(_ archive: URL, to destination: URL) async throws {
        let controller = LibraryImportController(source: archive, directory: destination)
        activeImports.append(controller)
        defer { activeImports.removeAll { $0.id == controller.id } }
        try await controller.runExtraction(from: archive, to: destination)
    }

    @MainActor
    private func classifyZIPImport(_ archive: URL) async {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiLibraryZIP-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        do {
            try await extractZIPArchive(archive, to: root)
            if root.firstPayloadAppBundle() != nil {
                importStagedIPA(archive, fileExtension: "ipa")
                return
            }
            let nestedIPAs = regularFiles(in: root).filter {
                ["ipa", "tipa"].contains($0.pathExtension.lowercased())
            }
            if nestedIPAs.count == 1, let nestedIPA = nestedIPAs.first {
                importStagedIPA(nestedIPA)
                return
            }
            let extensions = regularFiles(in: root).map { $0.pathExtension.lowercased() }
            let hasIdentity = extensions.filter { ["p12", "pfx"].contains($0) }.count == 1
            let hasProfile = extensions.filter { ["mobileprovision", "provisionprofile"].contains($0) }.count == 1
            if hasIdentity && hasProfile {
                pendingCertificateBundleURL = archive
                showingCertificateBundleImport = true
            } else {
                let destination = try moveStagedFileToInbox(archive)
                statusMessage = "Imported \(destination.lastPathComponent) to the Library inbox."
            }
        } catch is CancellationError {
            try? FileManager.default.removeItem(at: archive)
        } catch {
            try? FileManager.default.removeItem(at: archive)
            statusMessage = "This ZIP could not be safely inspected: \(error.localizedDescription)"
        }
    }

    @MainActor
    private func importStagedIPA(_ staged: URL, fileExtension: String? = nil) {
        let name = staged.deletingPathExtension().lastPathComponent
            + ".\(fileExtension ?? staged.pathExtension)"
        let destination = container.importedArchivesDirectory
            .appendingPathComponent("\(UUID().uuidString.prefix(8))-\(URL(fileURLWithPath: name).lastPathComponent)")
        do {
            try FileManager.default.moveItem(at: staged, to: destination)
            let record = try inspectAndCreateLibraryRecord(from: destination, originKind: "imported")
            let stored = upsertImportedApp(record)
            try modelContext.save()
            logImportedIPA(stored)
            Task { await container.indexLibraryForSpotlight() }
            statusMessage = "App imported to your Library."
            runImportAutomation(for: [stored])
        } catch {
            try? FileManager.default.removeItem(at: staged)
            try? FileManager.default.removeItem(at: destination)
            statusMessage = "Could not import this app archive. Verify it contains Payload/*.app/Info.plist. "
                + error.localizedDescription
        }
    }

    @MainActor
    private func moveStagedFileToInbox(_ staged: URL) throws -> URL {
        let destination = container.importedArchivesDirectory
            .appendingPathComponent("\(UUID().uuidString.prefix(8))-\(staged.lastPathComponent)")
        try FileManager.default.moveItem(at: staged, to: destination)
        return destination
    }

    @MainActor
    func cleanupPendingCertificateBundle() {
        if let pendingCertificateBundleURL {
            try? FileManager.default.removeItem(at: pendingCertificateBundleURL)
        }
        pendingCertificateBundleURL = nil
    }

    @MainActor
    @discardableResult
    private func upsertImportedApp(_ imported: StoredLibraryApp) -> StoredLibraryApp {
        guard let existing = apps.first(where: {
            $0.bundleIdentifier.caseInsensitiveCompare(imported.bundleIdentifier) == .orderedSame
        }) else {
            modelContext.insert(imported)
            return imported
        }
        if existing.originKind == "signed" {
            existing.pendingUpdateArchiveRelativePath = imported.archiveRelativePath
            existing.pendingUpdateVersion = imported.version
            existing.pendingUpdateBuildNumber = imported.buildNumber
            let matchingReleases = discoverApps.filter { candidate in
                candidate.bundleIdentifier.caseInsensitiveCompare(imported.bundleIdentifier) == .orderedSame
                    && candidate.version == imported.version
                    && (candidate.buildNumber == nil || candidate.buildNumber == imported.buildNumber)
            }
            existing.pendingUpdateIdentifier = matchingReleases.first?.updateIdentifier
            return existing
        }
        let oldURLs = Set([
            existing.resolvedArchiveURL,
            existing.resolvedOriginalArchiveURL
        ].compactMap { $0?.standardizedFileURL })
        existing.name = imported.name
        existing.bundleIdentifier = imported.bundleIdentifier
        existing.version = imported.version
        existing.originKind = imported.originKind
        existing.archiveURL = imported.archiveURL
        existing.originalArchiveURL = imported.originalArchiveURL
        existing.archiveRelativePath = imported.archiveRelativePath
        existing.originalArchiveRelativePath = imported.originalArchiveRelativePath
        existing.minimumOSVersion = imported.minimumOSVersion
        existing.isFairPlayEncrypted = imported.isFairPlayEncrypted
        existing.signedCertificateID = nil
        existing.signingIdentityName = nil
        existing.signedViaAppleID = false
        existing.signedAt = nil
        existing.expirationDate = nil
        existing.injectedTweakNames = []
        existing.customEntitlementsXML = nil
        existing.cloneSuffix = nil
        for oldURL in oldURLs where oldURL != imported.resolvedArchiveURL?.standardizedFileURL {
            if oldURL.path.hasPrefix(container.importedArchivesDirectory.standardizedFileURL.path)
                || oldURL.path.hasPrefix(container.signedArchivesDirectory.standardizedFileURL.path) {
                try? FileManager.default.removeItem(at: oldURL)
            }
        }
        return existing
    }

    /// Runs the Auto Sign rule for apps that were just added, one at a time, and shows the outcome.
    ///
    /// Every archive is recorded, even with Auto Sign off. Switching the rule on later then never signs older
    /// imports, and a file that outlived its deleted Library entry is not signed again when it is picked up.
    @MainActor
    private func runImportAutomation(for imported: [StoredLibraryApp]) {
        let ledger = ImportedArchiveLedger()
        let fresh = imported.filter { app in
            !app.hasPendingUpdate && (app.resolvedArchiveURL.map { ledger.claim($0) } ?? false)
        }
        guard SigningAutomationRules.stored().autoSign, !fresh.isEmpty else { return }
        Task {
            for app in fresh {
                if let message = await container.applyImportRules(to: app, in: modelContext) {
                    statusMessage = message
                }
            }
        }
    }

    @MainActor
    func inspectAndCreateLibraryRecord(
        from ipaURL: URL,
        originKind: String
    ) throws -> StoredLibraryApp {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent(
            "KagiInspect-\(UUID().uuidString)",
            isDirectory: true
        )
        defer { try? fm.removeItem(at: tempDir) }

        try ZipArchiveService.extractArchive(at: ipaURL, to: tempDir, fileManager: fm)
        guard let appBundle = tempDir.firstPayloadAppBundle(fileManager: fm) else {
            throw KagiError.invalidInput("Selected archive does not contain a Payload/*.app bundle.")
        }

        let osVersion = UIDevice.current.systemVersion
        let report = try container.preSignValidator.validate(
            appBundleURL: appBundle,
            hostOSVersion: osVersion
        )

        guard let relativePath = LibraryArchiveURLResolver.relativePath(for: ipaURL) else {
            throw KagiError.storage("Imported archives must be stored inside the app's Documents directory.")
        }
        return StoredLibraryApp(
            name: report.displayName,
            bundleIdentifier: report.bundleIdentifier,
            version: report.version,
            buildNumber: report.buildNumber,
            originKind: originKind,
            archiveRelativePath: relativePath,
            originalArchiveRelativePath: relativePath,
            minimumOSVersion: report.minimumOSVersion,
            isFairPlayEncrypted: report.isFairPlayEncrypted
        )
    }

    @MainActor
    func removePendingUpdate(for app: StoredLibraryApp) {
        let archive = app.pendingUpdateArchiveURL
        app.clearPendingUpdate()
        do {
            try modelContext.save()
            if let archive {
                let root = container.importedArchivesDirectory.standardizedFileURL.path + "/"
                if archive.standardizedFileURL.path.hasPrefix(root) {
                    try? FileManager.default.removeItem(at: archive)
                }
            }
            statusMessage = "Queued update removed. The installed app and its build baseline were unchanged."
        } catch {
            statusMessage = "Could not remove the queued update: \(error.localizedDescription)"
        }
    }

    @MainActor
    func installPendingUpdate(for app: StoredLibraryApp) async {
        guard app.hasPendingUpdate,
              let archive = app.pendingUpdateArchiveURL,
              FileManager.default.fileExists(atPath: archive.path),
              let version = app.pendingUpdateVersion else {
            statusMessage = "The queued update archive is no longer available."
            return
        }
        let buildNumber = app.pendingUpdateBuildNumber
        let buildIdentifier = app.pendingUpdateIdentifier
        do {
            let route = try await container.installSignedIPA(
                at: archive,
                bundleIdentifier: app.bundleIdentifier,
                displayName: app.name
            )
            guard case .afcPairingTunnel = route else {
                statusMessage = "The update was sent to the device. It will remain queued until installation is confirmed."
                return
            }
            app.version = version
            app.buildNumber = buildNumber
            app.githubInstalledBuildIdentifier = buildIdentifier
            app.originalArchiveURL = archive
            app.originalArchiveRelativePath = LibraryArchiveURLResolver.relativePath(for: archive)
            app.clearPendingUpdate()
            try modelContext.save()
            statusMessage = "Updated \(app.name) to version \(version). The new source archive is retained for future renewal."
            Task { await container.indexLibraryForSpotlight() }
        } catch {
            statusMessage = "Could not install the queued update: \(error.localizedDescription)"
        }
    }

    @MainActor
    func deleteLibraryApp(_ app: StoredLibraryApp) {
        let managedRoots = [
            container.importedArchivesDirectory.standardizedFileURL.path + "/",
            container.signedArchivesDirectory.standardizedFileURL.path + "/"
        ]
        let archives = [app.resolvedArchiveURL, app.resolvedOriginalArchiveURL, app.pendingUpdateArchiveURL]
            .compactMap { $0?.standardizedFileURL }
        for archive in Set(archives) where managedRoots.contains(where: { archive.path.hasPrefix($0) }) {
            try? FileManager.default.removeItem(at: archive)
        }
        modelContext.delete(app)
        try? modelContext.save()
        Task { await container.indexLibraryForSpotlight() }
    }

}
