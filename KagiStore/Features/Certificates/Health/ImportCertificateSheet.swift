// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreDomain
import LocalAuthentication
import Signing
import Storage
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Import sheet for `.p12` certificate + password + `.mobileprovision` profile.
struct ImportCertificateSheet: View {
    let container: AppContainer
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @AppStorage("deviceUDID") private var deviceUDID = ""

    @State private var nickname = ""
    @State private var password = ""
    @State private var p12URL: URL?
    @State private var provisionURL: URL?
    @State private var pendingTempCopyURL: URL?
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
                isPresented: Binding(
                    get: { pickingTarget != nil },
                    set: { if !$0 { pickingTarget = nil } }
                ),
                allowedContentTypes: allowedTypes(for: pickingTarget),
                allowsMultipleSelection: false
            ) { result in
                handlePickedFile(result)
            }
            .onDisappear {
                cleanupTemporaryFiles()
            }
        }
    }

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
        let currentTarget = pickingTarget
        pickingTarget = nil
        guard let currentTarget, case .success(let urls) = result, let selected = urls.first else { return }

        let tempCopy = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString)-\(selected.lastPathComponent)")
        pendingTempCopyURL = tempCopy
        Task {
            let scoped = selected.startAccessingSecurityScopedResource()
            defer { if scoped { selected.stopAccessingSecurityScopedResource() } }
            do {
                let maximumSize = AppContainer.maximumIncomingCredentialFileSize
                try await Task.detached(priority: .userInitiated) {
                    let data = try BoundedFileReader.read(from: selected, maximumSize: maximumSize)
                    try data.write(to: tempCopy, options: [.atomic, .completeFileProtection])
                }.value
                guard pendingTempCopyURL == tempCopy else {
                    try? FileManager.default.removeItem(at: tempCopy)
                    return
                }
                pendingTempCopyURL = nil
                let previousURL: URL?
                if currentTarget == .p12 {
                    previousURL = p12URL
                    p12URL = tempCopy
                } else {
                    previousURL = provisionURL
                    provisionURL = tempCopy
                }
                if let previousURL { try? FileManager.default.removeItem(at: previousURL) }
                errorMessage = nil
            } catch BoundedFileReader.ReadError.emptyFile {
                try? FileManager.default.removeItem(at: tempCopy)
                if pendingTempCopyURL == tempCopy { pendingTempCopyURL = nil }
                errorMessage = "The selected certificate or profile file is empty."
            } catch BoundedFileReader.ReadError.exceedsMaximumSize {
                try? FileManager.default.removeItem(at: tempCopy)
                if pendingTempCopyURL == tempCopy { pendingTempCopyURL = nil }
                errorMessage = "Certificate and profile files must be no larger than 32 MiB."
            } catch {
                try? FileManager.default.removeItem(at: tempCopy)
                if pendingTempCopyURL == tempCopy { pendingTempCopyURL = nil }
                errorMessage = error.localizedDescription
            }
        }
    }

    private func cleanupTemporaryFiles() {
        if let pendingTempCopyURL { try? FileManager.default.removeItem(at: pendingTempCopyURL) }
        if let p12URL { try? FileManager.default.removeItem(at: p12URL) }
        if let provisionURL { try? FileManager.default.removeItem(at: provisionURL) }
        pendingTempCopyURL = nil
        p12URL = nil
        provisionURL = nil
    }

    @MainActor
    private func performImport() async {
        guard let p12URL, let provisionURL else { return }
        isImporting = true
        defer { isImporting = false }

        do {
            let maximumFileSize = AppContainer.maximumIncomingCredentialFileSize
            let (p12Data, provData) = try await Task.detached(priority: .userInitiated) {
                (
                    try BoundedFileReader.read(from: p12URL, maximumSize: maximumFileSize),
                    try BoundedFileReader.read(from: provisionURL, maximumSize: maximumFileSize)
                )
            }.value

            guard let extracted = OCSPRevocationChecker.extractCertificatesFromPKCS12(data: p12Data,
                password: password) else {
                errorMessage = "Could not unlock .p12 file. Check the password and try again."
                return
            }

            let certSummary = try OCSPRevocationChecker.parseCertificate(der: extracted.leaf)
            let provPlist = try MobileProvisionParser.propertyList(from: provData)
            let udidMatch = container.udidMatcher.evaluate(propertyList: provPlist, deviceUDID: deviceUDID)

            let entitlementsDict = (provPlist["Entitlements"] as? [String: Any]) ?? [:]
            let entitlementsXMLData = try? PropertyListSerialization.data(fromPropertyList: entitlementsDict,
                                                                          format: .xml,
                                                                          options: 0)
            let entitlementsXML = entitlementsXMLData.flatMap { String(data: $0, encoding: .utf8) }

            let liveStatus = await container.ocspChecker.checkPKCS12(
                data: p12Data,
                password: password,
                mobileProvisionData: provData
            )

            let effectiveExpiration: Date?
            if let certExp = certSummary.notAfter, let profExp = udidMatch.expirationDate {
                effectiveExpiration = min(certExp, profExp)
            } else {
                effectiveExpiration = certSummary.notAfter ?? udidMatch.expirationDate
            }

            let resolvedName = nickname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? certSummary.commonName
                : nickname.trimmingCharacters(in: .whitespacesAndNewlines)

            let stored = StoredCertificate(
                name: resolvedName,
                expirationDate: effectiveExpiration,
                teamName: udidMatch.teamName ?? certSummary.organization,
                teamIdentifier: udidMatch.teamIdentifier ?? certSummary.organizationalUnit,
                serialNumberHex: certSummary.serialNumberHex,
                distributionKindRaw: udidMatch.distributionKind.rawValue,
                provisionsAllDevices: udidMatch.provisionsAllDevices,
                provisionedDevices: udidMatch.provisionedDevices,
                appGroups: udidMatch.appGroups,
                entitlementKeys: udidMatch.entitlementKeys,
                entitlementsXML: entitlementsXML
            )
            stored.applyRevocationStatus(liveStatus)

            try await container.vault.save(p12Data, for: CertificateVaultKeys.p12(stored.id))
            try await container.vault.save(Data(password.utf8), for: CertificateVaultKeys.password(stored.id))
            try await container.vault.save(provData, for: CertificateVaultKeys.provision(stored.id))

            modelContext.insert(stored)
            try modelContext.save()
            container.refreshCertificateHealthWidget()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
