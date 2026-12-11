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
struct CertificatesView: View {
    let container: AppContainer
    @Environment(\.modelContext) var modelContext
    @Environment(\.appReduceMotionEnabled) private var reduceMotion
    @Query(sort: \StoredCertificate.importedAt, order: .reverse) var certificates: [StoredCertificate]
    @Query(sort: \StoredAppleIDAccount.updatedAt, order: .reverse) var appleIDAccounts: [StoredAppleIDAccount]
    @Query(sort: \StoredLibraryApp.name) var libraryApps: [StoredLibraryApp]
    @AppStorage("deviceUDID") var deviceUDID = ""
    @AppStorage("activeCertificateIdentityID") var activeCertificateIdentityID = ""
    @AppStorage("certificateIdentityProfiles") var identityProfilesStorage = ""
    @State var identityProfiles: [UUID: CertificateIdentityProfile] = [:]
    @State var showingImportSheet = false
    @State var startsWithZIPImport = false
    @State var incomingCertificateBundleURL: URL?
    @State var showingAppleIDSheet = false
    @State var showingExportGuide = false
    @State var editingCertificate: StoredCertificate?
    @State var isCheckingAll = false
    @State var refreshingAppleIDAccountID: UUID?
    @State var alertMessage: String?

    var activeCertificate: StoredCertificate? {
        if let id = UUID(uuidString: activeCertificateIdentityID),
           let selected = certificates.first(where: { $0.id == id }) {
            return selected
        }
        return certificates.first(where: { $0.revocationStatus.isUsableForSigning }) ?? certificates.first
    }

    var latestVerifiedAt: Date? {
        certificates.compactMap(\.lastOCSPCheckAt).max()
    }

    var verificationSummary: String {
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
        .sheet(
            isPresented: $showingImportSheet,
            onDismiss: { incomingCertificateBundleURL = nil },
            content: {
                ImportCertificateSheet(
                    container: container,
                    startsWithZIPImport: startsWithZIPImport,
                    initialArchiveURL: incomingCertificateBundleURL
                )
            }
        )
        .onAppear(perform: consumeCertificateBundleImport)
        .onChange(of: container.tabs.certificateBundleImportURL) { _, _ in
            consumeCertificateBundleImport()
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
}
