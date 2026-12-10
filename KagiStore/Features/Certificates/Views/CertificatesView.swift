// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreNetwork
import LocalAuthentication
import Signing
import Storage
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Entry namespace for the Certificates domain (accounts, health, connectivity).
public enum CertificatesFeature {}
/// Primary Certificates dashboard for imported identities, Free Apple ID accounts, and live OCSP health.
struct CertificatesView: View {
    let container: AppContainer
    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query(sort: \StoredCertificate.importedAt, order: .reverse) private var certificates: [StoredCertificate]
    @Query(sort: \StoredAppleIDAccount.updatedAt, order: .reverse) private var appleIDAccounts: [StoredAppleIDAccount]
    @AppStorage("deviceUDID") private var deviceUDID = ""
    @State private var showingImportSheet = false
    @State private var showingAppleIDSheet = false
    @State private var isCheckingAll = false
    @State private var refreshingAppleIDAccountID: UUID?
    @State private var alertMessage: String?

    var body: some View {
        List {
            TabBarScrollMarker()
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            certificateActionsSection
            identityOverviewSection
            deviceUDIDSection

            if !appleIDAccounts.isEmpty {
                Section("Free Apple ID Accounts") {
                    ForEach(appleIDAccounts) { account in
                        VStack(alignment: .leading, spacing: 4) {
                            AppleIDAccountRow(account: account)
                            Button {
                                Task { await refreshAppleIDUsage(account) }
                            } label: {
                                HStack {
                                    Label("Refresh App ID quota", systemImage: "arrow.clockwise")
                                    Spacer()
                                    if refreshingAppleIDAccountID == account.id {
                                        ProgressView().controlSize(.small)
                                    }
                                }
                                .font(.caption.weight(.semibold))
                            }
                            .disabled(refreshingAppleIDAccountID != nil)
                        }
                        .padding(8)
                        .crystalSurface(cornerRadius: 16, tint: AppTheme.accent)
                        .listRowBackground(Color.clear)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                deleteAppleIDAccount(account)
                            } label: {
                                Label("Remove", systemImage: "trash")
                            }
                        }
                    }
                }
            }

