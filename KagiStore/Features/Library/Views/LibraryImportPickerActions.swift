// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import OSLog
import Storage
import UniformTypeIdentifiers

extension LibraryView {
    @MainActor
    func performPreferredImportAction() {
        switch ThemeVisualProfile.PreferredImportAction(rawValue: preferredImportActionRawValue) ?? .browseFiles {
        case .browseFiles:
            presentLibraryFilePicker()
        case .downloadFromURL:
            showingURLPrompt = true
        case .wifiTransfer:
            showingFilesConsole = true
        }
    }

    @MainActor
    func presentLibraryFilePicker() {
        let unavailable: @MainActor @Sendable () -> Void = {
            statusMessage = "The Files picker could not be presented. Try again."
        }
        let presented = LibraryDocumentPicker.shared.present(
            contentTypes: [
                UTType(filenameExtension: "ipa") ?? .data,
                UTType(filenameExtension: "tipa") ?? .data,
                .item,
                .data,
                .archive,
                .zip
            ],
            completion: { @MainActor @Sendable urls in
                guard let url = urls.first else { return }
                importSelectedFile(from: url)
            },
            onUnavailable: { @MainActor @Sendable in unavailable() }
        )
        if !presented {
            statusMessage = "The Files picker is already open. Try again when it closes."
        }
    }

    @MainActor
    func importSelectedFile(from url: URL) {
        do {
            // Persist a security-scoped selection before the picker callback returns.
            let directory = try SecurityScopedFileCopier.applicationSupportDirectory()
            let staged = try SecurityScopedFileCopier.copy(from: url, to: directory)
            Task { await importStagedSelection(staged) }
        } catch {
            statusMessage = "Could not stage this file from Files. Download it in Files and retry. "
                + error.localizedDescription
        }
    }

    func logImportedIPA(_ app: StoredLibraryApp) {
        let logger = Logger(subsystem: container.configuration.bundleIdentifier, category: "library")
        logger.info(
            "[LIBRARY] [INFO] Imported IPA: \(app.name, privacy: .public) \(app.version, privacy: .public)"
        )
    }
}
