// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreNetwork
import LocalAuthentication
import Storage
import SwiftData
import SwiftUI
import UIKit

/// Certificate sharing console: authenticated `.p12` export plus SideStore/AltStore handoff URLs.
struct CertificateHandoffView: View {
    let container: AppContainer

    @Environment(\.openURL) private var openURL
    @Query(sort: \StoredCertificate.name) private var certificates: [StoredCertificate]
    @State private var selectedCertificateID: UUID?
    @State private var certificateExportURL: URL?
    @State private var showingConfirmation = false
    @State private var isWorking = false
    @State private var statusMessage: String?

    var body: some View {
        List {
            Section("Certificate Sharing") {
                Picker("Signing certificate", selection: $selectedCertificateID) {
                    Text("Choose a certificate").tag(nil as UUID?)
                    ForEach(certificates) { certificate in
                        Text(certificate.name).tag(Optional(certificate.id))
                    }
                }
                .disabled(certificateExportURL != nil || isWorking)
                if let certificateExportURL {
                    ShareLink(item: certificateExportURL) {
                        Label("Share .p12 file", systemImage: "square.and.arrow.up")
                    }
                    Button("Discard temporary export", role: .destructive) {
                        try? FileManager.default.removeItem(at: certificateExportURL)
                        self.certificateExportURL = nil
                    }
                } else {
                    Button("Prepare .p12 Handoff") {
                        Task { await prepareCertificateExport() }
                    }
                    .disabled(selectedCertificateID == nil || isWorking)
                }
                if certificateExportURL != nil {
                    Button("Create SideStore or AltStore Handoff") {
                        showingConfirmation = true
                    }
                }
                Text("""
    Export requires device authentication. Verify that the .p12 is passphrase-protected,
    and share its password through a separate trusted channel.
    """)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Certificate Handoff")
        .onChange(of: selectedCertificateID) { _, _ in
            if let certificateExportURL {
                try? FileManager.default.removeItem(at: certificateExportURL)
                self.certificateExportURL = nil
            }
        }
        .onDisappear {
            if let certificateExportURL {
                try? FileManager.default.removeItem(at: certificateExportURL)
                self.certificateExportURL = nil
            }
        }
        .alert("Certificate Handoff", isPresented: Binding(
            get: { statusMessage != nil },
            set: { if !$0 { statusMessage = nil } }
        )) {
            Button("OK", role: .cancel) { statusMessage = nil }
        } message: {
            Text(statusMessage ?? "")
        }
        .confirmationDialog(
            "The handoff URL is not a secure transport. Continue only if the .p12 is passphrase-protected "
                + "and you trust the destination.",
            isPresented: $showingConfirmation,
            titleVisibility: .visible
        ) {
            Button("Continue to SideStore") { Task { await shareCertificate(to: .sideStore) } }
            Button("Continue to AltStore") { Task { await shareCertificate(to: .altStore) } }
            Button("Cancel", role: .cancel) {}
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
            guard let data = try await container.vault.data(for: CertificateVaultKeys.p12(certificate.id)) else {
                throw KagiError.storage("The certificate is not available in the Keychain Vault.")
            }
            let safeCertificateName = certificate.name.replacingOccurrences(of: " ", with: "-")
            let exportName = "\(safeCertificateName)-\(UUID().uuidString.prefix(6)).p12"
            let exportURL = FileManager.default.temporaryDirectory
                .appendingPathComponent(exportName)
            try data.write(to: exportURL, options: [.atomic, .completeFileProtection])
            certificateExportURL = exportURL
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func shareCertificate(to destination: StoreHandoffDestination) async {
        guard let certificateExportURL else { return }
        do {
            let data = try Data(contentsOf: certificateExportURL)
            let handoff = try AppContainerBridge.certificateURL(data: data, destination: destination)
            openURL(handoff)
        } catch {
            statusMessage = error.localizedDescription
        }
    }
}
