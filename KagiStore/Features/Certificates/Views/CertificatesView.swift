// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreNetwork
import Signing
import Storage
import SwiftData
import SwiftUI
import UserNotifications

/// Entry namespace for the Certificates domain (accounts, health, connectivity).
public enum CertificatesFeature {}
/// Primary Certificates dashboard for imported identities, Free Apple ID accounts, and live OCSP health.
struct CertificatesView: View { // swiftlint:disable:this type_body_length
    let container: AppContainer
    @Environment(\.modelContext) var modelContext
    @Environment(\.appReduceMotionEnabled) private var reduceMotion
    @Query(sort: \StoredCertificate.importedAt, order: .reverse) private var certificates: [StoredCertificate]
    @Query(sort: \StoredAppleIDAccount.updatedAt, order: .reverse) private var appleIDAccounts: [StoredAppleIDAccount]
    @Query(sort: \StoredLibraryApp.name) private var libraryApps: [StoredLibraryApp]
    @AppStorage("deviceUDID") private var deviceUDID = ""
    @AppStorage("activeCertificateIdentityID") private var activeCertificateIdentityID = ""
    @AppStorage("certificateIdentityProfiles") private var identityProfilesStorage = ""
    @State private var identityProfiles: [UUID: CertificateIdentityProfile] = [:]
    @State private var showingImportSheet = false
    @State private var startsWithZIPImport = false
    @State private var showingAppleIDSheet = false
    @State private var showingExportGuide = false
    @State private var editingCertificate: StoredCertificate?
    @State private var isCheckingAll = false
    @State private var refreshingAppleIDAccountID: UUID?
    @State private var alertMessage: String?

    private var activeCertificate: StoredCertificate? {
        if let id = UUID(uuidString: activeCertificateIdentityID),
           let selected = certificates.first(where: { $0.id == id }) {
            return selected
        }
        return certificates.first(where: { $0.revocationStatus.isUsableForSigning }) ?? certificates.first
    }

    private var latestVerifiedAt: Date? {
        certificates.compactMap(\.lastOCSPCheckAt).max()
    }

    private var verificationSummary: String {
        guard let latestVerifiedAt else { return "Not verified yet" }
        let minutes = max(0, Int(Date.now.timeIntervalSince(latestVerifiedAt) / 60))
        if minutes < 1 { return "Verified just now" }
        if minutes < 60 { return "Verified \(minutes)m ago" }
        let hours = minutes / 60
        if hours < 24 { return "Verified \(hours)h ago" }
        return "Verified \(hours / 24)d ago"
    }

