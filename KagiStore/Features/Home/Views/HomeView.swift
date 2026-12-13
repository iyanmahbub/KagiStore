// Copyright (c) KagiStore. All rights reserved.
// HomeView integrates the dashboard's data-backed modules and user-configurable layout.
// swiftlint:disable file_length

import Foundation
import KagiFoundation
import KagiStoreNetwork
import Storage
import SwiftData
import SwiftUI
import UIKit

/// Home dashboard assembled from reorderable and locally persisted modules.
struct HomeView: View { // swiftlint:disable:this type_body_length
    let container: AppContainer

    @Environment(\.modelContext) private var modelContext
    @Environment(\.appReduceMotionEnabled) private var reduceMotion
    @Query(sort: \StoredCertificate.expirationDate) private var certificates: [StoredCertificate]
    @Query(sort: \StoredLibraryApp.addedAt, order: .reverse) private var libraryApps: [StoredLibraryApp]
    @Query(sort: \StoredDiscoverApp.updatedAt, order: .reverse) private var cachedApps: [StoredDiscoverApp]
    @Query(sort: \StoredRepoSource.name) private var sources: [StoredRepoSource]
    @Query(sort: \StoredRepoNews.date, order: .reverse) private var cachedNews: [StoredRepoNews]
    @AppStorage("homeDashboardLayout") private var storedLayout = ""

    @State private var layout = HomeDashboardLayout.default
    @State private var updateSummary = AppUpdateTracker.Summary()
    @State private var storageBreakdown = HomeStorageBreakdown(items: [])
    @State private var showingOnboarding = false
    @State private var showingLayoutEditor = false
    @State private var didOfferOnboarding = false
    @State private var isRefreshingSources = false
    @State private var isCleaningStorage = false
    @State private var statusMessage: String?
    @State private var renewalApp: StoredLibraryApp?
    @State private var isSelfHealing = false
    @State private var isRenewingAll = false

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

