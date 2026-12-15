// Copyright (c) KagiStore. All rights reserved.
// HomeView composes the signing studio canvas from local signing and library data.
// swiftlint:disable file_length

import Foundation
import KagiFoundation
import KagiStoreNetwork
import Signing
import Storage
import SwiftData
import SwiftUI
import UIKit

/// Home dashboard assembled from reorderable and locally persisted modules.
struct HomeView: View { // swiftlint:disable:this type_body_length
    let container: AppContainer

    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var colorScheme
    @Query(sort: \StoredCertificate.expirationDate) private var certificates: [StoredCertificate]
    @Query(sort: \StoredAppleIDAccount.updatedAt, order: .reverse) private var appleIDAccounts: [StoredAppleIDAccount]
    @Query(sort: \StoredLibraryApp.addedAt, order: .reverse) private var libraryApps: [StoredLibraryApp]
    @AppStorage("activeCertificateIdentityID") private var activeCertificateIdentityID = ""
    @AppStorage("activeVaultIdentityID") private var activeVaultIdentityID = ""
    @Query(sort: \StoredDiscoverApp.updatedAt, order: .reverse) private var cachedApps: [StoredDiscoverApp]
    @Query(sort: \StoredRepoSource.name) private var sources: [StoredRepoSource]
    @Query(sort: \StoredRepoNews.date, order: .reverse) private var cachedNews: [StoredRepoNews]

    @State private var directArchiveURL = ""
    @FocusState private var directURLFocused: Bool
    @State private var updateSummary = AppUpdateTracker.Summary()
    @State private var storageBreakdown = HomeStorageBreakdown(items: [])
    @State private var showingOnboarding = false
    @State private var didOfferOnboarding = false
    @State private var isRefreshingSources = false
    @State private var isCleaningStorage = false
    @State private var networkMonitor = CellularDownloadMonitor()
    @State private var hasCheckedNetwork = false
    @State private var anisetteCooldownRemaining: TimeInterval = 0
    @State private var statusMessage: String?
    @State private var renewalApp: StoredLibraryApp?
    @State private var showingHomeFiles = false
    @State private var pendingArchiveURL: URL?
    @State private var isSelfHealing = false
    @State private var isRenewingAll = false
    @State private var hidesRootAvatarForUtility = false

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

    private var activeCertificate: StoredCertificate? {
        if let id = UUID(uuidString: activeCertificateIdentityID),
           let selected = certificates.first(where: { $0.id == id }) { return selected }
        if activeVaultIdentityID.hasPrefix("certificate:"),
           let id = UUID(uuidString: String(activeVaultIdentityID.dropFirst("certificate:".count))),
           let selected = certificates.first(where: { $0.id == id }) { return selected }
        return certificates.first(where: {
            $0.ocspStatusRaw == "valid" && ($0.expirationDate ?? .distantFuture) > .now
        }) ?? certificates.first
    }

    private var activeAppleIDAccount: StoredAppleIDAccount? {
        if activeVaultIdentityID.hasPrefix("apple-id:") {
            let id = String(activeVaultIdentityID.dropFirst("apple-id:".count))
            if let selected = appleIDAccounts.first(where: { $0.id.uuidString == id }) { return selected }
        }
        return appleIDAccounts.first
    }

    private var timeOfDayGreeting: String {
        switch Calendar.current.component(.hour, from: .now) {
        case 5..<12: "Good morning"
        case 12..<17: "Good afternoon"
        default: "Good evening"
        }
    }