    var body: some View {
        List {
            TabBarScrollMarker()
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            certificateHeaderSection
            certificateActionsSection
            identityOverviewSection
            deviceUDIDSection
            PairingRecordSection(container: container)

            if !appleIDAccounts.isEmpty {
                Section("Free & Paid Apple ID Accounts") {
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
                        certificateCard(cert)
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) { deleteCertificate(cert) } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                    }
                }
            } header: {
                Text("Apple Developer & Distribution Certificates")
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
        .navigationBarTitleDisplayMode(.large)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarBackground(.bar, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    Task { await checkAllCertificates() }
                } label: {
                    HStack(spacing: 5) {
                        if isCheckingAll {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Check All Now")
                                .font(.caption.weight(.semibold))
                            Text(verificationSummary)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .disabled(isCheckingAll || certificates.isEmpty)
                .accessibilityLabel("Check all certificates now. \(verificationSummary)")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Import .p12 & .mobileprovision", systemImage: "signature") {
                        startsWithZIPImport = false
                        showingImportSheet = true
                    }
                    Button("Import Certificate .zip Bundle", systemImage: "archivebox") {
                        startsWithZIPImport = true
                        showingImportSheet = true
                    }
                    Button("Sign In with Apple ID", systemImage: "person.badge.key") {
                        showingAppleIDSheet = true
                    }
                    Button("How to Export .p12 Guide", systemImage: "questionmark.circle") {
                        showingExportGuide = true
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.headline.weight(.semibold))
                }
                .accessibilityLabel("Add Identity")
            }
        }
        .task {
            identityProfiles = CertificateIdentityProfiles.decode(identityProfilesStorage)
        }
        .onChange(of: identityProfiles) { _, value in
            identityProfilesStorage = CertificateIdentityProfiles.encode(value)
        }
        .sheet(isPresented: $showingImportSheet) {
            ImportCertificateSheet(container: container, startsWithZIPImport: startsWithZIPImport)
        }
        .sheet(isPresented: $showingAppleIDSheet) {
            AppleIDSignInSheet(container: container)
        }
        .sheet(isPresented: $showingExportGuide) {
            CertificateExportGuideSheet()
        }
        .sheet(item: $editingCertificate) { certificate in
            CertificateIdentityEditorSheet(
                certificate: certificate,
                profile: Binding(
                    get: { identityProfiles[certificate.id] ?? .empty },
                    set: { identityProfiles[certificate.id] = $0 }
                )
            )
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

    private var certificateHeaderSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                Text("KEYCHAIN VAULT · ZERO TELEMETRY")
                    .font(.caption.weight(.bold))
                    .tracking(1.2)
                    .foregroundStyle(.secondary)
                if let activeCertificate {
                    ActiveIdentityHeroCard(
                        certificate: activeCertificate,
                        nickname: identityProfiles[activeCertificate.id]?.nickname ?? "",
                        colorTag: identityProfiles[activeCertificate.id]?.colorTag ?? "blue",
                        deviceUDID: deviceUDID,
                        onEdit: { editingCertificate = activeCertificate },
                        onSetActive: { activeCertificateIdentityID = activeCertificate.id.uuidString }
                    )
                } else {
                    StatusCardView(
                        title: "No active signing identity",
                        detail: "Import a certificate or connect an Apple ID to provision an identity."
                    )
                }
            }
            .background(alignment: .topTrailing) {
                ThemeAmbientGlow()
                    .frame(width: 180, height: 110)
                    .offset(x: 24, y: -12)
            }
            .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
            .listRowBackground(Color.clear)
        }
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

    private func certificateCard(_ certificate: StoredCertificate) -> some View {
        let signedApps = libraryApps.filter { $0.signedCertificateID == certificate.id }
        let isActive = activeCertificate?.id == certificate.id
        return DisclosureGroup {
            VStack(alignment: .leading, spacing: 10) {
                LabeledContent("Team", value: certificate.teamName ?? certificate.teamIdentifier ?? "Unknown")
                if let teamID = certificate.teamIdentifier {
                    LabeledContent("Team ID", value: teamID)
                }
                LabeledContent("Type", value: certificate.distributionKindRaw)
                LabeledContent(
                    "Expires",
                    value: certificate.expirationDate?.formatted(date: .abbreviated, time: .omitted) ?? "Unknown"
                )
                LabeledContent("OCSP", value: certificate.revocationStatus.displayTitle)
                LabeledContent(
                    "Last checked",
                    value: certificate.lastOCSPCheckAt?.formatted(date: .abbreviated, time: .shortened) ?? "Never"
                )
                LabeledContent("Provisioned devices", value: certificate.provisionsAllDevices
                    ? "All devices" : "\(certificate.provisionedDevices.count)")
                LabeledContent("App groups", value: "\(certificate.appGroups.count)")
                if let serial = certificate.serialNumberHex, !serial.isEmpty {
                    LabeledContent("Serial", value: serial)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Signed apps · \(signedApps.count)")
                        .font(.subheadline.weight(.semibold))
                    if signedApps.isEmpty {
                        Text("No library apps currently use this identity.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        ForEach(signedApps.prefix(5)) { app in
                            Label(app.name, systemImage: "app")
                                .font(.caption)
                                .lineLimit(1)
                        }
                        if signedApps.count > 5 {
                            Text("and \(signedApps.count - 5) more")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                HStack {
                    NavigationLink {
                        CertificateDetailView(certificate: certificate, container: container)
                    } label: {
                        Label("Details", systemImage: "info.circle")
                    }
                    Button {
                        activeCertificateIdentityID = certificate.id.uuidString
                    } label: {
                        Label(isActive ? "Active" : "Set Active", systemImage: "checkmark.seal")
                    }
                    .disabled(isActive)
                    Button {
                        editingCertificate = certificate
                    } label: {
                        Label("Edit", systemImage: "pencil")
                    }
                }
                .buttonStyle(.bordered)
            }
            .padding(.vertical, 6)
        } label: {
            CertificateRowView(
                certificate: certificate,
                deviceUDID: deviceUDID,
                nickname: identityProfiles[certificate.id]?.nickname,
                groupName: identityProfiles[certificate.id]?.groupName
            )
            .contentShape(Rectangle())
        }
        .listRowBackground(Color.clear)
        .contextMenu {
            Button("Set as Active Identity", systemImage: "checkmark.seal") {
                activeCertificateIdentityID = certificate.id.uuidString
            }
            Button("Edit Nickname and Tag", systemImage: "pencil") {
                editingCertificate = certificate
            }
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
        var newlyRevoked: [String] = []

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
            if case .valid = cert.revocationStatus, case .revoked = status {
                newlyRevoked.append(cert.name)
            }
            cert.applyRevocationStatus(status)
        }
        try? modelContext.save()
        container.refreshCertificateHealthWidget()
        await container.logger.record(checkFailed ? .certificateCheckFailed : .certificateCheckCompleted)
        if !newlyRevoked.isEmpty {
            let names = newlyRevoked.joined(separator: ", ")
            alertMessage = "Apple reports a newly revoked signing identity: \(names). "
                + "Stop using it and re-sign affected apps."
            await postRevocationNotification(for: names)
        }
    }

    @MainActor
    private func postRevocationNotification(for certificateNames: String) async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
            return
        }
        let content = UNMutableNotificationContent()
        content.title = "Signing identity revoked"
        content.body = "\(certificateNames) was reported revoked. Review affected apps."
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "certificate-revoked-\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        try? await center.add(request)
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

}
