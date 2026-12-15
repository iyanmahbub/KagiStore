// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreNetwork
import Signing
import Storage
import SwiftData
import SwiftUI
import UIKit
import UserNotifications

/// Entry namespace for the Certificates domain (accounts, health, connectivity).
public enum CertificatesFeature {}

/// The signing identity vault: a single Wallet deck, identity details, and compact device tools.
struct CertificatesView: View {
    let container: AppContainer
    @Environment(\.modelContext) var modelContext
    @Environment(\.appReduceMotionEnabled) var reduceMotion
    @Query(sort: \StoredCertificate.importedAt, order: .reverse) var certificates: [StoredCertificate]
    @Query(sort: \StoredAppleIDAccount.updatedAt, order: .reverse) var appleIDAccounts: [StoredAppleIDAccount]
    @Query(sort: \StoredLibraryApp.name) var libraryApps: [StoredLibraryApp]
    @AppStorage("deviceUDID") var deviceUDID = ""
    @AppStorage("activeCertificateIdentityID") var activeCertificateIdentityID = ""
    @AppStorage("activeVaultIdentityID") var activeVaultIdentityID = ""
    @AppStorage(AppTheme.surfaceThemeStorageKey) var structuralSurfaceThemeRawValue = AppTheme.SurfaceTheme.crystalLiquidGlass.rawValue
    @AppStorage("certificateIdentityProfiles") var identityProfilesStorage = ""
    @AppStorage("appLockEnabled") var appLockEnabled = false
    @State var identityProfiles: [UUID: CertificateIdentityProfile] = [:]
    @State var installedAppIDBundles: [AppleIDInstalledBundle] = []
    @State var showingImportSheet = false
    @State var startsWithZIPImport = false
    @State var incomingCertificateBundleURL: URL?
    @State var incomingHandoffP12URL: URL?
    @State var incomingHandoffPassword = ""
    @State var showingAppleIDSheet = false
    @State var editingCertificate: StoredCertificate?
    @State var isCheckingAll = false
    @State var refreshingAppleIDAccountID: UUID?
    @State var refreshingAllAppleIDAccounts = false
    @State var alertMessage: String?
    @State var showingProfileSwitcher = false
    @State var showingPairingImport = false
    @State var showingVaultBackup = false
    @State var detailCertificate: StoredCertificate?
    @State var expandedIdentityID: String?
    @State var expandedFingerprint = ""
    @State var tunnelAvailable: Bool?
    @State var checkingTunnel = false
    @State var copiedUDID = false
    @State var accountPendingRevocation: StoredAppleIDAccount?
    @State var walletCarouselTargetID: String?
    @State var isHeaderScrolled = false
    @Namespace var identityNamespace

    var latestVerifiedAt: Date? { certificates.compactMap(\.lastOCSPCheckAt).max() }

    var verificationSummary: String {
        guard let latestVerifiedAt else { return "Not verified yet" }
        let minutes = max(0, Int(Date.now.timeIntervalSince(latestVerifiedAt) / 60))
        if minutes < 1 { return "Verified just now" }
        if minutes < 60 { return "Verified \(minutes)m ago" }
        if minutes < 24 * 60 { return "Verified \(minutes / 60)h ago" }
        return "Verified \(minutes / 1_440)d ago"
    }

    var walletIdentities: [VaultWalletIdentity] {
        let certificateIdentities = certificates.map { certificate -> VaultWalletIdentity in
            let profile = identityProfiles[certificate.id] ?? .empty
            let isHealthy = certificate.revocationStatus.isUsableForSigning
                && (certificate.expirationDate.map { $0 > .now } ?? true)
            let tint: Color
            if !isHealthy {
                tint = .red
            } else if certificate.isAppleIDGenerated {
                tint = .cyan
            } else if certificate.distributionKindRaw.localizedCaseInsensitiveContains("app") {
                tint = Color(red: 0.88, green: 0.69, blue: 0.31)
            } else {
                tint = .green
            }
            let signedCount = libraryApps.filter { $0.signedCertificateID == certificate.id }.count
            return VaultWalletIdentity(
                id: "certificate:\(certificate.id.uuidString)",
                kind: .certificate,
                title: profile.nickname.isEmpty ? certificate.name : profile.nickname,
                subtitle: certificate.teamName ?? "Apple Developer certificate",
                teamID: certificate.teamIdentifier ?? "",
                expirationDate: certificate.expirationDate,
                isHealthy: isHealthy,
                tint: tint,
                certificate: certificate,
                account: nil,
                signedAppCount: signedCount
            )
        }
        let accountIdentities = appleIDAccounts.map { account -> VaultWalletIdentity in
            let healthy = account.expirationDate > .now
            return VaultWalletIdentity(
                id: "apple-id:\(account.id.uuidString)",
                kind: .appleID,
                title: account.appleIDEmail,
                subtitle: account.teamName,
                teamID: account.teamIdentifier,
                expirationDate: account.expirationDate,
                isHealthy: healthy,
                tint: healthy ? Color.cyan : Color.red,
                certificate: nil,
                account: account,
                signedAppCount: 0
            )
        }
        return certificateIdentities + accountIdentities
    }

