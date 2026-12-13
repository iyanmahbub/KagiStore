// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreArchives
import Signing
import Storage
import SwiftUI
import UniformTypeIdentifiers

extension ImportCertificateSheet {
    func allowedTypes(for target: PickerTarget?) -> [UTType] {
        switch target {
        case .p12:
            return [UTType.pkcs12, UTType.data]
        case .provision:
            let mobileProv = UTType(filenameExtension: "mobileprovision") ?? .data
            return [mobileProv, .data]
        case nil:
            return [.zip, .data]
        }
    }

    func handlePickedFile(_ result: Result<[URL], any Error>) {
        let requestedTarget = pickingTarget
        pickingTarget = nil
        guard let requestedTarget, case .success(let urls) = result else { return }
        do {
            let pair = try CredentialFilePairing.pair(from: urls)
            stageCredentialPair(pair)
        } catch let pairingError as CredentialFilePairing.PairingError {
            if urls.count == 1, let selected = urls.first, let target = detectedTarget(for: selected) {
                copyPickedFile(selected, for: target)
            } else {
                switch pairingError {
                case .missingIdentity, .missingProfile:
                    errorMessage = "Select one .p12 and one .mobileprovision file together, or choose the missing file."
                case .ambiguousSelection:
                    errorMessage = "Choose exactly one .p12 and one .mobileprovision file."
                }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func stageCredentialPair(_ pair: CredentialFilePairing.Pair) {
        let operationToken = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        pendingTempCopyURL = operationToken
        Task {
            do {
                let maximumSize = AppContainer.maximumIncomingCredentialFileSize
                let copies = try await Task.detached(priority: .userInitiated) {
                    let directory = try SecurityScopedFileCopier.applicationSupportDirectory()
                    let identityStaged = try SecurityScopedFileCopier.copy(
                        from: pair.identity,
                        to: directory,
                        maximumSize: maximumSize
                    )
                    do {
                        let profileStaged = try SecurityScopedFileCopier.copy(
                            from: pair.profile,
                            to: directory,
                            maximumSize: maximumSize
                        )
                        return (identityStaged, profileStaged)
                    } catch {
                        try? FileManager.default.removeItem(at: identityStaged)
                        throw error
                    }
                }.value
                guard pendingTempCopyURL == operationToken else {
                    try? FileManager.default.removeItem(at: copies.0)
                    try? FileManager.default.removeItem(at: copies.1)
                    return
                }
                if let p12URL { try? FileManager.default.removeItem(at: p12URL) }
                if let provisionURL { try? FileManager.default.removeItem(at: provisionURL) }
                p12URL = copies.0
                provisionURL = copies.1
                pendingTempCopyURL = nil
                errorMessage = nil
            } catch {
                if pendingTempCopyURL == operationToken { pendingTempCopyURL = nil }
                errorMessage = fileCopyErrorMessage(for: error)
            }
        }
    }

    func detectedTarget(for url: URL) -> PickerTarget? {
        switch url.pathExtension.lowercased() {
        case "p12", "pfx": .p12
        case "mobileprovision", "provisionprofile": .provision
        default: nil
        }
    }

    func copyPickedFile(_ selected: URL, for target: PickerTarget) {
        let operationToken = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        pendingTempCopyURL = operationToken
        Task {
            do {
                let maximumSize = AppContainer.maximumIncomingCredentialFileSize
                let staged = try await Task.detached(priority: .userInitiated) {
                    try SecurityScopedFileCopier.copy(
                        from: selected,
                        to: try SecurityScopedFileCopier.applicationSupportDirectory(),
                        maximumSize: maximumSize
                    )
                }.value
                guard pendingTempCopyURL == operationToken else {
                    try? FileManager.default.removeItem(at: staged)
                    return
                }
                pendingTempCopyURL = nil
                let previousURL = target == .p12 ? p12URL : provisionURL
                if target == .p12 {
                    p12URL = staged
                } else {
                    provisionURL = staged
                }
                if let previousURL { try? FileManager.default.removeItem(at: previousURL) }
                errorMessage = nil
            } catch {
                if pendingTempCopyURL == operationToken { pendingTempCopyURL = nil }
                errorMessage = fileCopyErrorMessage(for: error)
            }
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
        let extractionRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiCertificateBundle-\(UUID().uuidString)", isDirectory: true)
        Task {
            do {
                let files = try await extractCertificateFiles(
                    from: archiveURL,
                    into: extractionRoot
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
            }
        }
    }
}