    var body: some View {
        ScrollView {
            TabBarScrollMarker()
            VStack(alignment: .leading, spacing: 18) {
                header
                connectionBanners
                activeIdentityHero
                deviceOverview
                HomeImportPanel(
                    urlText: $directArchiveURL,
                    urlFocused: $directURLFocused,
                    onImportFile: { container.tabs.requestLibraryImport() },
                    onImportURL: importArchiveFromURL,
                    onQuickSign: { container.tabs.studioPresented = true },
                    onWiFiTransfer: { showingHomeFiles = true },
                    onDropArchive: { url in
                        container.tabs.requestSandboxImport(url)
                        container.tabs.select(.discover)
                    }
                )
                renewalBanner
                expiringSoonSection
                HomePinnedAppsSection(container: container, apps: libraryApps)
                pendingUpdatesSection
                HomeCommandCenterSection(container: container, hidesRootAvatarForUtility: $hidesRootAvatarForUtility)
                HomeActivityTimelineView(
                    logger: container.logger,
                    downloads: container.downloads,
                    diagnostics: container.diagnostics
                )
                clipboardBanner
                if let statusMessage {
                    Text(statusMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal)
                }
            }
            .padding(.vertical, 12)
        }
        .tracksTabBarScroll(for: .home)
        .background(homeBackground)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarBackground(.bar, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                HStack(spacing: 8) {
                    Image("LaunchMark")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 25, height: 25)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    Text("KagiStore")
                        .font(.headline.weight(.semibold))
                        .fixedSize(horizontal: true, vertical: false)
                }
                .accessibilityElement(children: .combine)
            }
            if !hidesRootAvatarForUtility,
               container.tabs.selection != .games,
               container.tabs.selection != .downloads {
                ToolbarItem(placement: .topBarTrailing) {
                    ProfileAvatarButton {
                        container.tabs.settingsPresented = true
                    }
                }
            }
        }
        .task {
            networkMonitor.start()
            await reload()
            await container.scheduleExpiryReminders()
            if !didOfferOnboarding {
                didOfferOnboarding = true
                showingOnboarding = !UserDefaults.standard.bool(forKey: "didCompleteOnboarding")
            }
        }
        .onChange(of: libraryApps.count) { _, _ in Task { await reload() } }
        .onChange(of: cachedApps.count) { _, _ in Task { await reload() } }
        .onChange(of: networkMonitor.hasResolvedPath) { _, resolved in hasCheckedNetwork = resolved }
        .task(id: activeAppleIDAccount?.anisetteServerURL.absoluteString) {
            await refreshAnisetteCooldownPeriodically()
        }
        .refreshable { await reload() }
        .sheet(isPresented: $showingOnboarding) {
            HomeOnboardingSheet(container: container)
        }
        .sheet(item: $renewalApp) { app in
            ProfileRenewalSheet(app: app, container: container)
        }
        .sheet(isPresented: $showingHomeFiles) {
            NavigationStack {
                FilesView(container: container)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showingHomeFiles = false }
                        }
                    }
            }
        }
        .confirmationDialog("Review IPA download", isPresented: Binding(
            get: { pendingArchiveURL != nil },
            set: { if !$0 { pendingArchiveURL = nil } }
        )) {
            Button("Download", action: confirmArchiveDownload)
            Button("Cancel", role: .cancel) { pendingArchiveURL = nil }
        } message: {
            Text(pendingArchiveURL?.host ?? "This HTTPS link will be added to Downloads.")
        }
    }

    private var homeBackground: some View {
        AppTheme.canvasBackground
            .ignoresSafeArea()
            .overlay {
                if colorScheme == .dark {
                    Canvas { context, size in
                        var grid = Path()
                        for x in stride(from: CGFloat.zero, through: size.width, by: 28) {
                            grid.move(to: CGPoint(x: x, y: 0))
                            grid.addLine(to: CGPoint(x: x, y: size.height))
                        }
                        for y in stride(from: CGFloat.zero, through: size.height, by: 28) {
                            grid.move(to: CGPoint(x: 0, y: y))
                            grid.addLine(to: CGPoint(x: size.width, y: y))
                        }
                        context.stroke(grid, with: .color(.white.opacity(0.035)), lineWidth: 0.5)
                    }
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                }
            }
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
    private func refreshAnisetteCooldownPeriodically() async {
        while !Task.isCancelled {
            await refreshAnisetteCooldown()
            try? await Task.sleep(for: .seconds(15))
        }
    }

    @MainActor
    private func refreshAnisetteCooldown() async {
        guard let serverURL = activeAppleIDAccount?.anisetteServerURL else {
            anisetteCooldownRemaining = 0
            return
        }
        anisetteCooldownRemaining = await AnisetteServerCircuitBreaker.shared.cooldownRemaining(for: serverURL)
    }

    @MainActor
    private func importArchiveFromURL() {
        let value = directArchiveURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: value), url.scheme?.lowercased() == "https", url.host != nil else {
            statusMessage = "Enter a valid HTTPS archive URL."
            return
        }
        pendingArchiveURL = url
        directURLFocused = false
    }

    @MainActor
    private func confirmArchiveDownload() {
        guard let url = pendingArchiveURL else { return }
        container.downloads.enqueue(name: url.deletingPathExtension().lastPathComponent, from: url)
        pendingArchiveURL = nil
        directArchiveURL = ""
        statusMessage = "Archive download added to Downloads."
    }

    @MainActor
    private func renewExpiringApps() async {
        guard !isRenewingAll else { return }
        isRenewingAll = true
        defer { isRenewingAll = false }
        do {
            _ = try await container.performAutomaticRefresh()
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
            HomeActivityTimelineView(
                logger: container.logger,
                downloads: container.downloads,
                diagnostics: container.diagnostics
            )
        }
    }

    private var activeIdentityHero: some View {
        let selectedAccount = activeVaultIdentityID.hasPrefix("apple-id:") ? activeAppleIDAccount : nil
        let certificate = selectedAccount == nil ? activeCertificate : nil
        return HomeActiveIdentityCard(
            certificate: certificate,
            account: selectedAccount ?? (certificate == nil ? activeAppleIDAccount : nil),
            container: container,
            certificateStatus: certificate?.ocspStatusRaw,
            serviceAccount: activeAppleIDAccount,
            onChange: { container.tabs.select(.certificates) }
        )
    }

    private var deviceOverview: some View {
        HomeOverviewCard(
            certificateCount: certificates.count,
            sourceCount: sources.count,
            appCount: libraryApps.count
        )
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
            .homeHairlineSurface(cornerRadius: 14)
            .padding(.horizontal)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("SIGNING STUDIO")
                .font(.caption.weight(.heavy))
                .tracking(2.2)
                .foregroundStyle(AppTheme.accent)
            Text("\(timeOfDayGreeting)")
                .font(.system(size: 32, weight: .bold, design: .rounded))
                .tracking(-0.7)
                .accessibilityAddTraits(.isHeader)
            Text("Everything you need to sign, in one place.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .topTrailing) {
            ThemeAmbientGlow()
                .frame(width: 170, height: 100)
                .offset(x: 12, y: -18)
        }
        .padding(.horizontal)
    }

    @ViewBuilder
    private var connectionBanners: some View {
        if (hasCheckedNetwork && !networkMonitor.isConnected) || anisetteCooldownRemaining > 0 {
            VStack(spacing: 8) {
                if hasCheckedNetwork && !networkMonitor.isConnected {
                    HomeStatusBanner(
                        title: "Offline Catalog",
                        detail: "Cached apps stay available while you reconnect.",
                        symbol: "wifi.slash",
                        tint: .orange
                    )
                }
                if anisetteCooldownRemaining > 0 {
                    HomeStatusBanner(
                        title: "Apple sign-in service cooldown",
                        detail: "A recent 503, authentication failure, or timeout triggered a cooldown. "
                            + "Retry in \(max(1, Int(ceil(anisetteCooldownRemaining / 60)))) min.",
                        symbol: "clock.badge.exclamationmark",
                        tint: .orange
                    )
                }
            }
        }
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
            _ = try await container.performAutomaticRefresh()
            await reload()
            statusMessage = "Eligible apps were re-signed and certificate health was refreshed."
        } catch {
            statusMessage = "Self-Heal could not complete: \(error.localizedDescription)"
        }
    }

    private var expiringSoonSection: some View {
        let urgent = DashboardHealth.urgentApps(libraryApps, certificates: certificates, asOf: .now)
        return Group {
            if !urgent.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        SectionHeader(title: "Expiring Soon", systemImage: "clock.badge.exclamationmark")
                        Spacer()
                        Button("Renew All") { Task { await renewExpiringApps() } }
                            .font(.caption.weight(.semibold)).disabled(isRenewingAll)
                    }
                    VStack(spacing: 0) {
                        ForEach(urgent.prefix(4)) { app in
                            HStack(spacing: 10) {
                                Image(systemName: app.isRevoked ? "xmark.seal.fill" : "clock.badge.exclamationmark")
                                    .foregroundStyle(app.isRevoked ? .red : .orange)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(app.name).font(.subheadline.weight(.medium))
                                    Text(app.isRevoked
                                         ? "Revoked" : app.isExpired ? "Expired" : "Expires within 3 days")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 4)
                                if let expirationDate = app.expirationDate {
                                    Text(expirationDate, style: .relative).font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 9)
                            if app.id != urgent.prefix(4).last?.id { Divider() }
                        }
                    }
                    .padding(.horizontal, 12).crystalSurface(cornerRadius: 16, tint: .orange)
                }
                .padding(.horizontal)
            }
        }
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
        case .pendingWebURL: "A web link may be on your clipboard. Tap Use to read it."
        case .repositoryFeed(let url): url.absoluteString
        case .ipaArchive(let url), .appStoreListing(let url): url.absoluteString
        }
    }

    private func accept(_ suggestion: ClipboardWatcher.Suggestion) {
        guard let payload = container.clipboardWatcher.readSuggestedURL(for: suggestion) else {
            container.clipboardWatcher.dismiss()
            return
        }
        switch payload {
        case .pendingWebURL:
            break
        case .repositoryFeed(let url):
            let context = container.persistence.container.mainContext
            context.insert(StoredRepoSource(name: url.host ?? url.lastPathComponent, url: url))
            try? context.save()
        case .ipaArchive(let url):
            container.downloads.enqueue(name: url.deletingPathExtension().lastPathComponent, from: url)
        case .appStoreListing(let url):
            UIApplication.shared.open(url)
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
