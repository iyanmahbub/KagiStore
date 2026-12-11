// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreArchives
import LocalAuthentication
import Signing
import Storage
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Import sheet for `.p12` certificate + password + `.mobileprovision` profile.
struct ImportCertificateSheet: View {
    let container: AppContainer
    var startsWithZIPImport = false
    var initialArchiveURL: URL?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @AppStorage("deviceUDID") private var deviceUDID = ""
    @AppStorage("defaultP12Label") private var defaultP12Label = ""

    @State private var nickname = ""
    @State private var password = ""
    @State private var p12URL: URL?
    @State private var provisionURL: URL?
    @State private var pendingTempCopyURL: URL?
    @State private var archiveExtractionDirectory: URL?
    @State private var showingBundleImporter = false
    @State private var didPresentInitialBundlePicker = false
    @State private var pickingTarget: PickerTarget?
    @State private var isImporting = false
    @State private var errorMessage: String?

    private enum PickerTarget: Identifiable {
        case p12
        case provision
        var id: String { self == .p12 ? "p12" : "provision" }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Identity Files") {
                    Button {
                        pickingTarget = .p12
                    } label: {
                        HStack {
                            Label("Certificate (.p12)", systemImage: "key.fill")
                            Spacer()
                            Text(p12URL?.lastPathComponent ?? "Choose File")
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    SecureField("PKCS#12 Password", text: $password)
                        .textContentType(.password)

                    Button {
                        pickingTarget = .provision
                    } label: {
                        HStack {
                            Label("Provisioning Profile", systemImage: "doc.badge.gearshape.fill")
                            Spacer()
                            Text(provisionURL?.lastPathComponent ?? "Choose File")
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }

                Section("Import Bundle") {
                    Button {
                        showingBundleImporter = true
                    } label: {
                        Label("Choose Certificate .zip Bundle", systemImage: "archivebox")
                    }
                    Text("A bundle may contain one .p12 and one matching .mobileprovision file.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Display") {
                    TextField("Optional Nickname", text: $nickname)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                            .font(.footnote)
                    }
                }
            }
            .navigationTitle("Import Certificate")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await performImport() }
                    } label: {
                        if isImporting { ProgressView() } else { Text("Import") }
                    }
                    .disabled(p12URL == nil || provisionURL == nil || isImporting)
                }
            }
            .fileImporter(
                isPresented: $showingBundleImporter,
                allowedContentTypes: [.data, .zip],
                allowsMultipleSelection: true
            ) { result in
                if pickingTarget != nil {
                    handlePickedFile(result)
                } else {
                    importZIPBundle(result)
                }
            }
            .task {
                guard !didPresentInitialBundlePicker else { return }
                didPresentInitialBundlePicker = true
                if let initialArchiveURL {
                    importZIPBundle(.success([initialArchiveURL]))
                    return
                }
                guard startsWithZIPImport else { return }
                await Task.yield()
                showingBundleImporter = true
            }
            .onAppear {
                if nickname.isEmpty { nickname = defaultP12Label }
            }
            .onDisappear {
                cleanupTemporaryFiles()
            }
        }
    }

    @MainActor
    private func performImport() async {
        guard let p12URL, let provisionURL else { return }
        isImporting = true
        defer { isImporting = false }
        do {
            let files = try await readCredentialFiles(p12URL: p12URL, provisionURL: provisionURL)
            guard let certificate = try await makeCertificate(
                p12Data: files.p12Data,
                provisionData: files.provisionData
            ) else {
                errorMessage = "Could not unlock .p12 file. Check the password and try again."
                return
            }
            try await persistImportedCertificate(
                certificate,
                p12Data: files.p12Data,
                provisionData: files.provisionData
            )
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func readCredentialFiles(
        p12URL: URL,
        provisionURL: URL
    ) async throws -> (p12Data: Data, provisionData: Data) {
        let maximumFileSize = AppContainer.maximumIncomingCredentialFileSize
        return try await Task.detached(priority: .userInitiated) {
            (
                p12Data: try BoundedFileReader.read(from: p12URL, maximumSize: maximumFileSize),
                provisionData: try BoundedFileReader.read(from: provisionURL, maximumSize: maximumFileSize)
            )
        }.value
    }

    @MainActor
    private func makeCertificate(
        p12Data: Data,
        provisionData: Data
    ) async throws -> StoredCertificate? {
        guard let extracted = OCSPRevocationChecker.extractCertificatesFromPKCS12(
            data: p12Data,
            password: password
        ) else { return nil }
        let certSummary = try OCSPRevocationChecker.parseCertificate(der: extracted.leaf)
        let profile = try MobileProvisionParser.propertyList(from: provisionData)
        guard MobileProvisionParser.authorizesDeveloperCertificate(extracted.leaf, in: profile) else {
            throw KagiError.invalidInput(
                "The .p12 certificate is not authorized by this provisioning profile."
            )
        }
        let profileTeamID = (profile["TeamIdentifier"] as? [String])?.first
        if let certificateTeamID = certSummary.organizationalUnit,
           let profileTeamID,
           certificateTeamID != profileTeamID {
            throw KagiError.invalidInput("The certificate Team ID does not match the profile Team ID.")
        }
        let deviceMatch = container.udidMatcher.evaluate(propertyList: profile, deviceUDID: deviceUDID)
        let entitlements = (profile["Entitlements"] as? [String: Any]) ?? [:]
        let xmlData = try? PropertyListSerialization.data(fromPropertyList: entitlements, format: .xml, options: 0)
        let entitlementsXML = xmlData.flatMap { String(data: $0, encoding: .utf8) }
        let status = await container.ocspChecker.checkPKCS12(
            data: p12Data,
            password: password,
            mobileProvisionData: provisionData
        )
        let expiration = effectiveExpiration(certificate: certSummary.notAfter, profile: deviceMatch.expirationDate)
        let resolvedName = nickname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? certSummary.commonName
            : nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        let certificate = StoredCertificate(
            name: resolvedName,
            expirationDate: expiration,
            teamName: deviceMatch.teamName ?? certSummary.organization,
            teamIdentifier: deviceMatch.teamIdentifier ?? certSummary.organizationalUnit,
            serialNumberHex: certSummary.serialNumberHex,
            distributionKindRaw: deviceMatch.distributionKind.rawValue,
            provisionsAllDevices: deviceMatch.provisionsAllDevices,
            provisionedDevices: deviceMatch.provisionedDevices,
            appGroups: deviceMatch.appGroups,
            entitlementKeys: deviceMatch.entitlementKeys,
            entitlementsXML: entitlementsXML
        )
        certificate.applyRevocationStatus(status)
        return certificate
    }

    private func effectiveExpiration(certificate: Date?, profile: Date?) -> Date? {
        if let certificate, let profile { return min(certificate, profile) }
        return certificate ?? profile
    }

    @MainActor
    private func persistImportedCertificate(
        _ certificate: StoredCertificate,
        p12Data: Data,
        provisionData: Data
    ) async throws {
        try await container.vault.save(p12Data, for: CertificateVaultKeys.p12(certificate.id))
        try await container.vault.save(Data(password.utf8), for: CertificateVaultKeys.password(certificate.id))
        try await container.vault.save(provisionData, for: CertificateVaultKeys.provision(certificate.id))
        _ = await container.populateDeviceUDID(fromProvisioningProfile: provisionData)
        modelContext.insert(certificate)
        try modelContext.save()
        container.refreshCertificateHealthWidget()
    }
}

extension ImportCertificateSheet {
    private func allowedTypes(for target: PickerTarget?) -> [UTType] {
        switch target {
        case .p12:
            return [UTType.pkcs12, UTType.data]
        case .provision:
            let mobileProv = UTType(filenameExtension: "mobileprovision") ?? .data
            return [mobileProv, .data]
        case nil:
            return [.data]
        }
    }

    private func handlePickedFile(_ result: Result<[URL], any Error>) {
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

    private func stageCredentialPair(_ pair: CredentialFilePairing.Pair) {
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

    private func detectedTarget(for url: URL) -> PickerTarget? {
        switch url.pathExtension.lowercased() {
        case "p12", "pfx": .p12
        case "mobileprovision", "provisionprofile": .provision
        default: nil
        }
    }

    private func copyPickedFile(_ selected: URL, for target: PickerTarget) {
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

    private func fileCopyErrorMessage(for error: any Error) -> String {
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

    private func cleanupTemporaryFiles() {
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