    var body: some View {
        ScrollView {
            TabBarScrollMarker()
            VStack(alignment: .leading, spacing: 20) {
                header
                clipboardBanner
                summaryTiles
                renewalBanner
                ForEach(layout.visibleModules) { module in
                    moduleContent(module)
                }
                if let statusMessage {
                    Text(statusMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal)
                }
            }
            .padding(.vertical)
        }
        .tracksTabBarScroll(for: .home)
        .background(AppTheme.backgroundGradient.ignoresSafeArea())
        .navigationTitle("Home")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarBackground(.bar, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingLayoutEditor = true
                } label: {
                    Label("Customize Home", systemImage: "slider.horizontal.3")
                }
                .accessibilityLabel("Customize Home dashboard")
            }
        }
        .task {
            layout = HomeDashboardLayout.decode(Data(base64Encoded: storedLayout))
            await reload()
            await container.scheduleExpiryReminders()
            if !didOfferOnboarding {
                didOfferOnboarding = true
                showingOnboarding = !UserDefaults.standard.bool(forKey: "didCompleteOnboarding")
            }
        }
        .onChange(of: layout) { _, value in
            if let data = value.encoded() { storedLayout = data.base64EncodedString() }
        }
        .onChange(of: libraryApps.count) { _, _ in Task { await reload() } }
        .onChange(of: cachedApps.count) { _, _ in Task { await reload() } }
        .refreshable { await reload() }
        .sheet(isPresented: $showingOnboarding) {
            HomeOnboardingSheet(container: container)
        }
        .sheet(isPresented: $showingLayoutEditor) {
            HomeLayoutEditorSheet(layout: $layout)
        }
        .sheet(item: $renewalApp) { app in
            ProfileRenewalSheet(app: app, container: container)
        }
        .animation(reduceMotion ? nil : .snappy, value: layout.visibleModules)
    }

    private var expiringAppleIDApps: [StoredLibraryApp] {
        libraryApps
            .filter { app in
                app.signedViaAppleID
                    && app.originKind == "signed"
                    && (app.expirationDate ?? .distantFuture).timeIntervalSinceNow <= 24 * 60 * 60
                    && (app.expirationDate ?? .distantPast) > .now
            }
            .sorted { ($0.expirationDate ?? .distantFuture) < ($1.expirationDate ?? .distantFuture) }
    }

    @ViewBuilder
    private var renewalBanner: some View {
        if let app = expiringAppleIDApps.first {
            Button {
                Task { await renewExpiringApps() }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "clock.badge.exclamationmark")
                        .font(.title2)
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Free signing profile expires within 24 hours")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text(expiringAppleIDApps.count == 1
                            ? "Renew All (1-Tap) · \(app.name)"
                            : "\(expiringAppleIDApps.count) apps need renewal · start with \(app.name)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if isRenewingAll {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(14)
                .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .padding(.horizontal)
            }
            .buttonStyle(.plain)
            .disabled(isRenewingAll)
            .accessibilityHint("Renews all eligible expiring apps using configured healthy signing identities.")
        }
    }

    @MainActor
    private func renewExpiringApps() async {
        guard !isRenewingAll else { return }
        isRenewingAll = true
        defer { isRenewingAll = false }
        do {
            try await container.performAutomaticRefresh()
            await reload()
            statusMessage = "Renew All finished. Eligible apps were refreshed with available healthy identities."
        } catch {
            statusMessage = "Renew All could not complete: \(error.localizedDescription)"
        }
    }

    @ViewBuilder
    private func moduleContent(_ module: HomeDashboardModule) -> some View {
        switch module {
        case .certificateHealth:
            certificateHealthSection
        case .expiringSoon:
            expiringSoonSection
        case .pinnedApps:
            HomePinnedAppsSection(container: container, apps: libraryApps)
        case .pendingUpdates:
            pendingUpdatesSection
        case .toolbox:
            HomeToolboxGrid(container: container)
        case .storage:
            HomeStorageSection(
                breakdown: storageBreakdown,
                isCleaning: isCleaningStorage,
                onRefresh: { Task { await measureStorage() } },
                onFreeSpace: { Task { await freeUpSpace() } }
            )
        case .activityTimeline:
            HomeActivityTimelineView(logger: container.logger, downloads: container.downloads)
        }
    }

    private var summaryTiles: some View {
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

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Welcome back")
                .font(.title2.bold())
            Text(healthSummary.headline)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .topTrailing) {
            ThemeAmbientGlow()
                .frame(width: 150, height: 90)
                .offset(x: 12, y: -18)
        }
        .padding(.horizontal)
    }

    private var certificateHealthSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Certificate Health", systemImage: "checkmark.seal")
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 12) {
                    Image(systemName: healthSummary.revokedCount > 0
                          ? "exclamationmark.octagon.fill" : "checkmark.seal.fill")
                        .font(.title2)
                        .foregroundStyle(healthSummary.revokedCount > 0 ? .red : .green)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(healthSummary.revokedCount > 0 ? "Action required" : "Signing status")
                            .font(.subheadline.weight(.semibold))
                        Text(healthSummary.headline)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    NavigationLink {
                        CertificatesView(container: container)
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityLabel("Open certificate health")
                }
                if healthSummary.revokedCount > 0 {
                    Button {
                        Task { await selfHealRevokedApps() }
                    } label: {
                        if isSelfHealing {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("Self-Heal", systemImage: "cross.case.fill")
                                .font(.caption.weight(.semibold))
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isSelfHealing)
                    .accessibilityHint("Re-signs eligible apps using a healthy identity.")
                }
            }
            .padding(12)
            .crystalSurface(cornerRadius: 16, tint: healthSummary.revokedCount > 0 ? .red : .green)
        }
        .padding(.horizontal)
    }

    @MainActor
    private func selfHealRevokedApps() async {
        guard !isSelfHealing else { return }
        isSelfHealing = true
        defer { isSelfHealing = false }
        do {
            try await container.performAutomaticRefresh()
            await reload()
            statusMessage = "Eligible apps were re-signed and certificate health was refreshed."
        } catch {
            statusMessage = "Self-Heal could not complete: \(error.localizedDescription)"
        }
    }

    private var expiringSoonSection: some View {
        let urgent = DashboardHealth.urgentApps(libraryApps, certificates: certificates, asOf: .now)
        return VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Expiring Soon", systemImage: "clock.badge.exclamationmark")
            if urgent.isEmpty {
                EmptyStateRow(
                    title: "No urgent certificate issues",
                    message: "Revoked signed apps and profiles expiring within 48 hours appear here."
                )
            } else {
                VStack(spacing: 0) {
                    ForEach(urgent.prefix(4)) { app in
                        HStack(spacing: 10) {
                            Image(systemName: app.isRevoked
                                  ? "xmark.seal.fill" : "clock.badge.exclamationmark")
                                .foregroundStyle(app.isRevoked ? .red : .orange)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(app.name)
                                    .font(.subheadline.weight(.medium))
                                Text(app.isRevoked ? "Revoked" : app.isExpired ? "Expired" : "Expires within 48 hours")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            if let expirationDate = app.expirationDate {
                                Text(expirationDate, style: .relative)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 9)
                        if app.id != urgent.prefix(4).last?.id {
                            Divider()
                        }
                    }
                }
                .padding(.horizontal, 12)
                .crystalSurface(cornerRadius: 16, tint: .orange)
            }
        }
        .padding(.horizontal)
    }

    private var pendingUpdatesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionHeader(title: "Pending Updates", systemImage: "arrow.down.circle")
                Spacer()
                Button {
                    Task { await refreshAllSources() }
                } label: {
                    if isRefreshingSources {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Refresh All Sources", systemImage: "arrow.clockwise")
                    }
                }
                .font(.caption.weight(.semibold))
                .disabled(isRefreshingSources || sources.isEmpty)
            }
            HStack(spacing: 6) {
                Image(systemName: "clock")
                Text(sourceRefreshLabel)
                Spacer(minLength: 0)
                if !updateSummary.actionable.isEmpty {
                    Button("Update All") { enqueueAllUpdates() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            if updateSummary.actionable.isEmpty {
                EmptyStateRow(
                    title: "Everything is current",
                    message: "Cached source listings are checked offline and skipped versions stay hidden."
                )
            } else {
                VStack(spacing: 0) {
                    ForEach(updateSummary.actionable.prefix(5)) { entry in
                        updateRow(entry)
                        if entry.id != updateSummary.actionable.prefix(5).last?.id { Divider() }
                    }
                }
                .padding(.horizontal, 12)
                .crystalSurface(cornerRadius: 16, tint: .purple)
            }
            Text("Downloads leave the current signed Library record and signing identity unchanged.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal)
    }

    private var sourceRefreshLabel: String {
        guard let latest = sources.map(\.lastRefreshedAt).filter({ $0 > .distantPast }).max() else {
            return "Sources have not been refreshed yet"
        }
        let minutes = max(0, Int(Date.now.timeIntervalSince(latest) / 60))
        return minutes == 0 ? "Sources updated now" : "Sources updated \(minutes)m ago"
    }

    private func updateRow(_ entry: AppUpdateTracker.Entry) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.installed.name)
                    .font(.subheadline.weight(.medium))
                Text("\(entry.installed.version) → \(entry.available?.version ?? "—")")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                if let sourceName = entry.sourceName {
                    Text(sourceName).font(.caption2).foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 4)
            Button("Update") { enqueueUpdate(entry) }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(entry.available?.downloadURL == nil)
                .contextMenu {
                    Button("Skip This Version", systemImage: "forward.end") {
                        AppUpdateTracker().skipVersion(
                            entry.available?.version ?? "",
                            for: entry.installed.id
                        )
                        refreshUpdateSummary()
                    }
                }
        }
        .padding(.vertical, 9)
    }

    private func clipboardDetail(for payload: ClipboardWatcher.Payload) -> String {
        switch payload {
        case .repositoryFeed(let url): url.absoluteString
        case .ipaArchive(let url), .appStoreListing(let url): url.absoluteString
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
        case .appStoreListing(let url):
            UIApplication.shared.open(url)
        case .pairingFile(let data):
            Task { _ = try? await container.pairingFileStore.importFile(data) }
        }
        container.clipboardWatcher.dismiss()
    }

    @MainActor
    private func reload() async {
        refreshUpdateSummary()
        await measureStorage()
    }

    @MainActor
    private func refreshUpdateSummary() {
        updateSummary = AppUpdateTracker().summary(
            installed: libraryApps,
            catalog: cachedApps,
            sources: sources
        )
    }

    @MainActor
    private func enqueueUpdate(_ entry: AppUpdateTracker.Entry) {
        guard let package = entry.available, let url = package.downloadURL else { return }
        container.downloads.enqueue(name: entry.installed.name, from: url)
    }

    @MainActor
    private func enqueueAllUpdates() {
        for package in AppUpdateTracker().updatesToEnqueue(from: updateSummary) {
            guard let url = package.downloadURL else { continue }
            container.downloads.enqueue(name: package.name, from: url)
        }
    }

    @MainActor
    private func refreshAllSources() async {
        guard !isRefreshingSources, !sources.isEmpty else { return }
        isRefreshingSources = true
        statusMessage = nil
        defer { isRefreshingSources = false }
        await container.logger.record(.sourceRefreshStarted)
        let keys = await savedFeedKeys()
        let outcome = await SourceRefreshCoordinator().refresh(
            sources: sources,
            cachedApps: cachedApps,
            cachedNews: cachedNews,
            context: modelContext,
            feedKeys: keys
        )
        await container.logger.record(outcome.failures.isEmpty ? .sourceRefreshCompleted : .sourceRefreshFailed)
        statusMessage = outcome.message ?? "Refreshed \(outcome.refreshed) sources."
        refreshUpdateSummary()
    }

    @MainActor
    private func savedFeedKeys() async -> [UUID: Data] {
        var keys: [UUID: Data] = [:]
        for source in sources {
            if let key = try? await container.vault.data(for: SourceFeedKeychainKey.key(for: source.id)) {
                keys[source.id] = key
            }
        }
        return keys
    }

    @MainActor
    private func measureStorage() async {
        let directories: [HomeStorageCategory: URL] = [
            .signedArchives: container.signedArchivesDirectory,
            .downloadedArchives: container.importedArchivesDirectory,
            .sandboxContainers: container.virtualSandboxDirectory
        ]
        var measuredDirectories = directories
        if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            measuredDirectories[.temporaryCaches] = caches
        }
        storageBreakdown = await Task.detached(priority: .utility) {
            HomeStorageBreakdown.measure(directories: measuredDirectories)
        }.value
    }

    @MainActor
    private func freeUpSpace() async {
        guard !isCleaningStorage else { return }
        isCleaningStorage = true
        await container.logger.record(.storageCleanupStarted)
        defer { isCleaningStorage = false }
        let protectedFiles = Set(container.downloads.downloads.compactMap { download -> URL? in
            guard download.status == .queued || download.status == .downloading else { return nil }
            return download.localURL
        })
        do {
            try await Task.detached(priority: .utility) {
                try StorageCleaner.clearCache(protecting: protectedFiles)
            }.value
            await container.logger.record(.storageCleanupCompleted)
            statusMessage = "Temporary caches were cleared. Active downloads were protected."
        } catch {
            await container.logger.record(.storageCleanupFailed)
            statusMessage = error.localizedDescription
        }
        await measureStorage()
    }
}
