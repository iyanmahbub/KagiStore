//
//  AppEnvironment+FileImports.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import KagiStoreKit

/// File hand-off routes: the Files picker, document open-in, share-extension
/// tickets, and ZIP classification all land here and end in one of three
/// places — the Library, the Certificates pairing sheet, or the inbox.
extension AppEnvironment {

    /// Copies a picked file into app storage in chunks and routes the result.
    /// A card in the Library shows the progress and lets the user pause,
    /// resume, or cancel the copy.
    func importSelection(from url: URL) async {
        do {
            let staged = try await stageSelection(from: url)
            await routeStagedSelection(staged)
        } catch is CancellationError {
            return
        } catch {
            importStatus =
                "Could not import this file. Download it in Files and retry. "
                + error.localizedDescription
        }
    }

    /// Handles a package or archive opened into the app from another
    /// application (Files, Mail, and similar hand-offs).
    func importArchiveRoute(_ url: URL) async throws {
        // Open-in/share routes use the same coordinated, chunked staging path
        // as the Files picker so large IPA/TIPA imports remain cancellable and
        // visible instead of making an unbounded synchronous copy.
        let staged = try await stageSelection(from: url)
        await routeStagedSelection(staged)
    }

    /// Imports a staged IPA/TIPA and conditionally queues the existing
    /// export-only auto-sign pipeline when the user has opted in.
    @discardableResult
    func importStagedPackageAndMaybeSign(at staged: URL) -> URL? {
        guard let imported = libraryStore.importStagedPackage(at: staged) else { return nil }
        automaticSigningCoordinator.enqueueIfEnabled(
            imported, title: imported.deletingPathExtension().lastPathComponent)
        return imported
    }

    /// Routes an already-staged file by what it contains.
    func routeStagedSelection(_ staged: URL) async {
        switch staged.pathExtension.lowercased() {
        case "ipa", "tipa":
            pendingRoute = .library
            if importStagedPackageAndMaybeSign(at: staged) != nil {
                importStatus = "App imported to your Library."
            } else {
                importStatus = libraryStore.importError ?? "The package could not be added to the Library."
            }
        case "zip":
            await classifyZIPImport(staged)
        default:
            do {
                let destination = try moveStagedFileToInbox(staged)
                importStatus = "Imported \(destination.lastPathComponent) to the Library inbox."
            } catch {
                try? FileManager.default.removeItem(at: staged)
                importStatus =
                    "Could not move the imported file into the Library inbox: "
                    + error.localizedDescription
            }
        }
    }

    /// Stages a selection with a progress card the Library can display.
    private func stageSelection(from url: URL) async throws -> URL {
        let directory = try SecurityScopedFileCopier.applicationSupportDirectory()
        let controller = LibraryImportController(source: url, directory: directory)
        activeImports.append(controller)
        defer { activeImports.removeAll { $0.id == controller.id } }
        do {
            return try await controller.run()
        } catch SecurityScopedFileCopier.CopyError.notRegularFile {
            // Packages such as tweak bundles are folders, so they are copied whole.
            return try SecurityScopedFileCopier.copy(from: url, to: directory)
        }
    }

