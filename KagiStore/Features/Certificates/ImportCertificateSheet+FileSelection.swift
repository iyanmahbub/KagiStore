//
//  ImportCertificateSheet+FileSelection.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import UniformTypeIdentifiers
import KagiStoreKit

/// File selection for the import sheet: single picks, a p12/profile pair,
/// and ZIP bundles that unpack into both.
extension ImportCertificateSheet {
    @MainActor
    func presentCertificatePicker(for target: PickerTarget?) {
        pickingTarget = target
        isPickerPresented = true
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
    func handlePickerResult(_ result: Result<[URL], Error>) {
        defer { isPickerPresented = false; pickingTarget = nil }
        guard case .success(let urls) = result, !urls.isEmpty else { return }
        let target = pickingTarget
        if target == nil
            || (urls.count == 1
                && urls[0].pathExtension.lowercased() == "zip")
        {
            stageAndImportCertificateBundle(from: urls[0])
            return
        }
        guard let target else { return }
        if urls.count == 1, let selected = urls.first,
            detectedTarget(for: selected) == nil
        {
            copyPickedFile(selected, for: target)
            return
        }
        do {
            let pair = try pairCredentialFiles(urls)
            stageCredentialPair(pair)
        } catch let pairingError as CredentialPairingError {
            if urls.count == 1, let selected = urls.first {
                copyPickedFile(selected, for: detectedTarget(for: selected) ?? target)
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

    enum CredentialPairingError: Error {
        case missingIdentity
        case missingProfile
        case ambiguousSelection
    }

    struct CredentialFilePair {
        let identity: URL
        let profile: URL
    }

    /// Splits a multi-selection into exactly one identity and one profile.
    func pairCredentialFiles(_ urls: [URL]) throws -> CredentialFilePair {
        let identities = urls.filter { ["p12", "pfx"].contains($0.pathExtension.lowercased()) }
        let profiles = urls.filter {
            ["mobileprovision", "provisionprofile"].contains($0.pathExtension.lowercased())
        }
        guard identities.count == 1 else {
            throw identities.isEmpty
                ? CredentialPairingError.missingIdentity
                : CredentialPairingError.ambiguousSelection
        }
        guard profiles.count == 1 else {
            throw profiles.isEmpty
                ? CredentialPairingError.missingProfile
                : CredentialPairingError.ambiguousSelection
        }
        return CredentialFilePair(identity: identities[0], profile: profiles[0])
    }

    @MainActor
    func stageAndImportCertificateBundle(from selected: URL) {
        guard selected.pathExtension.lowercased() == "zip" else {
            isPickerPresented = false
            pickingTarget = nil
            errorMessage = "Choose a .zip certificate pack here, or use the certificate and profile rows."
            return
        }
        do {
            let staged = try SecurityScopedFileCopier.copy(
                from: selected,
                to: try SecurityScopedFileCopier.applicationSupportDirectory(),
                maximumSize: AppEnvironment.maximumIncomingCredentialFileSize
            )
            supersedePendingZIPImport()
            pendingTempCopyURL = staged
            importZIPBundle(.success([staged]))
        } catch {
            errorMessage = fileCopyErrorMessage(for: error)
        }
    }

    /// Cancels the logical ownership of an older ZIP extraction and
    /// removes its staged source. The extraction task checks its generation
    /// before it can publish credentials.
    @MainActor
    func supersedePendingZIPImport() {
        zipImportGeneration &+= 1
        if let pendingTempCopyURL {
            try? FileManager.default.removeItem(at: pendingTempCopyURL)
            self.pendingTempCopyURL = nil
        }
    }

    @MainActor
    func stageCredentialPair(_ pair: CredentialFilePair) {
        var identityStaged: URL?
        var profileStaged: URL?
        var committed = false
        defer {
            if !committed {
                if let identityStaged { try? FileManager.default.removeItem(at: identityStaged) }
                if let profileStaged { try? FileManager.default.removeItem(at: profileStaged) }
            }
        }

        do {
            let maximumSize = AppEnvironment.maximumIncomingCredentialFileSize
            let directory = try SecurityScopedFileCopier.applicationSupportDirectory()
            let newIdentity = try SecurityScopedFileCopier.copy(
                from: pair.identity,
                to: directory,
                maximumSize: maximumSize
            )
            identityStaged = newIdentity
            let newProfile = try SecurityScopedFileCopier.copy(
                from: pair.profile,
                to: directory,
                maximumSize: maximumSize
            )
            profileStaged = newProfile

            // Both copies are complete before either visible selection changes.
            // Keep the old pair intact on every staging failure.
            let previousIdentity = p12URL
            let previousProfile = provisionURL
            supersedePendingZIPImport()
            invalidateCertificateValidation()
            p12URL = newIdentity
            provisionURL = newProfile
            pendingTempCopyURL = nil
            errorMessage = nil
            committed = true

            if let previousIdentity, previousIdentity != newIdentity {
                try? FileManager.default.removeItem(at: previousIdentity)
            }
            if let previousProfile, previousProfile != newProfile {
                try? FileManager.default.removeItem(at: previousProfile)
            }
        } catch {
            errorMessage = fileCopyErrorMessage(for: error)
        }
    }

    func detectedTarget(for url: URL) -> PickerTarget? {
        switch url.pathExtension.lowercased() {
        case "p12", "pfx": return .p12
        case "mobileprovision", "provisionprofile": return .provision
        default: return nil
        }
    }

    @MainActor
    func copyPickedFile(_ selected: URL, for target: PickerTarget) {
        do {
            let staged = try SecurityScopedFileCopier.copy(
                from: selected,
                to: try SecurityScopedFileCopier.applicationSupportDirectory(),
                maximumSize: AppEnvironment.maximumIncomingCredentialFileSize
            )
            let previousURL = target == .p12 ? p12URL : provisionURL
            supersedePendingZIPImport()
            invalidateCertificateValidation()
            if target == .p12 {
                p12URL = staged
            } else {
                provisionURL = staged
            }
            if let previousURL, previousURL != staged {
                try? FileManager.default.removeItem(at: previousURL)
            }
            pendingTempCopyURL = nil
            errorMessage = nil
        } catch {
            pendingTempCopyURL = nil
            errorMessage = fileCopyErrorMessage(for: error)
        }
    }

    func fileCopyErrorMessage(for error: any Error) -> String {
        guard let copyError = error as? SecurityScopedFileCopier.CopyError else {
            return error.localizedDescription
        }
        switch copyError {
        case .exceedsMaximumSize:
            return "Certificate and profile files must be no larger than 32 MiB."
        case .missingOrUnreadable:
            return "The selected certificate or profile file is empty."
        default:
            return copyError.errorDescription ?? error.localizedDescription
        }
    }

    @MainActor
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

    @MainActor
    func importZIPBundle(_ result: Result<[URL], any Error>) {
        guard case .success(let urls) = result, let archiveURL = urls.first else {
            if case .failure(let error) = result { errorMessage = error.localizedDescription }
            return
        }
        let extractionRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiCertificateBundle-\(UUID().uuidString)", isDirectory: true)
        zipImportGeneration &+= 1
        let generation = zipImportGeneration
        Task {
            do {
                let files = try await extractCertificateFiles(
                    from: archiveURL,
                    into: extractionRoot,
                    maximumArchiveSize: AppEnvironment.maximumIncomingCredentialFileSize
                )
                if let pendingTempCopyURL,
                    pendingTempCopyURL.standardizedFileURL == archiveURL.standardizedFileURL
                {
                    try? FileManager.default.removeItem(at: pendingTempCopyURL)
                    self.pendingTempCopyURL = nil
                }
                if let initialArchiveURL,
                    initialArchiveURL.standardizedFileURL == archiveURL.standardizedFileURL
                {
                    try? FileManager.default.removeItem(at: initialArchiveURL)
                }
                guard zipImportGeneration == generation else {
                    try? FileManager.default.removeItem(at: extractionRoot)
                    return
                }
                guard files.p12.count == 1, files.profiles.count == 1,
                    let extractedP12 = files.p12.first,
                    let extractedProfile = files.profiles.first
                else {
                    throw StoreError.preconditionFailed(
                        "The ZIP bundle must contain exactly one .p12 and one .mobileprovision file.")
                }
                let previousP12URL = p12URL
                let previousProvisionURL = provisionURL
                invalidateCertificateValidation()
                if let archiveExtractionDirectory {
                    try? FileManager.default.removeItem(at: archiveExtractionDirectory)
                }
                if let oldP12URL = previousP12URL { try? FileManager.default.removeItem(at: oldP12URL) }
                if let oldProvisionURL = previousProvisionURL {
                    try? FileManager.default.removeItem(at: oldProvisionURL)
                }
                archiveExtractionDirectory = extractionRoot
                p12URL = extractedP12
                provisionURL = extractedProfile
                if password.isEmpty, let discoveredPassword = files.discoveredPassword {
                    password = discoveredPassword
                }
                errorMessage = nil
            } catch {
                try? FileManager.default.removeItem(at: extractionRoot)
                guard zipImportGeneration == generation else { return }
                errorMessage = error.localizedDescription
            }
        }
    }
}
