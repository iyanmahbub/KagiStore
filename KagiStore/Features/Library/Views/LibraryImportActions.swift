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
        var didInsert = false
        for item in container.downloads.downloads where item.status == .completed {
            guard let localURL = item.localURL,
                  ["ipa", "tipa"].contains(localURL.pathExtension.lowercased()),
                  !apps.contains(where: { $0.archiveURL == localURL || $0.originalArchiveURL == localURL }) else {
                continue
            }
            if let imported = try? inspectAndCreateLibraryRecord(from: localURL, originKind: "downloaded") {
                upsertImportedApp(imported)
                try? modelContext.save()
                didInsert = true
            }
        }
        if didInsert {
            Task { await container.indexLibraryForSpotlight() }
        }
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
        var didInsert = false

        for url in urls where ["ipa", "tipa"].contains(url.pathExtension.lowercased()) {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true,
                  values.isSymbolicLink != true,
                  !indexedPaths.contains(url.standardizedFileURL.path) else {
                continue
            }
            do {
                let imported = try inspectAndCreateLibraryRecord(from: url, originKind: "imported")
                upsertImportedApp(imported)
                didInsert = true
            } catch {
                continue
            }
        }

        guard didInsert else { return }
        try? modelContext.save()
        Task { await container.indexLibraryForSpotlight() }
    }

    @MainActor
    func importSelectedFile(from url: URL) {
        guard ["ipa", "tipa"].contains(url.pathExtension.lowercased()) else {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let destination = container.importedArchivesDirectory
                .appendingPathComponent("\(UUID().uuidString.prefix(8))-\(url.lastPathComponent)")
            do {
                try FileManager.default.copyItem(at: url, to: destination)
                statusMessage = "Imported \(url.lastPathComponent) to the Inbox."
            } catch {
                statusMessage = error.localizedDescription
            }
            return
        }
        importIPA(from: url)
    }

    @MainActor
    func importIPA(from url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let dest = container.importedArchivesDirectory
            .appendingPathComponent("\(UUID().uuidString.prefix(8))-\(url.lastPathComponent)")
        do {
            try FileManager.default.copyItem(at: url, to: dest)
            let record = try inspectAndCreateLibraryRecord(from: dest, originKind: "imported")
            upsertImportedApp(record)
            try modelContext.save()
            Task { await container.indexLibraryForSpotlight() }
        } catch {
            try? FileManager.default.removeItem(at: dest)
            statusMessage = "Could not import this .ipa/.tipa archive. Verify it is a ZIP app archive containing "
                + "Payload/*.app, then try again. Details: \(error.localizedDescription)"
        }
    }

    @MainActor
    private func upsertImportedApp(_ imported: StoredLibraryApp) {
        guard let existing = apps.first(where: {
            $0.bundleIdentifier.caseInsensitiveCompare(imported.bundleIdentifier) == .orderedSame
        }) else {
            modelContext.insert(imported)
            return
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