    /// Extracts a ZIP once and decides what it really is: a package archive,
    /// a nested single IPA, a certificate bundle, or an ordinary file for the
    /// Library inbox.
    private func classifyZIPImport(_ archive: URL) async {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiLibraryZIP-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        do {
            try await extractZIPArchive(archive, to: root)
            if containsPayloadApp(root) {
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
            let identities = regularFiles(in: root).filter {
                ["p12", "pfx"].contains($0.pathExtension.lowercased())
            }
            let profiles = regularFiles(in: root).filter {
                ["mobileprovision", "provisionprofile"]
                    .contains($0.pathExtension.lowercased())
            }
            if extensions.filter({ ["p12", "pfx"].contains($0) }).count == 1,
                extensions.filter({ ["mobileprovision", "provisionprofile"].contains($0) }).count == 1
            {
                importCertificateBundle(identity: identities[0], profile: profiles[0])
                return
            }
            let destination = try moveStagedFileToInbox(archive)
            importStatus = "Imported \(destination.lastPathComponent) to the Library inbox."
        } catch is CancellationError {
            try? FileManager.default.removeItem(at: archive)
        } catch {
            try? FileManager.default.removeItem(at: archive)
            importStatus = "This ZIP could not be safely inspected: \(error.localizedDescription)"
        }
    }

    /// Renames a staged archive that turns out to hold a package payload and
    /// imports it like any other IPA.
    private func importStagedIPA(_ staged: URL, fileExtension: String? = nil) {
        let renamed: URL
        if let fileExtension, staged.pathExtension.lowercased() != fileExtension.lowercased() {
            renamed = staged.deletingPathExtension()
                .appendingPathExtension(fileExtension)
            try? FileManager.default.moveItem(at: staged, to: renamed)
        } else {
            renamed = staged
        }
        if importStagedPackageAndMaybeSign(at: renamed) != nil {
            importStatus = "App imported to your Library."
        } else {
            importStatus = libraryStore.importError ?? "The package could not be added to the Library."
        }
    }

    /// Hands a ZIP that pairs exactly one identity with exactly one
    /// provisioning profile to the Certificates screen for review.
    private func importCertificateBundle(identity: URL, profile: URL) {
        guard let profileData = try? Data(contentsOf: profile),
            let identityData = try? Data(contentsOf: identity)
        else {
            importStatus = "The certificate bundle could not be read."
            return
        }
        signingStore.importProfile(data: profileData)
        let stored = uniqueImportDestination(named: identity.lastPathComponent)
        do {
            try identityData.write(to: stored, options: .atomic)
            pendingP12URL = stored
            pendingRoute = .certificates
            importStatus = "Certificate bundle opened in Certificates for pairing and validation."
        } catch {
            importStatus =
                "The certificate identity could not be saved: "
                + error.localizedDescription
        }
    }

    /// Streams a ZIP into a staging directory behind a progress card.
    func extractZIPArchive(_ archive: URL, to destination: URL) async throws {
        let controller = LibraryImportController(source: archive, directory: destination)
        activeImports.append(controller)
        defer { activeImports.removeAll { $0.id == controller.id } }
        try await controller.runExtraction(from: archive, to: destination)
    }

    /// True when the extracted tree holds `Payload/<Something>.app`.
    private func containsPayloadApp(_ directory: URL) -> Bool {
        let payload = directory.appendingPathComponent("Payload", isDirectory: true)
        guard
            let items = try? FileManager.default.contentsOfDirectory(
                at: payload,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )
        else { return false }
        return items.contains { item in
            (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                && item.pathExtension.lowercased() == "app"
        }
    }

    /// Every regular, non-symbolic file below `directory`, skipping bundles
    /// and other package directories as units.
    func regularFiles(in directory: URL) -> [URL] {
        guard
            let enumerator = FileManager.default.enumerator(
                at: directory,
                includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            )
        else { return [] }
        var files: [URL] = []
        for case let url as URL in enumerator {
            guard
                let values = try? url.resourceValues(
                    forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
                )
            else { continue }
            if values.isSymbolicLink == true {
                if values.isDirectory == true { enumerator.skipDescendants() }
                continue
            }
            if values.isRegularFile == true { files.append(url) }
        }
        return files
    }

    /// A collision-free destination inside the Library inbox.
    func uniqueImportDestination(named fileName: String) -> URL {
        let directory = AppEnvironment.workspaceDirectory
            .appendingPathComponent("Imports", isDirectory: true)
        let safeName = URL(fileURLWithPath: fileName).lastPathComponent
        let candidate = directory.appendingPathComponent(safeName)
        guard FileManager.default.fileExists(atPath: candidate.path) else { return candidate }
        let stem = candidate.deletingPathExtension().lastPathComponent
        let fileExtension = candidate.pathExtension.isEmpty ? "ipa" : candidate.pathExtension
        return directory.appendingPathComponent(
            "\(stem)-\(UUID().uuidString.prefix(8)).\(fileExtension)")
    }

    /// Moves a staged file into the Library inbox under a unique name.
    private func moveStagedFileToInbox(_ staged: URL) throws -> URL {
        let destination = uniqueImportDestination(named: staged.lastPathComponent)
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: staged, to: destination)
        return destination
    }
}