    var activeIdentity: VaultWalletIdentity? {
        if let selected = walletIdentities.first(where: { $0.id == activeVaultIdentityID }) { return selected }
        if let oldID = UUID(uuidString: activeCertificateIdentityID),
           let selected = walletIdentities.first(where: { $0.certificate?.id == oldID }) { return selected }
        return walletIdentities.first(where: \.isHealthy) ?? walletIdentities.first
    }

    var body: some View {
        certificateAlerts
    }

    private var certificateCanvas: some View {
        ZStack {
            vaultBackground
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 20) {
                    vaultTitle
                    identityEntryCards
                    if walletIdentities.isEmpty {
                        emptyVaultCard
                    } else {
                        walletDeck
                        if let activeIdentity {
                            VaultIdentityDetails(
                                identity: activeIdentity,
                                signedApps: signedApps(for: activeIdentity),
                                deviceUDID: deviceUDID,
                                lastChecked: activeIdentity.certificate?.lastOCSPCheckAt
                                    ?? activeIdentity.account?.updatedAt,
                                onRefresh: { refreshIdentity(activeIdentity) },
                                onDelete: { removeIdentity(activeIdentity) },
                                onManage: { manageIdentity(activeIdentity) },
                                onResignAll: { container.tabs.select(.library) },
                                onExpand: { openDetails(for: activeIdentity) }
                            )
                        }
                    }
                    deviceTools
                    appIDQuotaTracker
                    utilityRows
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .padding(.bottom, 120)
                .frame(maxWidth: 620)
                .frame(maxWidth: .infinity)
                .overlay(alignment: .top) { TabBarScrollMarker() }
            }
            .tracksTabBarScroll(for: .certificates)
            .onPreferenceChange(TabBarScrollOffsetKey.self) { offset in
                isHeaderScrolled = offset > 4
            }
            if let expandedIdentityID,
               let identity = walletIdentities.first(where: { $0.id == expandedIdentityID }) {
                Color.black.opacity(0.68)
                    .ignoresSafeArea()
                    .transition(.opacity)
                    .onTapGesture { closeDetails() }
                    .zIndex(1)
                VaultIdentityDetailSheet(
                    identity: identity,
                    signedApps: signedApps(for: identity),
                    deviceUDID: deviceUDID,
                    fingerprintSHA256: expandedFingerprint,
                    onClose: closeDetails,
                    onManage: { manageIdentity(identity) },
                    onEdit: { if let certificate = identity.certificate { editingCertificate = certificate } },
                    onRefresh: { refreshIdentity(identity) },
                    onDelete: { removeIdentity(identity) },
                    onRevokeCertificate: { accountPendingRevocation = identity.account },
                    onReminderSettingsChanged: { Task { await updateExpiryReminderSettings() } },
                    namespace: identityNamespace
                )
                .zIndex(2)
                .transition(.opacity)
            }
        }
    }

    private var certificateBase: some View {
        certificateCanvas
        .background(vaultBackgroundColor.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(isHeaderScrolled ? .visible : .hidden, for: .navigationBar)
        .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if container.tabs.selection == .certificates {
                    HStack(spacing: 10) {
                        CertificatesImportToolbarMenu(
                            onImportCertificate: {
                                startsWithZIPImport = false
                                showingImportSheet = true
                            },
                            onImportArchive: {
                                startsWithZIPImport = true
                                showingImportSheet = true
                            },
                            onAppleID: { showingAppleIDSheet = true },
                            onPairingRecord: { showingPairingImport = true },
                            onVaultBackup: { showingVaultBackup = true }
                        )
                        ProfileAvatarButton {
                            container.tabs.settingsPresented = true
                        }
                        .overlay(alignment: .bottomTrailing) {
                            if activeIdentity?.isHealthy == true {
                                Circle().fill(Color.green).frame(width: 9, height: 9)
                                    .overlay(Circle().strokeBorder(vaultBackgroundColor, lineWidth: 1.5))
                                    .offset(x: 1, y: 1)
                            }
                        }
                        .contextMenu {
                            Button("Switch signing identity", systemImage: "person.crop.circle.badge.checkmark") {
                                showingProfileSwitcher = true
                            }
                        }
                    }
                }
            }
        }
        .task {
            identityProfiles = CertificateIdentityProfiles.decode(identityProfilesStorage)
            if activeVaultIdentityID.isEmpty, let activeIdentity { setActive(activeIdentity) }
            await checkTunnel()
        }
        .onChange(of: identityProfiles) { _, value in
            identityProfilesStorage = CertificateIdentityProfiles.encode(value)
        }
        .task(id: libraryApps.map(\.id)) {
            await loadInstalledAppIDBundles()
        }
        .task(id: container.pendingCertificateHandoffURL) {
            guard let url = container.pendingCertificateHandoffURL else { return }
            incomingHandoffP12URL = url
            incomingHandoffPassword = container.pendingCertificateHandoffPassword ?? ""
            startsWithZIPImport = false
            showingImportSheet = true
        }
    }

    private var certificateSheets: some View {
        certificateBase
        .sheet(
            isPresented: $showingImportSheet,
            onDismiss: {
                incomingCertificateBundleURL = nil
                incomingHandoffP12URL = nil
                incomingHandoffPassword = ""
                container.pendingCertificateHandoffURL = nil
                container.pendingCertificateHandoffPassword = nil
            },
            content: {
                ImportCertificateSheet(
                    container: container,
                    startsWithZIPImport: startsWithZIPImport,
                    initialArchiveURL: incomingCertificateBundleURL,
                    initialP12URL: incomingHandoffP12URL,
                    initialPassword: incomingHandoffPassword
                )
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
                    .preferredColorScheme(.dark)
            }
        )
        .sheet(isPresented: $showingAppleIDSheet) {
            AppleIDSignInSheet(container: container)
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showingPairingImport) {
            PairingImportSheet(onPick: importPairingRecord)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showingVaultBackup) {
            NavigationStack {
                Form { VaultBackupSection(container: container) }
                    .navigationTitle("Encrypted Vault Backup")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Done") { showingVaultBackup = false }
                        }
                    }
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .sheet(item: $editingCertificate) { certificate in
            CertificateIdentityEditorSheet(certificate: certificate, profile: Binding(
                get: { identityProfiles[certificate.id] ?? .empty },
                set: { identityProfiles[certificate.id] = $0 }
            ))
        }
        .sheet(item: $detailCertificate) { certificate in
            NavigationStack { CertificateDetailView(certificate: certificate, container: container) }
                .presentationDetents([.large])
        }
        .sheet(isPresented: $showingProfileSwitcher) {
            profileSwitcherSheet
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    private var certificateAlerts: some View {
        certificateSheets
        .alert("Signing Account Status", isPresented: Binding(
            get: { alertMessage != nil },
            set: { if !$0 { alertMessage = nil } }
        )) {
            Button("OK", role: .cancel) { alertMessage = nil }
        } message: { Text(alertMessage ?? "") }
        .confirmationDialog(
            "Revoke this development certificate?",
            isPresented: Binding(
                get: { accountPendingRevocation != nil },
                set: { if !$0 { accountPendingRevocation = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Revoke Certificate", role: .destructive) {
                guard let account = accountPendingRevocation else { return }
                accountPendingRevocation = nil
                Task { await revokeAccountCertificate(account) }
            }
            Button("Cancel", role: .cancel) { accountPendingRevocation = nil }
        } message: {
            Text("Apple may immediately invalidate apps signed with this certificate. This action cannot be undone.")
        }
        .animation(reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.84), value: activeVaultIdentityID)
        .onAppear(perform: consumeCertificateBundleImport)
        .onChange(of: container.tabs.certificateBundleImportURL) { _, _ in consumeCertificateBundleImport() }
    }

}
