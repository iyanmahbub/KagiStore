// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreArchives
import Signing
import Storage
import SwiftUI
import UniformTypeIdentifiers

extension ImportCertificateSheet {
    @MainActor
    func presentCertificatePicker(for target: PickerTarget?) {
        pickingTarget = target
        let presented = LibraryDocumentPicker.shared.present(
            contentTypes: allowedTypes(for: target),
            allowsMultipleSelection: target != nil,
            completion: { @MainActor @Sendable urls in
                guard !urls.isEmpty else {
                    self.pickingTarget = nil
                    return
                }
                if let target {
                    self.handlePickedFile(urls, requestedTarget: target)
                } else {
                    self.stageAndImportCertificateBundle(from: urls[0])
                }
            },
            onUnavailable: { @MainActor @Sendable in
                self.pickingTarget = nil
                self.errorMessage = "The Files picker could not be presented. Try again."
                Task { await self.recordCertificateImport(
                    stage: "picker-unavailable",
                    severity: .error,
                    summary: "The certificate file picker could not be presented."
                ) }
            }
        )
        if !presented {
            pickingTarget = nil
            errorMessage = "The Files picker is already open. Close it and try again."
            Task { await recordCertificateImport(
                stage: "picker-already-presented",
                severity: .error,
                summary: "The certificate file picker was not opened because another picker is active."
            ) }
        }
    }

    func allowedTypes(for target: PickerTarget?) -> [UTType] {
        let mobileProvision = UTType(filenameExtension: "mobileprovision") ?? .data
        switch target {
        case .p12, .provision:
            return [.item, .data, .pkcs12, .x509Certificate, mobileProvision, .archive, .zip]
        case nil:
            return [.item, .data, .archive, .zip]
        }
    }

    @MainActor
    func handlePickedFile(
        _ urls: [URL],
        requestedTarget: PickerTarget
    ) {
        defer { pickingTarget = nil }
        guard !urls.isEmpty else { return }
        Task { await recordCertificateImport(
            stage: "files-selected",
            severity: .info,
            summary: "Certificate import files were selected.",
            state: ["fileCount": String(urls.count)]
        ) }
        if urls.count == 1, let selected = urls.first, selected.pathExtension.lowercased() == "zip" {
            stageAndImportCertificateBundle(from: selected)
            return
        }
        do {
            let pair = try CredentialFilePairing.pair(from: urls)
            stageCredentialPair(pair)
        } catch let pairingError as CredentialFilePairing.PairingError {
            if urls.count == 1, let selected = urls.first {
                copyPickedFile(selected, for: detectedTarget(for: selected) ?? requestedTarget)
            } else {
                switch pairingError {
                case .missingIdentity, .missingProfile:
                    errorMessage = "Select one .p12 and one .mobileprovision file together, or choose the missing file."
                case .ambiguousSelection:
                    errorMessage = "Choose exactly one .p12 and one .mobileprovision file."
                }
                Task { await recordCertificateImport(
                    stage: "file-pairing-failed",
                    severity: .error,
                    summary: errorMessage ?? "The selected certificate files could not be paired."
                ) }
            }
        } catch {
            errorMessage = error.localizedDescription
            Task { await recordCertificateImport(
                stage: "file-pairing-failed",
                severity: .error,
                summary: "Selected credential files could not be paired.",
                technicalDetail: error.localizedDescription
            ) }
        }
    }

    @MainActor
    func stageAndImportCertificateBundle(from selected: URL) {
        guard selected.pathExtension.lowercased() == "zip" else {
            pickingTarget = nil
            errorMessage = "Choose a .zip certificate pack here, or use the certificate and profile rows."
            Task { await recordCertificateImport(
                stage: "zip-rejected",
                severity: .error,
                summary: "The certificate pack selection was not a ZIP file."
            ) }
            return
        }
        do {
            let staged = try SecurityScopedFileCopier.copy(
                from: selected,
                to: try SecurityScopedFileCopier.applicationSupportDirectory(),
                maximumSize: AppContainer.maximumIncomingCredentialFileSize
            )
            pendingTempCopyURL = staged
            Task { await recordCertificateImport(
                stage: "zip-staged",
                severity: .info,
                summary: "Certificate ZIP pack staged for extraction."
            ) }
            importZIPBundle(.success([staged]))
        } catch {
            errorMessage = fileCopyErrorMessage(for: error)
            Task { await recordCertificateImport(
                stage: "zip-stage-failed",
                severity: .error,
                summary: "Certificate ZIP pack could not be staged.",
                technicalDetail: error.localizedDescription
            ) }
        }
    }

    @MainActor
    func stageCredentialPair(_ pair: CredentialFilePairing.Pair) {
        Task { await recordCertificateImport(
            stage: "file-staging-started",
            severity: .info,
            summary: "Selected certificate and profile files are being staged."
        ) }
        let identityStaged: URL
        let profileStaged: URL
        do {
            let maximumSize = AppContainer.maximumIncomingCredentialFileSize
            let directory = try SecurityScopedFileCopier.applicationSupportDirectory()
            identityStaged = try SecurityScopedFileCopier.copy(
                from: pair.identity,
                to: directory,
                maximumSize: maximumSize
            )
            do {
                profileStaged = try SecurityScopedFileCopier.copy(
                    from: pair.profile,
                    to: directory,
                    maximumSize: maximumSize
                )
            } catch {
                try? FileManager.default.removeItem(at: identityStaged)
                throw error
            }
        } catch {
            errorMessage = fileCopyErrorMessage(for: error)
            Task { await recordCertificateImport(
                stage: "file-staging-failed",
                severity: .error,
                summary: "Selected certificate files could not be staged.",
                technicalDetail: error.localizedDescription
            ) }
            return
        }
        if let p12URL { try? FileManager.default.removeItem(at: p12URL) }
        if let provisionURL { try? FileManager.default.removeItem(at: provisionURL) }
        p12URL = identityStaged
        provisionURL = profileStaged
        pendingTempCopyURL = nil
        errorMessage = nil
        Task { await recordCertificateImport(
            stage: "files-staged",
            severity: .info,
            summary: "Selected certificate and profile files were staged successfully."
        ) }
    }

