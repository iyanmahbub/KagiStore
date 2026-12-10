// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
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
    @Query(sort: \StoredLibraryApp.addedAt, order: .reverse) private var libraryApps: [StoredLibraryApp]

    @State private var x509Summary: X509CertificateSummary?
    @State private var fingerprintSHA1 = ""
    @State private var fingerprintSHA256 = ""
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

    private var signedApps: [StoredLibraryApp] {
        libraryApps.filter { $0.signedCertificateID == certificate.id }
    }

    private var capabilityStates: [(String, Bool)] {
        let keys = Set(certificate.entitlementKeys)
        let xml = certificate.entitlementsXML ?? ""
        return [
            ("Push Notifications", keys.contains("aps-environment")),
            ("App Groups", !certificate.appGroups.isEmpty),
            ("Widgets & Extensions", xml.contains("com.apple.developer.extension")),
            ("Live Activities", keys.contains("com.apple.developer.activitykit")),
            ("Associated Domains", keys.contains("com.apple.developer.associated-domains")),
            ("iCloud", keys.contains { $0.contains("icloud") })
        ]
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

            Section("X.509 Certificate") {
                LabeledContent(
                    "Serial Number",
                    value: x509Summary?.serialNumberHex ?? certificate.serialNumberHex ?? "—"
                )
                LabeledContent("Issuer", value: x509Summary?.issuerCommonName ?? "Unavailable")
                if let issuerUnit = x509Summary?.issuerOrganizationalUnit {
                    LabeledContent("Issuer Organization", value: issuerUnit)
                }
                LabeledContent("Team", value: certificate.teamName ?? "—")
                LabeledContent("Team ID", value: certificate.teamIdentifier ?? "—")
                if let notBefore = x509Summary?.notBefore {
                    LabeledContent("Created", value: notBefore.formatted(date: .abbreviated, time: .shortened))
                }
                if let expirationDate = certificate.expirationDate {
                    LabeledContent("Expires", value: expirationDate.formatted(date: .abbreviated, time: .shortened))
                }
                LabeledContent("SHA-1", value: fingerprintSHA1.isEmpty ? "Unavailable" : fingerprintSHA1)
                    .font(.caption2.monospaced())
                LabeledContent("SHA-256", value: fingerprintSHA256.isEmpty ? "Unavailable" : fingerprintSHA256)
                    .font(.caption2.monospaced())
            }

            Section("Signed Apps (\(signedApps.count))") {
                if signedApps.isEmpty {
                    Text("No Library apps currently reference this certificate.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(signedApps) { app in
                        LabeledContent(app.name, value: app.version)
                    }
                    Button("Open Library to Re-Sign", systemImage: "arrow.triangle.2.circlepath") {
                        container.tabs.select(.library)
                    }
                }
            }

            Section("Capabilities & Entitlements (\(certificate.entitlementKeys.count))") {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading) {
                    ForEach(Array(capabilityStates.enumerated()), id: \.offset) { item in
                        let capability = item.element
                        Label(
                            capability.0,
                            systemImage: capability.1 ? "checkmark.circle.fill" : "minus.circle"
                        )
                        .font(.caption2)
                        .foregroundStyle(capability.1 ? .green : .secondary)
                        .padding(.vertical, 3)
                    }
                }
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
        .task { await loadX509Metadata() }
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
    private func loadX509Metadata() async {
        guard let p12 = try? await container.vault.data(for: CertificateVaultKeys.p12(certificate.id)),
              let passwordData = try? await container.vault.data(
                for: CertificateVaultKeys.password(certificate.id)
              ),
              let password = String(data: passwordData, encoding: .utf8),
              let extracted = OCSPRevocationChecker.extractCertificatesFromPKCS12(
                data: p12,
                password: password
              ),
              let summary = try? OCSPRevocationChecker.parseCertificate(der: extracted.leaf) else {
            return
        }
        x509Summary = summary
        fingerprintSHA1 = Self.fingerprint(Data(Insecure.SHA1.hash(data: extracted.leaf)))
        fingerprintSHA256 = Self.fingerprint(Data(SHA256.hash(data: extracted.leaf)))
    }

    private static func fingerprint(_ digest: Data) -> String {
        digest.map { String(format: "%02X", $0) }.joined(separator: ":")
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
