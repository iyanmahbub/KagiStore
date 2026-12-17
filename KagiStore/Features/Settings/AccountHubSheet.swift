// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import SwiftData
import SwiftUI

/// Unified account, signing-identity, certificate-vault, and settings entry point.
struct AccountHubSheet: View {
    let container: AppContainer
    var showCertificatesInitially = false
    let onDone: () -> Void

    @State private var showsCertificates = false

    @Query(sort: \StoredAppleIDAccount.updatedAt, order: .reverse)
    private var accounts: [StoredAppleIDAccount]
    @Query(sort: \StoredCertificate.importedAt, order: .reverse)
    private var certificates: [StoredCertificate]
    @AppStorage("activeVaultIdentityID") private var activeVaultIdentityID = ""
    @AppStorage("activeCertificateIdentityID") private var activeCertificateIdentityID = ""
    @AppStorage("privacyBlurWhenInactive") private var privacyMask = false
    @State private var logEntries: [String] = []
    @State private var logExportURL: URL?
    @State private var showingLogs = false

    private var activeAccount: StoredAppleIDAccount? {
        if activeVaultIdentityID.hasPrefix("certificate:") { return nil }
        if activeVaultIdentityID.hasPrefix("apple-id:") {
            let identifier = String(activeVaultIdentityID.dropFirst("apple-id:".count))
            return accounts.first(where: { $0.id.uuidString == identifier })
        }
        return accounts.first
    }

    private var activeCertificate: StoredCertificate? {
        if activeVaultIdentityID.hasPrefix("apple-id:") { return nil }
        if activeVaultIdentityID.hasPrefix("certificate:") {
            let identifier = String(activeVaultIdentityID.dropFirst("certificate:".count))
            if let certificate = certificates.first(where: { $0.id.uuidString == identifier }) { return certificate }
        }
        if let identifier = UUID(uuidString: activeCertificateIdentityID),
           let certificate = certificates.first(where: { $0.id == identifier }) {
            return certificate
        }
        return certificates.first
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(
                            privacyMask ? "Identity hidden" : (activeAccount?.appleIDEmail ?? activeCertificate?.name ?? "No active identity"),
                            systemImage: "person.crop.circle.badge.checkmark"
                        )
                            .font(.headline)
                            .lineLimit(1)
                        if !privacyMask, let account = activeAccount {
                            Text("\(account.teamName) · \(account.teamIdentifier)")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            let maximum = max(0, account.maxWeeklyAppIDs)
                            let remaining = max(0, maximum - account.registeredAppIDCount)
                            Text("Free Apple ID App ID quota: \(remaining) of \(maximum) remaining this week")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else if !privacyMask, let activeCertificate {
                            HStack {
                                Text(activeCertificate.teamName ?? "Apple Developer certificate")
                                Spacer()
                                OCSPBadgePill(status: activeCertificate.revocationStatus)
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        } else {
                            Text("Add an Apple ID or import a signing certificate to get started.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                    NavigationLink {
                        CertificatesView(container: container)
                    } label: {
                        Label("Certificates & Identity Vault", systemImage: "checkmark.seal")
                    }
                } header: {
                    Text("Signing Identity")
                }

                Section {
                    ForEach(SettingsGroup.allCases) { group in
                        NavigationLink {
                            SettingsGroupDetailView(
                                group: group,
                                container: container,
                                logEntries: $logEntries,
                                logExportURL: $logExportURL,
                                showingLogs: $showingLogs
                            )
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(group.title)
                                    Text(group.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: group.symbol)
                                    .foregroundStyle(AppTheme.accent)
                            }
                        }
                    }
                } header: {
                    Text("Settings")
                }

                Section {
                    NavigationLink {
                        HomeView(container: container)
                    } label: {
                        Label("Legacy Home Dashboard", systemImage: "rectangle.grid.2x2")
                    }
                    NavigationLink {
                        DiscoverView(container: container)
                    } label: {
                        Label("Legacy Apps Catalog", systemImage: "safari")
                    }
                    NavigationLink {
                        LibraryView(container: container)
                    } label: {
                        Label("Full Library & Signing Tools", systemImage: "square.stack.3d.up")
                    }
                    NavigationLink {
                        SettingsFeatureView(container: container)
                    } label: {
                        Label("All Settings & More Tools", systemImage: "slider.horizontal.3")
                    }
                } header: {
                    Text("More")
                }
            }
            .listStyle(.insetGrouped)
            .navigationDestination(isPresented: $showsCertificates) {
                CertificatesView(container: container)
            }
            .onAppear {
                if showCertificatesInitially { showsCertificates = true }
            }
            .navigationTitle("Account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done", action: onDone)
                }
            }
            .tint(AppTheme.accent)
            .sheet(isPresented: $showingLogs) {
                ActivityLogsView(logger: container.diagnostics, initialEventID: nil) {
                    showingLogs = false
                }
            }
        }
    }
}
