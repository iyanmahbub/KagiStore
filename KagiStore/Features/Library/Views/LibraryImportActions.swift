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
        var ingested: [StoredLibraryApp] = []
        for item in container.downloads.downloads where item.status == .completed {
            guard let localURL = item.localURL,
                  ["ipa", "tipa"].contains(localURL.pathExtension.lowercased()),
                  !apps.contains(where: { $0.archiveURL == localURL || $0.originalArchiveURL == localURL }) else {
                continue
            }
            if let imported = try? inspectAndCreateLibraryRecord(from: localURL, originKind: "downloaded") {
                ingested.append(upsertImportedApp(imported))
                try? modelContext.save()
            }
        }
        guard !ingested.isEmpty else { return }
        Task { await container.indexLibraryForSpotlight() }
        runImportAutomation(for: ingested)
    }

    @MainActor
    func ingestTransferredIPAs() {
        let fileManager = FileManager.default
        let indexedPaths = Set(apps.flatMap { app in
            [app.archiveURL, app.originalArchiveURL]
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
    func importSelectedFile(from url: URL) {
        Task { await stageAndImportSelection(from: url) }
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
        let directory = try SecurityScopedFileCopier.applicationSupportDirectory()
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
    private func classifyZIPImport(_ archive: URL) async {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiLibraryZIP-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        do {
            try ZipArchiveService.extractArchive(at: archive, to: root, maximumUncompressedBytes: 8_589_934_592)
            if root.firstPayloadAppBundle() != nil {
                importStagedIPA(archive, fileExtension: "ipa")
                return
            }
            let extensions = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            )?.compactMap { $0 as? URL }
                .filter { url in
                    guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else {
                        return false
                    }
                    return values.isRegularFile == true && values.isSymbolicLink != true
                }.map { $0.pathExtension.lowercased() } ?? []
            let hasIdentity = extensions.filter { ["p12", "pfx"].contains($0) }.count == 1
            let hasProfile = extensions.filter { ["mobileprovision", "provisionprofile"].contains($0) }.count == 1
            if hasIdentity && hasProfile {
                pendingCertificateBundleURL = archive
                showingCertificateBundleImport = true
            } else {
                let destination = try moveStagedFileToInbox(archive)
                statusMessage = "Imported \(destination.lastPathComponent) to the Library inbox."
            }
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
        let oldURLs = Set([existing.archiveURL, existing.originalArchiveURL].compactMap { $0?.standardizedFileURL })
        existing.name = imported.name
        existing.bundleIdentifier = imported.bundleIdentifier
        existing.version = imported.version
        existing.originKind = imported.originKind
        existing.archiveURL = imported.archiveURL
        existing.originalArchiveURL = imported.originalArchiveURL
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
        for oldURL in oldURLs where oldURL != imported.archiveURL?.standardizedFileURL {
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
        let fresh = imported.filter { app in app.archiveURL.map { ledger.claim($0) } ?? false }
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

        return StoredLibraryApp(
            name: report.displayName,
            bundleIdentifier: report.bundleIdentifier,
            version: report.version,
            originKind: originKind,
            archiveURL: ipaURL,
            originalArchiveURL: ipaURL,
            minimumOSVersion: report.minimumOSVersion,
            isFairPlayEncrypted: report.isFairPlayEncrypted
        )
    }

    @MainActor
    func deleteLibraryApp(_ app: StoredLibraryApp) {
        if let archiveURL = app.archiveURL, archiveURL != app.originalArchiveURL {
            try? FileManager.default.removeItem(at: archiveURL)
        }
        modelContext.delete(app)
        try? modelContext.save()
        Task { await LibrarySpotlightIndexer.remove(app) }
    }

}
