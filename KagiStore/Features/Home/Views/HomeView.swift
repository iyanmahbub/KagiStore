// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreNetwork
import Storage
import SwiftData
import SwiftUI

/// Home domain entry point: the dashboard that summarizes library health, updates, and quick actions.
public enum HomeFeature {
    /// Cards rendered on the dashboard, in display order.
    public enum Card: String, CaseIterable, Identifiable {
        case certificateHealth, pendingUpdates, recentImports, storage

        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .certificateHealth: "Certificate Health"
            case .pendingUpdates: "Updates"
            case .recentImports: "Recent Imports"
            case .storage: "Storage"
            }
        }
        public var symbol: String {
            switch self {
            case .certificateHealth: "checkmark.seal"
            case .pendingUpdates: "arrow.triangle.2.circlepath"
            case .recentImports: "square.and.arrow.down"
            case .storage: "internaldrive"
            }
        }
    }
}

/// At-a-glance dashboard for signing health, updates, and recent activity.
struct HomeView: View {
    let container: AppContainer

    @Query(sort: \StoredCertificate.expirationDate) private var certificates: [StoredCertificate]
    @Query(sort: \StoredLibraryApp.addedAt, order: .reverse) private var libraryApps: [StoredLibraryApp]
    @Query(sort: \StoredDiscoverApp.updatedAt, order: .reverse) private var cachedApps: [StoredDiscoverApp]
    @Query(sort: \StoredRepoSource.name) private var sources: [StoredRepoSource]
    @State private var updateSummary = AppUpdateTracker.Summary()
    @State private var storageMetrics = StorageMetrics(cachedFileCount: 0, cacheBytes: 0)
    @State private var showingOnboarding = false
    @State private var didOfferOnboarding = false

    private var healthSummary: DashboardHealth {
        DashboardHealth(certificates: certificates.map { certificate in
            .init(
                id: certificate.id,
                name: certificate.name,
                expirationDate: certificate.expirationDate,
                status: certificate.ocspStatusRaw,
                isAppleIDManaged: certificate.isAppleIDGenerated
            )
        })
    }

    private var recentApps: [StoredLibraryApp] { Array(libraryApps.prefix(4)) }

    var body: some View {
        ScrollView {
            TabBarScrollMarker()
            VStack(alignment: .leading, spacing: 20) {
                header
                clipboardBanner
                HStack(spacing: 12) {
                    StatTile(
                        title: "Signed",
                        value: "\(libraryApps.filter { $0.originKind == "signed" }.count)",
                        symbol: "signature",
                        tint: .blue
                    )
                    StatTile(
                        title: "Expiring",
                        value: "\(healthSummary.expiringSoonCount)",
                        symbol: "clock.badge.exclamationmark",
                        tint: .orange
                    )
                    StatTile(
                        title: "Updates",
                        value: "\(updateSummary.badgeCount)",
                        symbol: "arrow.down.circle",
                        tint: .purple
                    )
                }
                .padding(.horizontal)

                HomeCommandCenterSection(container: container)

                if healthSummary.expiringSoonCount > 0 || healthSummary.revokedCount > 0 {
                    CertificateHealthBanner(summary: healthSummary)
                        .padding(.horizontal)
                }

                recentImportsSection
                updateSection
                storageSection
            }
            .padding(.vertical)
        }
        .tracksTabBarScroll(for: .home)
        .background(AppTheme.backgroundGradient.ignoresSafeArea())
        .navigationTitle("Home")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarBackground(.bar, for: .navigationBar)
        .task {
            await reload()
            if !didOfferOnboarding {
                didOfferOnboarding = true
                showingOnboarding = UserDefaults.standard.bool(forKey: "didCompleteOnboarding") == false
            }
        }
        .onChange(of: libraryApps.count) { _, _ in Task { await reload() } }
        .refreshable { await reload() }
        .sheet(isPresented: $showingOnboarding) {
            HomeOnboardingSheet(container: container)
        }
    }