            Section {
                if certificates.isEmpty {
                    StatusCardView(
                        title: "No signing certificates",
                        detail: "Import a .p12 certificate and .mobileprovision profile, "
                            + "or sign in with a Free Apple ID."
                    )
                } else {
                    ForEach(certificates) { cert in
                        NavigationLink {
                            CertificateDetailView(certificate: cert, container: container)
                        } label: {
                            CertificateRowView(certificate: cert, deviceUDID: deviceUDID)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                deleteCertificate(cert)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                }
            } header: {
                HStack {
                    Text("Developer & Enterprise Certificates")
                    Spacer()
                    if !certificates.isEmpty {
                        Button {
                            Task { await checkAllCertificates() }
                        } label: {
                            if isCheckingAll {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("Check All OCSP").font(.caption.weight(.semibold))
                            }
                        }
                        .disabled(isCheckingAll)
                    }
                }
            }
            Section("Sharing") {
                NavigationLink {
                    CertificateHandoffView(container: container)
                } label: {
                    Label("Certificate Handoff", systemImage: "square.and.arrow.up")
                }
                LabeledContent("Pinned hosts", value: "\(DNSConfigManager().state().pinnedHostCount)")
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(AppTheme.backgroundGradient.ignoresSafeArea())
        .tracksTabBarScroll(for: .certificates)
        .navigationTitle("Certificates")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarBackground(.bar, for: .navigationBar)
        .sheet(isPresented: $showingImportSheet) {
            ImportCertificateSheet(container: container)
        }
        .sheet(isPresented: $showingAppleIDSheet) {
            AppleIDSignInSheet(container: container)
        }
        .alert("Signing Account Status", isPresented: Binding(
            get: { alertMessage != nil },
            set: { if !$0 { alertMessage = nil } }
        )) {
            Button("OK", role: .cancel) { alertMessage = nil }
        } message: {
            Text(alertMessage ?? "")
        }
        .animation(
            reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.84),
            value: certificates.count
        )
    }

    private var certificateActionsSection: some View {
        Section {
            HStack(spacing: 12) {
                CertificateActionCard(
                    title: "Import Certificate",
                    subtitle: ".p12 + provisioning profile",
                    symbol: "signature",
                    tint: .blue
                ) {
                    showingImportSheet = true
                }
                CertificateActionCard(
                    title: "Apple ID",
                    subtitle: "Free signing account",
                    symbol: "person.badge.key.fill",
                    tint: .purple
                ) {
                    showingAppleIDSheet = true
                }
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            .listRowBackground(Color.clear)
        } header: {
            Text("SECURITY")
                .font(.caption.weight(.bold))
                .tracking(1.2)
        }
    }

    private var identityOverviewSection: some View {
        Section("Identity Overview") {
            HStack(spacing: 12) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.title2)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(certificates.count) certificate\(certificates.count == 1 ? "" : "s")")
                        .font(.headline)
                    Text("\(appleIDAccounts.count) Free Apple ID account\(appleIDAccounts.count == 1 ? "" : "s")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if certificates.contains(where: { !$0.revocationStatus.isUsableForSigning }) {
                    Label("Review", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var deviceUDIDSection: some View {
        Section {
            LabeledContent {
                HStack(spacing: 8) {
                    TextField("Paste UDID", text: $deviceUDID)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .font(.caption.monospaced())
                    PasteButton(payloadType: String.self, onPaste: applyUDIDPaste)
                        .labelStyle(.iconOnly)
                        .accessibilityLabel("Paste device UDID")
                }
            } label: {
                Label("Current Device UDID", systemImage: "iphone.gen3")
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        } header: {
            Text("Device Provisioning")
        } footer: {
            Text("Used to verify ProvisionedDevices inclusion before signing and register devices with Free Apple IDs.")
        }
    }

    private func applyUDIDPaste(_ values: [String]) {
        guard let value = values.first,
              let normalizedUDID = UDIDMatcher.normalizeUDID(value),
              UDIDMatcher.isSupportedUDID(normalizedUDID) else {
            alertMessage = "Paste a modern 24-character or legacy 40-character UDID "
                + "copied from Finder or Apple Configurator."
            return
        }
        deviceUDID = normalizedUDID
    }

    @MainActor
    private func checkAllCertificates() async {
        guard !isCheckingAll else { return }
        isCheckingAll = true
        defer { isCheckingAll = false }
        await container.logger.record(.certificateCheckStarted)
        var checkFailed = false

        for cert in certificates {
            let certID = cert.id
            guard let p12Data = try? await container.vault.data(for: CertificateVaultKeys.p12(certID)),
                  let passData = try? await container.vault.data(for: CertificateVaultKeys.password(certID)) else {
                continue
            }
            let password = String(data: passData, encoding: .utf8) ?? ""
            let provData = try? await container.vault.data(for: CertificateVaultKeys.provision(certID))
            let status = await container.ocspChecker.checkPKCS12(
                data: p12Data,
                password: password,
                mobileProvisionData: provData
            )
            if status == .checkFailed { checkFailed = true }
            cert.applyRevocationStatus(status)
        }
        try? modelContext.save()
        container.refreshCertificateHealthWidget()
        await container.logger.record(checkFailed ? .certificateCheckFailed : .certificateCheckCompleted)
    }

    @MainActor
    private func deleteCertificate(_ cert: StoredCertificate) {
        let certID = cert.id
        modelContext.delete(cert)
        try? modelContext.save()
        container.refreshCertificateHealthWidget()
        Task {
            try? await container.vault.delete(CertificateVaultKeys.p12(certID))
            try? await container.vault.delete(CertificateVaultKeys.password(certID))
            try? await container.vault.delete(CertificateVaultKeys.provision(certID))
        }
    }

    @MainActor
    private func refreshAppleIDUsage(_ account: StoredAppleIDAccount) async {
        guard refreshingAppleIDAccountID == nil else { return }
        refreshingAppleIDAccountID = account.id
        defer { refreshingAppleIDAccountID = nil }

        do {
            let usage = try await AppleIDUsageRefresher.refresh(
                account: account,
                container: container,
                modelContext: modelContext
            )
            alertMessage = "Apple reports \(usage.registeredAppIDCount) App IDs listed for this team. "
                + "New App IDs are subject to Apple's weekly limit of \(usage.maximumWeeklyAppIDs)."
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    @MainActor
    private func deleteAppleIDAccount(_ account: StoredAppleIDAccount) {
        let accountID = account.id
        modelContext.delete(account)
        try? modelContext.save()
        Task {
            try? await container.vault.delete(CertificateVaultKeys.appleIDCredentials(accountID))
        }
    }
}
