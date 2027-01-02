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
            StoreLog.shared.capture(
                error, category: "imports.staging", context: "Stage selected file for import")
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
    func importStagedPackageAndMaybeSign(at staged: URL) async -> URL? {
        guard let imported = await libraryStore.importStagedPackage(at: staged) else { return nil }
        // `importStagedPackage` may return its destination even if Library
        // index persistence rolled back. Do not report success or enqueue
        // auto-sign work unless the retained package is indexed.
        guard libraryStore.entries.contains(where: { $0.packageURL == imported }) else {
            libraryStore.importError =
                libraryStore.persistenceError
                ?? "The package could not be retained in your Library."
            return nil
        }
        automaticSigningCoordinator.enqueueIfEnabled(
            imported, title: imported.deletingPathExtension().lastPathComponent)
        return imported
    }

    /// Hands an already-inspected external IPA/TIPA into the same staged
    /// Library import path used by Files/open-in, without modifying the source.
    /// The report remains advisory; opted-in auto-signing still uses the
    /// existing strict signing pipeline and is not a device-install action.
    @discardableResult
    func importInspectedPackage(from url: URL) async -> Bool {
        guard ["ipa", "tipa"].contains(url.pathExtension.lowercased()) else {
            importStatus = "Only IPA and TIPA packages can be added from the Inspector."
            return false
        }
        do {
            let staged = try await stageSelection(from: url, maximumSize: 8_589_934_592)
            guard let imported = await importStagedPackageAndMaybeSign(at: staged) else {
                importStatus =
                    libraryStore.importError
                    ?? "The inspected package could not be added to the Library."
                return false
            }
            pendingRoute = .library
            importStatus = "Inspected package added to your Library."
            return true
        } catch is CancellationError {
            importStatus = "Library import was cancelled. The source package was not changed."
            return false
        } catch {
            StoreLog.shared.capture(
                error, category: "imports.inspector", context: "Import inspected IPA or TIPA")
            importStatus =
                "Could not add the inspected package to the Library: "
                + error.localizedDescription
            return false
        }
    }

    /// Explicit, user-initiated Files replacement. The source is staged into
    /// app storage; the previous managed package remains until validation and
    /// Library-index persistence both succeed.
    func replaceLibraryPackage(
        bundleIdentifier: String, from url: URL,
        expectedPackageSHA256: String? = nil,
        expectedExistingSHA256: String? = nil
    ) async -> String? {
        guard url.isFileURL,
            ["ipa", "tipa"].contains(url.pathExtension.lowercased()),
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
            values.isRegularFile == true, values.isSymbolicLink != true
        else { return "Choose a regular IPA/TIPA package for replacement." }
        do {
            let staged = try await stageSelection(from: url, maximumSize: 8_589_934_592)
            guard let info = await libraryStore.inspectPackageInBackground(at: staged),
                info.bundleIdentifier == bundleIdentifier
            else {
                return "The selected package does not match this Library bundle identifier. The retained package was not changed."
            }
            guard
                let retainedURL = await libraryStore.importStagedPackage(
                    at: staged, origin: .file, replaceExisting: true,
                    expectedBundleIdentifier: bundleIdentifier,
                    expectedVersion: info.versionString,
                    expectedPackageSHA256: expectedPackageSHA256,
                    expectedExistingSHA256: expectedExistingSHA256),
                libraryStore.entries.contains(where: {
                    $0.bundleIdentifier == bundleIdentifier && $0.packageURL == retainedURL
                })
            else {
                return libraryStore.importError
                    ?? "The replacement could not be committed; the previous Library package remains available."
            }
            return nil
        } catch {
            StoreLog.shared.capture(
                error, category: "imports.library", context: "Stage Library package replacement")
            return "The replacement could not be staged: \(error.localizedDescription)"
        }
    }

    /// Retains a completed storefront download in the Library on explicit
    /// user request. The download is moved, not re-downloaded or copied, and
    /// the Library index is committed before the Download row changes state.
    func storeCompletedDownloadInLibrary(
        id: UUID, at url: URL, replaceExisting: Bool = false,
        expectedPackageSHA256: String? = nil,
        expectedExistingSHA256: String? = nil
    ) async {
        let workspace = Self.workspaceDirectory.standardizedFileURL
            .resolvingSymlinksInPath()
        let downloads = workspace.appendingPathComponent("Downloads", isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath()
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        guard url.isFileURL,
            ["ipa", "tipa"].contains(url.pathExtension.lowercased()),
            downloads.path.hasPrefix(workspace.path + "/"),
            resolved.path.hasPrefix(downloads.path + "/"),
            let values = try? resolved.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
            values.isRegularFile == true, values.isSymbolicLink != true,
            let info = await libraryStore.inspectPackageInBackground(at: resolved)
        else {
            downloadStore.recordLibraryImportFailure(
                "Only a readable, downloaded IPA or TIPA can be stored in the Library.", id: id)
            return
        }

        let expectedIdentity = downloadStore.expectedPackageIdentity(for: id)
        if downloadStore.hasExpectedPackageIdentityMetadata(for: id), expectedIdentity == nil {
            let message =
                "The update is missing part of its expected package identity. No Library entry was changed; keep the download for review and select a source release again."
            downloadStore.recordLibraryImportFailure(message, id: id)
            importStatus = message
            return
        }
        if let expectedIdentity,
            !ExpectedPackageIdentity(
                bundleIdentifier: expectedIdentity.bundleIdentifier,
                version: expectedIdentity.version
            ).matches(bundleIdentifier: info.bundleIdentifier, version: info.versionString)
        {
            let message =
                "The downloaded package does not match the selected update bundle and version. No Library entry was changed. The downloaded archive remains in Downloads for review or retry."
            downloadStore.recordLibraryImportFailure(message, id: id)
            importStatus = message
            return
        }

        let provenance = downloadStore.librarySourceProvenance(for: id)
        if await libraryStore.hasIdenticalPackage(
            bundleIdentifier: info.bundleIdentifier, to: resolved),
            let existing = libraryStore.entries.first(where: {
                $0.bundleIdentifier == info.bundleIdentifier
            }), let existingURL = existing.packageURL
        {
            let conflict =
                existing.sourceProvenance != nil && provenance != nil
                && existing.sourceProvenance != provenance
            var observationSaved = false
            if let provenance {
                observationSaved = await libraryStore.recordIdenticalPackageObservation(
                    bundleIdentifier: info.bundleIdentifier,
                    downloadedURL: resolved, sourceProvenance: provenance)
            }
            downloadStore.recordLibraryPackage(
                id: id, bundleIdentifier: existing.bundleIdentifier,
                retainedURL: existingURL, alreadyPresent: true)
            importStatus =
                conflict
                ? (observationSaved
                    ? "These archives have identical bytes but different feed/app/version/link provenance. Original attribution was retained and the second observation was saved."
                    : "These archives have identical bytes but different provenance. Original attribution was retained; the second observation could not be saved.")
                : "This exact package is already stored in your Library."
            return
        }

        let origin = downloadStore.libraryOrigin(for: id) ?? .file
        guard
            let retainedURL = await libraryStore.importStagedPackage(
                at: resolved, origin: origin, sourceProvenance: provenance,
                replaceExisting: replaceExisting,
                expectedBundleIdentifier: expectedIdentity?.bundleIdentifier,
                expectedVersion: expectedIdentity?.version,
                expectedPackageSHA256: expectedPackageSHA256,
                expectedExistingSHA256: expectedExistingSHA256),
            libraryStore.entries.contains(where: { $0.packageURL == retainedURL })
        else {
            let message =
                libraryStore.importError
                ?? libraryStore.persistenceError
                ?? "The download could not be committed to the Library index."
            downloadStore.recordLibraryImportFailure(message, id: id)
            importStatus = message
            return
        }
        downloadStore.recordLibraryPackage(
            id: id, bundleIdentifier: info.bundleIdentifier,
            retainedURL: retainedURL, alreadyPresent: false)
        importStatus = "Downloaded package stored in your Library."
    }

    /// Routes an already-staged file by what it contains.
    func routeStagedSelection(_ staged: URL) async {
        switch staged.pathExtension.lowercased() {
        case "ipa", "tipa":
            pendingRoute = .library
            if await importStagedPackageAndMaybeSign(at: staged) != nil {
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
                StoreLog.shared.capture(
                    error, category: "imports.inbox", context: "Move staged file into Library inbox")
                try? FileManager.default.removeItem(at: staged)
                importStatus =
                    "Could not move the imported file into the Library inbox: "
                    + error.localizedDescription
            }
        }
    }

    /// Stages a selection with a progress card the Library can display.
    private func stageSelection(from url: URL, maximumSize: Int64? = nil) async throws -> URL {
        let directory = try SecurityScopedFileCopier.applicationSupportDirectory()
        let controller = LibraryImportController(
            source: url, directory: directory, maximumSize: maximumSize)
        activeImports.append(controller)
        defer { activeImports.removeAll { $0.id == controller.id } }
        do {
            return try await controller.run()
        } catch SecurityScopedFileCopier.CopyError.notRegularFile {
            // Packages such as tweak bundles are folders, so they are copied whole.
            return try SecurityScopedFileCopier.copy(
                from: url, to: directory, maximumSize: maximumSize)
        }
    }

    /// Durably extracts an imported ZIP before deciding whether it contains an
    /// IPA, one nested IPA, a certificate bundle, or an ordinary inbox file.
    private func classifyZIPImport(_ archive: URL) async {
        do {
            let extraction = try await runDurableArchiveExtraction(from: archive)
            if try await classifyExtractedZIP(archive: archive, root: extraction.outputDirectory) {
                discardDurableArchiveExtraction(extraction.session.id)
            }
        } catch {
            StoreLog.shared.capture(
                error, category: "imports.archive", context: "Classify imported ZIP archive")
            refreshDurableExtractionSessions()
            importStatus =
                "This ZIP could not be safely inspected. Its source copy is unchanged. If a durable checkpoint was created, recovery and cleanup are available in the Library: \(error.localizedDescription)"
        }
    }

    /// Finishes the Library-specific route after a recovered ZIP extraction.
    func resumeLibraryArchiveImport(_ id: UUID) async {
        guard let session = durableExtractionSessions.first(where: { $0.id == id }),
            session.sourceName.lowercased().hasSuffix(".zip")
        else { return }
        do {
            let root: URL
            if session.state == .completed {
                root = try completedDurableArchiveOutput(id)
            } else {
                root = try await resumeDurableArchiveExtraction(id).outputDirectory
            }
            let archive = try durableSourceArchive(id)
            if try await classifyExtractedZIP(archive: archive, root: root) {
                discardDurableArchiveExtraction(id)
            }
        } catch {
            StoreLog.shared.capture(
                error, category: "imports.archive", context: "Resume recovered ZIP import")
            importStatus = "The recovered ZIP could not be added to the Library: \(error.localizedDescription)"
        }
    }

    @discardableResult
    private func classifyExtractedZIP(archive: URL, root: URL) async throws -> Bool {
        let files = regularFiles(in: root)
        let nestedIPAs = files.filter {
            ["ipa", "tipa"].contains($0.pathExtension.lowercased())
        }
        let identities = files.filter {
            ["p12", "pfx"].contains($0.pathExtension.lowercased())
        }
        let profiles = files.filter {
            ["mobileprovision", "provisionprofile"].contains($0.pathExtension.lowercased())
        }
        let containsAppPayload = containsPayloadApp(root)
        let hasPackageCandidate = containsAppPayload || !nestedIPAs.isEmpty
        let hasCredentialCandidate = !identities.isEmpty || !profiles.isEmpty

        // A ZIP may legitimately contain more than one kind of payload. Never
        // guess which item the user intended to import: keep the original
        // archive intact in the inbox for explicit review instead.
        if hasPackageCandidate && hasCredentialCandidate {
            let destination = try moveStagedFileToInbox(archive)
            importStatus =
                "This ZIP contains both app and certificate material. The archive was kept in the Library inbox; choose each item explicitly to avoid importing the wrong payload."
            log.notice("imports.archive", "Ambiguous ZIP payload retained for manual review: \(destination.lastPathComponent)")
            return true
        }

        if containsAppPayload {
            return await importStagedIPA(archive, fileExtension: "ipa")
        }
        if nestedIPAs.count == 1, let nestedIPA = nestedIPAs.first {
            return await importStagedIPA(nestedIPA)
        }
        if identities.count == 1, profiles.count == 1 {
            return importCertificateBundle(
                identity: identities[0], profile: profiles[0],
                password: CertificateArchivePasswordDiscovery.discover(in: files))
        }
        let destination = try moveStagedFileToInbox(archive)
        importStatus = "Imported \(destination.lastPathComponent) to the Library inbox."
        return true
    }

    /// Renames a staged archive that turns out to hold a package payload and
    /// imports it like any other IPA.
    @discardableResult
    private func importStagedIPA(_ staged: URL, fileExtension: String? = nil) async -> Bool {
        let renamed: URL
        if let fileExtension {
            do {
                renamed = try StagedIPARenamer.rename(staged, toExtension: fileExtension)
            } catch {
                StoreLog.shared.capture(
                    error, category: "imports.archive", context: "Prepare ZIP-contained app package")
                importStatus =
                    "Could not prepare the ZIP-contained app for import: "
                    + error.localizedDescription
                return false
            }
        } else {
            renamed = staged
        }
        if await importStagedPackageAndMaybeSign(at: renamed) != nil {
            importStatus = "App imported to your Library."
            return true
        } else {
            importStatus = libraryStore.importError ?? "The package could not be added to the Library."
            return false
        }
    }

    /// Hands a ZIP that pairs exactly one identity with exactly one
    /// provisioning profile to the Certificates screen for review.
    private func importCertificateBundle(
        identity: URL, profile: URL, password: String?
    ) -> Bool {
        var stagedIdentity: URL?
        do {
            let profileData = try UniversalImportRouter.readBoundedData(
                of: profile,
                maximumSize: Int64(ProvisioningProfile.maximumImportSize))
            let parsedProfile = try ProvisioningProfile.parse(profileData)
            guard parsedProfile.isValid() else {
                throw StoreError.profileUnavailable(
                    "The certificate bundle contains an expired, not-yet-valid, or unverified provisioning profile.")
            }
            let identityData = try UniversalImportRouter.readBoundedData(
                of: identity,
                maximumSize: Int64(PKCS12Identity.maximumImportSize))
            let incoming = AppEnvironment.workspaceDirectory
                .appendingPathComponent("IncomingCertificates", isDirectory: true)
            let stored = incoming.appendingPathComponent(
                "Certificate-\(UUID().uuidString).p12")
            stagedIdentity = stored
            try FileManager.default.createDirectory(
                at: stored.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try identityData.write(to: stored, options: [.atomic, .completeFileProtection])
            // Publish only after the complete P12 file is durably staged.
            // Replacing an earlier handoff also clears its managed orphan file.
            guard
                replacePendingCertificateHandoff(
                    with: stored, profileData: profileData, password: password)
            else {
                throw StoreError.preconditionFailed(
                    "The certificate handoff could not be saved for secure recovery.")
            }
            stagedIdentity = nil
            importStatus = "Certificate bundle opened in Certificates for pairing and validation."
            return true
        } catch {
            if let stagedIdentity {
                try? FileManager.default.removeItem(at: stagedIdentity)
            }
            StoreLog.shared.capture(
                error, category: "imports.certificate", context: "Validate ZIP certificate bundle")
            importStatus = "The certificate bundle could not be validated: " + error.localizedDescription
            return false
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

/// Renames a ZIP-contained app without overwriting an existing staged IPA.
enum StagedIPARenamer {
    static func rename(
        _ staged: URL,
        toExtension fileExtension: String,
        fileManager: FileManager = .default
    ) throws -> URL {
        let normalizedExtension = fileExtension.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        guard !normalizedExtension.isEmpty,
            normalizedExtension.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) })
        else {
            throw StoreError.preconditionFailed("The staged package extension is invalid.")
        }
        guard staged.pathExtension.lowercased() != normalizedExtension.lowercased() else {
            return staged
        }
        let base = staged.deletingPathExtension()
        let proposed = base.appendingPathExtension(normalizedExtension)
        let destination: URL
        if fileManager.fileExists(atPath: proposed.path) {
            destination = base.deletingLastPathComponent()
                .appendingPathComponent(base.lastPathComponent + "-" + UUID().uuidString)
                .appendingPathExtension(normalizedExtension)
        } else {
            destination = proposed
        }
        try fileManager.moveItem(at: staged, to: destination)
        return destination
    }
}
