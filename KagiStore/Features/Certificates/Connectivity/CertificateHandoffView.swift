// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreNetwork
import LocalAuthentication
import Signing
import Storage
import SwiftData
import SwiftUI

/// Creates password-protected certificate files and direct in-app handoff links.
struct CertificateHandoffView: View {
    let container: AppContainer

    @Environment(\.openURL) private var openURL
    @Query(sort: \StoredCertificate.name) private var certificates: [StoredCertificate]
    @State private var selectedCertificateID: UUID?
    @State private var certificateExportURL: URL?
    @State private var exportPassword = ""
    @State private var isWorking = false
    @State private var statusMessage: String?

    var body: some View {
        List {
            Section {
                Picker("Signing certificate", selection: $selectedCertificateID) {
                    Text("Choose a certificate").tag(nil as UUID?)
                    ForEach(certificates) { certificate in
                        Text(certificate.name).tag(Optional(certificate.id))
                    }
                }
                SecureField("New export password", text: $exportPassword)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if let certificateExportURL {
                    ShareLink(item: certificateExportURL) {
                        Label("Share password-protected .p12", systemImage: "square.and.arrow.up")
                    }
                    Button("Open handoff link") {
                        Task { await openCertificateHandoff() }
                    }
                    .disabled(isWorking || exportPassword.isEmpty)
                    Button("Discard temporary export", role: .destructive) {
                        try? FileManager.default.removeItem(at: certificateExportURL)
                        self.certificateExportURL = nil
                    }
                } else {
                    Button("Prepare modern .p12 export") {
                        Task { await prepareCertificateExport() }
                    }
                    .disabled(selectedCertificateID == nil || exportPassword.isEmpty || isWorking)
                }
                Text("The export uses PBES2 with AES-256 and SHA-256 integrity. A handoff link contains the archive and its password; share it only through a trusted channel.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } header: { Text("Certificate Handoff") }
        }
        .navigationTitle("Certificate Handoff")
        .onChange(of: selectedCertificateID) { _, _ in discardExport() }
        .onChange(of: exportPassword) { _, _ in discardExport() }
        .onDisappear(perform: discardExport)
        .alert("Certificate Handoff", isPresented: Binding(
            get: { statusMessage != nil },
            set: { if !$0 { statusMessage = nil } }
        )) {
            Button("OK", role: .cancel) { statusMessage = nil }
        } message: {
            Text(statusMessage ?? "")
        }
    }

    private func prepareCertificateExport() async {
        guard let selectedCertificateID,
              let certificate = certificates.first(where: { $0.id == selectedCertificateID }) else {
            statusMessage = "Select a signing certificate first."
            return
        }
        let context = LAContext()
        var authenticationError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &authenticationError) else {
            statusMessage = authenticationError?.localizedDescription ?? "Device authentication is unavailable."
            return
        }
        isWorking = true
        defer { isWorking = false }
        do {
            try await context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: "Authenticate before sharing a signing certificate."
            )
            guard let source = try await container.vault.data(for: CertificateVaultKeys.p12(certificate.id)),
                  let oldPasswordData = try await container.vault.data(for: CertificateVaultKeys.password(certificate.id)),
                  let oldPassword = String(data: oldPasswordData, encoding: .utf8) else {
                throw KagiError.storage("The certificate or its password is unavailable in the secure vault.")
            }
            let modernArchive = try PasswordProtectedPKCS12Archive.reencrypt(
                source,
                oldPassword: oldPassword,
                newPassword: exportPassword
            )
            let exportURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("handoff_certificate.p12")
            try modernArchive.write(to: exportURL, options: [.atomic, .completeFileProtection])
            certificateExportURL = exportURL
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func openCertificateHandoff() async {
        guard let certificateExportURL else { return }
        do {
            let data = try Data(contentsOf: certificateExportURL)
            let url = try AppContainerBridge.certificateHandoffURL(
                data: data,
                password: exportPassword,
                applicationScheme: container.configuration.urlScheme
            )
            openURL(url)
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func discardExport() {
        guard let certificateExportURL else { return }
        try? FileManager.default.removeItem(at: certificateExportURL)
        self.certificateExportURL = nil
    }
}
