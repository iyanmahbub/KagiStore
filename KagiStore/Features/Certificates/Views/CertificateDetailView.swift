// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import LocalAuthentication
import Signing
import Storage
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Detailed certificate inspector: expiry countdown, live OCSP check, UDID match,
/// capabilities viewer, and Face ID-protected `.p12` export.
struct CertificateDetailView: View {
    @Bindable var certificate: StoredCertificate
    let container: AppContainer
    @Environment(\.modelContext) private var modelContext
    @AppStorage("deviceUDID") private var deviceUDID = ""

    @State private var isCheckingOCSP = false
    @State private var exportedP12Document: ExportedPKCS12Document?
    @State private var showingExportExporter = false
    @State private var statusAlertMessage: String?

    private var udidStatusDescription: (included: Bool, detail: String) {
        if certificate.provisionsAllDevices {
            return (true, "Enterprise profile provisions all iOS devices.")
        }
        guard let normalized = UDIDMatcher.normalizeUDID(deviceUDID) else {
            return (
            !certificate.provisionedDevices.isEmpty,
            "\(certificate.provisionedDevices.count) provisioned device(s). Enter your UDID to verify inclusion."
        )
        }
        let matched = certificate.provisionedDevices.contains { UDIDMatcher.normalizeUDID($0) == normalized }
        return (
            matched,
            matched
                ? "Device UDID \(normalized) is authorized by this profile."
                : "Device UDID \(normalized) is NOT listed in ProvisionedDevices "
                    + "(\(certificate.provisionedDevices.count) total)."
        )
    }

    var body: some View {
        List {
            Section {
                HStack(spacing: 18) {
                    ExpiryCountdownRing(expirationDate: certificate.expirationDate, size: 70)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(certificate.name)
                            .font(.title3.bold())
                        Text(certificate.teamName ?? "Apple Developer")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        if let exp = certificate.expirationDate {
                            Text("Expires \(exp.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.vertical, 6)
            }

            Section("Live Apple OCSP Status") {
                HStack {
                    Label("Revocation State", systemImage: "network.badge.shield.half.filled")
                    Spacer()
                    OCSPBadgePill(status: certificate.revocationStatus)
                }
                if case .revoked(let date, let reason) = certificate.revocationStatus {
                    if let date {
                        LabeledContent("Revoked On", value: date.formatted(date: .abbreviated, time: .shortened))
                    }
                    if let reason {
                        LabeledContent("Reason", value: reason)
                    }
                }
                if let checked = certificate.lastOCSPCheckAt {
                    LabeledContent("Last Checked", value: checked.formatted(date: .abbreviated, time: .shortened))
                }
                Button {
                    Task { await checkOCSPNow() }
                } label: {
                    HStack {
                        Label("Check Now", systemImage: "arrow.triangle.2.circlepath")
                        Spacer()
                        if isCheckingOCSP { ProgressView() }
                    }
                }
                .disabled(isCheckingOCSP)
            }

            Section("UDID & Distribution") {
                LabeledContent("Distribution", value: certificate.distributionKindRaw.capitalized)
                if let teamID = certificate.teamIdentifier {
                    LabeledContent("Team ID", value: teamID)
                }
                if let serial = certificate.serialNumberHex {
                    LabeledContent("Serial", value: serial)
                }
                HStack(alignment: .top, spacing: 10) {
                    Image(
                        systemName: udidStatusDescription.included
                            ? "checkmark.shield.fill"
                            : "exclamationmark.triangle.fill"
                    )
                        .foregroundStyle(udidStatusDescription.included ? .green : .orange)
                    Text(udidStatusDescription.detail)
                        .font(.subheadline)
                }
            }

            Section("Capabilities & Entitlements (\(certificate.entitlementKeys.count))") {
                if !certificate.appGroups.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Authorized App Groups")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ForEach(certificate.appGroups, id: \.self) { group in
                            Text(group)
                                .font(.caption.monospaced())
                        }
                    }
                }
                ForEach(certificate.entitlementKeys, id: \.self) { key in
                    Label(key, systemImage: "checkmark.circle")
                        .font(.caption.monospaced())
                }
                if let xml = certificate.entitlementsXML, !xml.isEmpty {
                    DisclosureGroup("Raw Entitlements XML") {
                        ScrollView(.horizontal, showsIndicators: true) {
                            Text(xml)
                                .font(.caption2.monospaced())
                                .textSelection(.enabled)
                        }
                    }
                }
            }

            Section("Security & Backup") {
                Button {
                    Task { await authenticateAndExportP12() }
                } label: {
                    Label("Export .p12 Certificate (Face ID)", systemImage: "faceid")
                }
            }
        }
        .navigationTitle("Certificate Details")
        .navigationBarTitleDisplayMode(.inline)
        .fileExporter(
            isPresented: $showingExportExporter,
            document: exportedP12Document,
            contentType: .pkcs12,
            defaultFilename: "\(certificate.name.replacingOccurrences(of: " ", with: "-")).p12"
        ) { result in
            if case .failure(let err) = result {
                statusAlertMessage = err.localizedDescription
            }
            exportedP12Document = nil
        }
        .alert("Certificate", isPresented: Binding(
            get: { statusAlertMessage != nil },
            set: { if !$0 { statusAlertMessage = nil } }
        )) {
            Button("OK", role: .cancel) { statusAlertMessage = nil }
        } message: {
            Text(statusAlertMessage ?? "")
        }
    }

    @MainActor
    private func checkOCSPNow() async {
        guard !isCheckingOCSP else { return }
        isCheckingOCSP = true
        defer { isCheckingOCSP = false }

        let certID = certificate.id
        guard let p12Data = try? await container.vault.data(for: CertificateVaultKeys.p12(certID)),
              let passData = try? await container.vault.data(for: CertificateVaultKeys.password(certID)) else {
            statusAlertMessage = "Certificate credentials are missing from the Keychain Vault."
            return
        }
        let password = String(data: passData, encoding: .utf8) ?? ""
        let provData = try? await container.vault.data(for: CertificateVaultKeys.provision(certID))
        let status = await container.ocspChecker.checkPKCS12(
            data: p12Data,
            password: password,
            mobileProvisionData: provData
        )
        certificate.applyRevocationStatus(status)
        try? modelContext.save()
        container.refreshCertificateHealthWidget()
    }

    @MainActor
    private func authenticateAndExportP12() async {
        let authContext = LAContext()
        var authError: NSError?
        let reason = "Authenticate to export the private signing certificate (.p12)."

        let authenticated: Bool
        if authContext.canEvaluatePolicy(.deviceOwnerAuthentication, error: &authError) {
            do {
                authenticated = try await authContext.evaluatePolicy(
                    .deviceOwnerAuthentication,
                    localizedReason: reason
                )
            } catch {
                statusAlertMessage = error.localizedDescription
                return
            }
        } else {
            statusAlertMessage = authError?.localizedDescription
                ?? "Biometric or passcode authentication is required to export .p12 credentials."
            return
        }

        guard authenticated else { return }
        guard let p12Data = try? await container.vault.data(for: CertificateVaultKeys.p12(certificate.id)) else {
            statusAlertMessage = "Could not retrieve .p12 archive from Keychain Vault."
            return
        }
        exportedP12Document = ExportedPKCS12Document(data: p12Data)
        showingExportExporter = true
    }
}