    func detectedTarget(for url: URL) -> PickerTarget? {
        switch url.pathExtension.lowercased() {
        case "p12", "pfx": .p12
        case "mobileprovision", "provisionprofile": .provision
        default: nil
        }
    }

    @MainActor
    func copyPickedFile(_ selected: URL, for target: PickerTarget) {
        do {
            let staged = try SecurityScopedFileCopier.copy(
                from: selected,
                to: try SecurityScopedFileCopier.applicationSupportDirectory(),
                maximumSize: AppContainer.maximumIncomingCredentialFileSize
            )
            let previousURL = target == .p12 ? p12URL : provisionURL
            if target == .p12 {
                p12URL = staged
            } else {
                provisionURL = staged
            }
            if let previousURL { try? FileManager.default.removeItem(at: previousURL) }
            pendingTempCopyURL = nil
            errorMessage = nil
            Task { await recordCertificateImport(
                stage: "credential-file-staged",
                severity: .info,
                summary: "A credential file was staged successfully."
            ) }
        } catch {
            pendingTempCopyURL = nil
            errorMessage = fileCopyErrorMessage(for: error)
            Task { await recordCertificateImport(
                stage: "credential-file-stage-failed",
                severity: .error,
                summary: "A selected credential file could not be staged.",
                technicalDetail: error.localizedDescription
            ) }
        }
    }

    func fileCopyErrorMessage(for error: any Error) -> String {
        guard let readError = error as? BoundedFileReader.ReadError else { return error.localizedDescription }
        switch readError {
        case .emptyFile:
            return "The selected certificate or profile file is empty."
        case .exceedsMaximumSize:
            return "Certificate and profile files must be no larger than 32 MiB."
        default:
            return error.localizedDescription
        }
    }

    func cleanupTemporaryFiles() {
        if let initialArchiveURL { try? FileManager.default.removeItem(at: initialArchiveURL) }
        if let pendingTempCopyURL { try? FileManager.default.removeItem(at: pendingTempCopyURL) }
        if let archiveExtractionDirectory {
            try? FileManager.default.removeItem(at: archiveExtractionDirectory)
        }
        if let p12URL { try? FileManager.default.removeItem(at: p12URL) }
        if let provisionURL { try? FileManager.default.removeItem(at: provisionURL) }
        pendingTempCopyURL = nil
        p12URL = nil
        provisionURL = nil
    }

}

extension ImportCertificateSheet {
    @MainActor
    func importZIPBundle(_ result: Result<[URL], any Error>) {
        guard case .success(let urls) = result, let archiveURL = urls.first else {
            if case .failure(let error) = result { errorMessage = error.localizedDescription }
            return
        }
        Task { await recordCertificateImport(
            stage: "zip-extraction-started",
            severity: .info,
            summary: "Certificate ZIP pack extraction started."
        ) }
        let extractionRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiCertificateBundle-\(UUID().uuidString)", isDirectory: true)
        Task {
            do {
                let files = try await extractCertificateFiles(
                    from: archiveURL,
                    into: extractionRoot
                )
                await recordCertificateImport(
                    stage: "zip-extraction-completed",
                    severity: .info,
                    summary: "Certificate ZIP pack extracted and scanned."
                )
                if let initialArchiveURL,
                   initialArchiveURL.standardizedFileURL == archiveURL.standardizedFileURL {
                    try? FileManager.default.removeItem(at: initialArchiveURL)
                }
                guard files.p12.count == 1, files.profiles.count == 1,
                      let p12URL = files.p12.first, let provisionURL = files.profiles.first else {
                    try? FileManager.default.removeItem(at: extractionRoot)
                    throw KagiError.invalidInput(
                        "The ZIP bundle must contain exactly one .p12 and one .mobileprovision file."
                    )
                }
                if let archiveExtractionDirectory {
                    try? FileManager.default.removeItem(at: archiveExtractionDirectory)
                }
                let oldP12URL = self.p12URL
                let oldProvisionURL = self.provisionURL
                if let oldP12URL { try? FileManager.default.removeItem(at: oldP12URL) }
                if let oldProvisionURL { try? FileManager.default.removeItem(at: oldProvisionURL) }
                self.archiveExtractionDirectory = extractionRoot
                self.p12URL = p12URL
                self.provisionURL = provisionURL
                if password.isEmpty, let discoveredPassword = files.discoveredPassword {
                    password = discoveredPassword
                }
                errorMessage = nil
            } catch {
                try? FileManager.default.removeItem(at: extractionRoot)
                errorMessage = error.localizedDescription
                await recordCertificateImport(
                    stage: "zip-extraction-failed",
                    severity: .error,
                    summary: "Certificate ZIP pack could not be extracted or paired.",
                    technicalDetail: error.localizedDescription
                )
            }
        }
    }
}
