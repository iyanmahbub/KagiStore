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
                identitySection
                quickAccessSection
                settingsCategoriesSection
                moreSection
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background { AppTheme.canvasBackground.ignoresSafeArea() }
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

    private var identitySection: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                identityHeader
                if !privacyMask, let account = activeAccount {
                    Text("\(account.teamName) · \(account.teamIdentifier)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    let maximum = max(0, account.maxWeeklyAppIDs)
                    let remaining = max(0, maximum - account.registeredAppIDCount)
                    Label(
                        "\(remaining) of \(maximum) app IDs remaining this week",
                        systemImage: "gauge"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                } else if !privacyMask, let activeCertificate {
                    HStack {
                        Label(
                            activeCertificate.teamName ?? "Apple Developer certificate",
                            systemImage: "person.text.rectangle"
                        )
                        Spacer(minLength: 8)
                        OCSPBadgePill(status: activeCertificate.revocationStatus)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                } else {
                    Text(privacyMask
                         ? "Your signing identity is hidden by Privacy Mask."
                         : "Add an Apple ID or import a signing certificate to get started.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 6)
            .listRowBackground(Color.clear)

            NavigationLink {
                CertificatesView(container: container)
            } label: {
                Label("Certificates & Identity Vault", systemImage: "checkmark.seal")
            }
        } header: {
            Text("Signing Identity")
        }
    }

    private var quickAccessSection: some View {
        Section {
            NavigationLink {
                DownloadsView(container: container)
            } label: {
                Label("Downloads", systemImage: "arrow.down.circle")
            }
            NavigationLink {
                UpdatesView(container: container)
            } label: {
                Label("Updates", systemImage: "arrow.triangle.2.circlepath")
            }
            NavigationLink {
                SourcesRootView(container: container)
            } label: {
                Label("Sources", systemImage: "antenna.radiowaves.left.and.right")
            }
            NavigationLink {
                SettingsFeatureView(container: container)
            } label: {
                Label("All Settings", systemImage: "slider.horizontal.3")
            }
        } header: {
            Text("Quick Access")
        }
    }

    private var settingsCategoriesSection: some View {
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
            Text("Settings Categories")
        }
    }

    private var moreSection: some View {
        Section {
            NavigationLink {
                LibraryView(container: container)
            } label: {
                Label("Full Library & Signing Tools", systemImage: "square.stack.3d.up")
            }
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
        } header: {
            Text("More")
        }
    }

    private var identitySymbol: String {
        activeAccount == nil && activeCertificate == nil ? "person.crop.circle" : "person.crop.circle.fill"
    }

    private var identityTitle: String {
        if privacyMask { return "Identity hidden" }
        return activeAccount?.appleIDEmail ?? activeCertificate?.name ?? "No active identity"
    }

    private var identitySubtitle: String {
        if activeAccount != nil { return "Apple ID signing" }
        if activeCertificate != nil { return "Certificate signing" }
        return "Set up signing to get started"
    }

    private var identityHeader: some View {
        HStack(spacing: 14) {
            Image(systemName: identitySymbol)
                .font(.system(size: 42, weight: .regular))
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, AppTheme.accent)
                .frame(width: 58, height: 58)
                .background(AppTheme.crystalGradient, in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.24), lineWidth: 1))

            VStack(alignment: .leading, spacing: 4) {
                Text(identityTitle)
                    .font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                Text(identitySubtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { Color.clear.crystalSurface(cornerRadius: 20, tint: AppTheme.accent) }
        .accessibilityElement(children: .combine)
    }
}