    @ViewBuilder
    private var clipboardBanner: some View {
        if let suggestion = container.clipboardWatcher.suggestion {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: suggestion.payload.symbol)
                    .font(.title3)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 6) {
                    Text(suggestion.payload.title)
                        .font(.subheadline.weight(.semibold))
                    Text(clipboardDetail(for: suggestion.payload))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    HStack(spacing: 8) {
                        Button("Use") { accept(suggestion) }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        Button("Dismiss") { container.clipboardWatcher.dismiss() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .crystalSurface(cornerRadius: 14, tint: AppTheme.accent)
            .padding(.horizontal)
        }
    }

    private func clipboardDetail(for payload: ClipboardWatcher.Payload) -> String {
        switch payload {
        case .repositoryFeed(let url): url.absoluteString
        case .ipaArchive(let url): url.absoluteString
        case .pairingFile: "Pairing record copied from another app."
        }
    }

    private func accept(_ suggestion: ClipboardWatcher.Suggestion) {
        switch suggestion.payload {
        case .repositoryFeed(let url):
            let context = container.persistence.container.mainContext
            context.insert(StoredRepoSource(name: url.host ?? url.lastPathComponent, url: url))
            try? context.save()
        case .ipaArchive(let url):
            container.downloads.enqueue(name: url.deletingPathExtension().lastPathComponent, from: url)
        case .pairingFile(let data):
            Task {
                _ = try? await container.pairingFileStore.importFile(data)
            }
        }
        container.clipboardWatcher.dismiss()
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Welcome back")
                .font(.title2.bold())
            Text(healthSummary.headline)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
    }

    private var recentImportsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Recent Imports", systemImage: "clock.arrow.circlepath")
            if recentApps.isEmpty {
                EmptyStateRow(
                    title: "Nothing imported yet",
                    message: "Open Discover to add your first repository, or import an IPA from Files."
                )
            } else {
                ForEach(recentApps) { app in
                    NavigationLink {
                        AppDetailView(
                            listing: GroupedAppListing(
                                bundleIdentifier: app.bundleIdentifier,
                                apps: [AppPackage(
                                    id: app.id,
                                    name: app.name,
                                    bundleIdentifier: app.bundleIdentifier,
                                    version: app.version,
                                    downloadURL: app.archiveURL,
                                    sourceID: app.sourceID
                                )]
                            ),
                            container: container,
                            manager: container.downloads
                        )
                    } label: {
                        RecentImportRow(app: app)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal)
    }

    private var updateSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Available Updates", systemImage: "arrow.triangle.2.circlepath")
            if updateSummary.badgeCount == 0 {
                EmptyStateRow(title: "Everything is current",
                              message: "Installed apps match the newest versions in your sources.")
            } else {
                ForEach(updateSummary.actionable.prefix(4)) { entry in
                    UpdateRow(entry: entry) {
                        if let url = entry.available?.downloadURL {
                            container.downloads.enqueue(name: entry.installed.name, from: url)
                        }
                    }
                }
            }
        }
        .padding(.horizontal)
    }

    private var storageSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Storage", systemImage: "internaldrive")
            HStack {
                VStack(alignment: .leading) {
                    Text("Temporary cache")
                        .font(.subheadline)
                    Text(ByteCountFormatter.string(fromByteCount: storageMetrics.cacheBytes, countStyle: .file))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Clear") {
                    try? StorageCleaner.clearCache()
                    storageMetrics = (try? StorageCleaner.metrics()) ?? storageMetrics
                }
                .buttonStyle(.bordered)
                .disabled(storageMetrics.cachedFileCount == 0)
            }
        }
        .padding(.horizontal)
    }

    private func reload() async {
        storageMetrics = (try? StorageCleaner.metrics()) ?? StorageMetrics(cachedFileCount: 0, cacheBytes: 0)
        updateSummary = AppUpdateTracker().summary(
            installed: libraryApps,
            catalog: cachedApps,
            sources: sources
        )
    }
}
