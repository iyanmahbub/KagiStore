// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Signing
import Storage
import SwiftData
import SwiftUI

/// Update-center controls and policy options.
public enum UpdatesFeature {
    public enum PolicyAction: String, Identifiable {
        case skipVersion, hold, ignore, clear

        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .skipVersion: "Skip this version"
            case .hold: "Hold updates"
            case .ignore: "Ignore in Updates"
            case .clear: "Clear policy"
            }
        }
        public var symbol: String {
            switch self {
            case .skipVersion: "arrow.uturn.forward"
            case .hold: "pause.circle"
            case .ignore: "eye.slash"
            case .clear: "arrow.counterclockwise"
            }
        }
    }
}

/// Update center backed by cached source catalogs, local policy, and verified self-update.
struct UpdatesView: View { // swiftlint:disable:this type_body_length
    let container: AppContainer

    @Query(sort: \StoredLibraryApp.addedAt, order: .reverse) private var libraryApps: [StoredLibraryApp]
    @Query(sort: \StoredDiscoverApp.updatedAt, order: .reverse) private var cachedApps: [StoredDiscoverApp]
    @Query(sort: \StoredRepoSource.name) private var sources: [StoredRepoSource]
    @Query(sort: \StoredRepoNews.date, order: .reverse) private var cachedNews: [StoredRepoNews]
    @Environment(\.modelContext) private var modelContext
    @AppStorage("updates.header.collapsed") private var isHeaderCollapsed = false
    @AppStorage("wifiOnlyDownloads") private var wifiOnlyDownloads = false
    @State private var summary = AppUpdateTracker.Summary()
    @State private var showingHidden = false
    @State private var statusMessage: String?
    @State private var isRefreshing = false
    @State private var isQueueing = false
    @State private var lastCheckedAt: Date?
    @State private var requiresNetworkConfirmation = false
    @State private var rollbackRecords: [UpdateRollbackStore.BackupRecord] = []
    @State private var cellularMonitor = CellularDownloadMonitor()
    @State private var githubTokens: [GitHubTokenDescriptor] = []
    @State private var githubTokenOverrides: [UUID: UUID] = [:]
    @Environment(\.appReduceMotionEnabled) private var reduceMotion

    private var tracker: AppUpdateTracker { AppUpdateTracker() }
    private let rollbackStore = UpdateRollbackStore()

    private var visibleEntries: [AppUpdateTracker.Entry] {
        showingHidden ? summary.entries : summary.actionable
    }

    var body: some View {
        List {
            Section {
                headerContent
            } header: {
                HStack {
                    KagiTabSectionHeading("Update status")
                    Spacer()
                    Button {
                        withAnimation(reduceMotion ? nil : .snappy) {
                            isHeaderCollapsed.toggle()
                        }
                    } label: {
                        Image(systemName: isHeaderCollapsed ? "chevron.down" : "chevron.up")
                            .accessibilityLabel(isHeaderCollapsed ? "Expand update status" : "Collapse update status")
                    }
                    .buttonStyle(.plain)
                }
            }

            SelfUpdateSection()

            if !summary.actionable.isEmpty {
                Section {
                    Button {
                        if wifiOnlyDownloads && !cellularMonitor.isUsingWiFi {
                            statusMessage = "Wi-Fi Only is enabled. Updates will be queued when Wi-Fi is available."
                        } else if cellularMonitor.isUsingCellular {
                            requiresNetworkConfirmation = true
                        } else {
                            updateAll()
                        }
                    } label: {
                        Label("Update All · \(summary.actionable.count)", systemImage: "arrow.down.circle.fill")
                            .font(.headline)
                    }
                    .disabled(isRefreshing || isQueueing)
                } footer: {
                    Text("Available local app archives are backed up before downloads are queued.")
                }
            }

            Section {
                Toggle("Wi-Fi only downloads", isOn: $wifiOnlyDownloads)
                Text("Automatic and queued app downloads wait for Wi-Fi when this is enabled.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Show held, skipped, and ignored apps", isOn: $showingHidden)
                NavigationLink {
                    rollbackList
                } label: {
                    Label("Rollback backups (\(rollbackRecords.count))", systemImage: "arrow.uturn.backward.circle")
                }
            } header: {
                Text("Download policy")
            }

            if visibleEntries.isEmpty {
                Section {
                    ContentUnavailableView(
                        "No updates",
                        systemImage: "checkmark.seal",
                        description: Text("Refresh your sources to check for new releases.")
                    )
                }
            } else {
                ForEach(visibleEntries) { entry in
                    Section {
                        UpdateDetailRow(entry: entry)
                        Text(policySummary(for: entry))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        policyMenu(for: entry)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background { AppTheme.canvasBackground.ignoresSafeArea() }
        .navigationTitle("Updates")
        .task {
            cellularMonitor.start()
            reload()
            await loadGitHubTokenPreferences()
            await loadRollbackRecords()
        }
        .onChange(of: libraryApps.map { "\($0.id):\($0.version):\($0.pendingUpdateVersion ?? "")" }) { _, _ in
            reload()
        }
        .onChange(of: cachedApps.map { "\($0.id):\($0.version):\($0.updatedAt.timeIntervalSinceReferenceDate)" }) { _, _ in
            reload()
        }
        .onChange(of: sources.map(\.id)) { _, _ in reload() }
        .refreshable { await refresh() }
        .confirmationDialog(
            "Download updates using the current network?",
            isPresented: $requiresNetworkConfirmation,
            titleVisibility: .visible
        ) {
            Button("Queue Updates") { updateAll() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Large downloads may use mobile data on the current cellular network.")
        }
        .alert("Updates", isPresented: Binding(
            get: { statusMessage != nil },
            set: { if !$0 { statusMessage = nil } }
        )) {
            Button("OK", role: .cancel) { statusMessage = nil }
        } message: {
            Text(statusMessage ?? "")
        }
    }

    @ViewBuilder
    private var headerContent: some View {
        if !isHeaderCollapsed {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Image(systemName: summary.badgeCount == 0
                          ? "checkmark.circle" : "arrow.down.circle.fill")
                        .font(.largeTitle)
                        .foregroundStyle(summary.badgeCount == 0 ? .green : .accentColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(summary.badgeCount == 0
                             ? "Up to date"
                             : "\(summary.badgeCount) update\(summary.badgeCount == 1 ? "" : "s") available")
                            .font(.headline)
                        Text("\(libraryApps.count) installed · \(cachedApps.count) catalog entries · "
                             + "\(sources.count) sources")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                HStack {
                    Label(checkStatusText,
                          systemImage: isRefreshing ? "arrow.triangle.2.circlepath" : "clock")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        Task { await refresh() }
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .disabled(isRefreshing)
                }
            }
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private func policyMenu(for entry: AppUpdateTracker.Entry) -> some View {
        Menu {
            if let available = entry.available {
                Button {
                    tracker.skipVersion(available.updateIdentity, for: entry.installed.id)
                    reload()
                } label: {
                    Label("Skip This Version · \(available.updateIdentity)", systemImage: "arrow.uturn.forward")
                }
            }
            Button {
                toggleHeldUpdates(for: entry)
            } label: {
                Label(entry.policy.isHeld ? "Resume updates" : "Hold updates",
                      systemImage: "pause.circle")
            }
            Button {
                toggleIgnoredUpdates(for: entry)
            } label: {
                Label(entry.policy.isIgnored ? "Show in Updates" : "Ignore in Updates",
                      systemImage: "eye.slash")
            }
            Button {
                tracker.setBetaTrackEnabled(!entry.policy.includesBetaVersions, for: entry.installed.id)
                reload()
            } label: {
                Label(entry.policy.includesBetaVersions ? "Use stable releases only" : "Include beta releases",
                      systemImage: entry.policy.includesBetaVersions ? "seal" : "testtube.2")
            }
            let matchingSources = matchingSourceOptions(for: entry)
            if !matchingSources.isEmpty {
                Menu("Preferred sources") {
                    ForEach(matchingSources, id: \.id) { source in
                        Button {
                            togglePinnedSource(source.id, for: entry)
                        } label: {
                            Label(source.name, systemImage: entry.policy.pinnedSourceIDs.contains(source.id)
                                  ? "checkmark.circle.fill" : "circle")
                        }
                    }
                    if !entry.policy.pinnedSourceIDs.isEmpty {
                        Button("Use automatic source selection") {
                            tracker.setPinnedSources([], for: entry.installed.id)
                            reload()
                        }
                    }
                }
            }
            if isGitHubEntry(entry) {
                Menu("GitHub API token") {
                    Button {
                        Task { await setGitHubTokenOverride(nil, for: entry.installed.id) }
                    } label: {
                        Label("Use default token", systemImage: githubTokenOverrides[entry.installed.id] == nil
                              ? "checkmark.circle.fill" : "circle")
                    }
                    ForEach(githubTokens) { token in
                        Button {
                            Task { await setGitHubTokenOverride(token.id, for: entry.installed.id) }
                        } label: {
                            Label(token.name, systemImage: githubTokenOverrides[entry.installed.id] == token.id
                                  ? "checkmark.circle.fill" : "circle")
                        }
                    }
                }
            }
            Button(role: .destructive) {
                clearUpdatePolicy(for: entry)
            } label: {
                Label("Clear policy", systemImage: "arrow.counterclockwise")
            }
        } label: {
            Label("Update preferences", systemImage: "slider.horizontal.3")
                .font(.caption)
        }
    }

    private func policySummary(for entry: AppUpdateTracker.Entry) -> String {
        let pinnedNames = sources.filter { entry.policy.pinnedSourceIDs.contains($0.id) }.map(\.name).sorted()
        let source = pinnedNames.isEmpty ? "Pin source: Auto" : "Pin source: \(pinnedNames.joined(separator: ", "))"
        let ignoredVersion = entry.policy.skippedVersion.map { "Ignore version: \($0)" } ?? "Ignore version: None"
        let track = entry.policy.includesBetaVersions ? "Beta track: Included" : "Beta track: Stable only"
        return "\(source) · \(ignoredVersion) · \(track)"
    }

    private func toggleHeldUpdates(for entry: AppUpdateTracker.Entry) {
        tracker.setHeld(!entry.policy.isHeld, for: entry.installed.id)
        reload()
    }

    private func toggleIgnoredUpdates(for entry: AppUpdateTracker.Entry) {
        tracker.setIgnored(!entry.policy.isIgnored, for: entry.installed.id)
        reload()
    }

    private func clearUpdatePolicy(for entry: AppUpdateTracker.Entry) {
        tracker.clearPolicy(for: entry.installed.id)
        reload()
    }

    private func togglePinnedSource(_ sourceID: UUID, for entry: AppUpdateTracker.Entry) {
        var pinned = entry.policy.pinnedSourceIDs
        if pinned.contains(sourceID) {
            pinned.remove(sourceID)
        } else {
            pinned.insert(sourceID)
        }
        tracker.setPinnedSources(pinned, for: entry.installed.id)
        reload()
    }

    private func matchingSourceOptions(for entry: AppUpdateTracker.Entry) -> [StoredRepoSource] {
        let bundleID = AppUpdateTracker.baseBundleIdentifier(for: entry.installed).lowercased()
        let sourceIDs = Set(cachedApps.filter {
            $0.bundleIdentifier.lowercased() == bundleID
        }.map(\.sourceID))
        return sources.filter { sourceIDs.contains($0.id) }.sorted { $0.name < $1.name }
    }

    private var rollbackList: some View {
        List {
            if rollbackRecords.isEmpty {
                ContentUnavailableView(
                    "No rollback archives",
                    systemImage: "archivebox",
                    description: Text("A local archive backup is saved when one is available before queuing an update.")
                )
            } else {
                ForEach(rollbackRecords) { record in
                    VStack(alignment: .leading, spacing: 8) {
                        Text("\(record.appName) · \(record.version)")
                            .font(.headline)
                        Text(record.createdAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("App archive snapshot. App-container data is not included.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack {
                            ShareLink(item: record.backupArchiveURL) {
                                Label("Export archive", systemImage: "square.and.arrow.up")
                            }
                            Spacer()
                            Button("Delete", role: .destructive) {
                                Task { await deleteBackup(record) }
                            }
                        }
                        .font(.caption)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .navigationTitle("Rollback backups")
    }

    private var checkStatusText: String {
        guard let lastCheckedAt else { return isRefreshing ? "Checking sources…" : "Not checked this session" }
        return "Checked \(lastCheckedAt.formatted(date: .omitted, time: .shortened))"
    }

    private func reload() {
        summary = tracker.summary(installed: libraryApps, catalog: cachedApps, sources: sources)
        container.refreshCertificateHealthWidget()
    }

    private func isGitHubEntry(_ entry: AppUpdateTracker.Entry) -> Bool {
        guard let sourceID = entry.available?.sourceID,
              let source = sources.first(where: { $0.id == sourceID }) else { return false }
        return source.url.host?.lowercased() == "github.com"
    }

    @MainActor
    private func loadGitHubTokenPreferences() async {
        let registry = GitHubTokenRegistry(vault: container.vault)
        githubTokens = await registry.tokens()
        var overrides: [UUID: UUID] = [:]
        for app in libraryApps {
            if let tokenID = await registry.tokenIDOverride(for: app.id) {
                overrides[app.id] = tokenID
            }
        }
        githubTokenOverrides = overrides
    }

    @MainActor
    private func setGitHubTokenOverride(_ tokenID: UUID?, for appID: UUID) async {
        do {
            try await GitHubTokenRegistry(vault: container.vault).setOverride(tokenID, for: appID)
            githubTokenOverrides[appID] = tokenID
            statusMessage = tokenID == nil ? "This app will use the default GitHub token." : "GitHub token override saved."
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    @MainActor
    private func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        let githubTokens = await SourceGitHubTokenResolver.tokens(
            sources: sources,
            installedApps: libraryApps,
            vault: container.vault
        )
        let outcome = await SourceRefreshCoordinator().refresh(
            sources: sources,
            cachedApps: cachedApps,
            cachedNews: cachedNews,
            context: modelContext,
            githubTokens: githubTokens
        )
        lastCheckedAt = .now
        reload()
        if let failureMessage = outcome.message {
            statusMessage = "Refreshed \(outcome.refreshed) source(s).\n\n\(failureMessage)"
        } else {
            statusMessage = "Checked and refreshed \(outcome.refreshed) source(s)."
        }
    }

    private func fallbackURLs(for package: AppPackage) -> [URL] {
        let bundleIdentifier = package.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let expectedSHA256 = DownloadIntegrity.normalizedSHA256(package.sha256)
        var seen = Set<URL>()
        if let primaryURL = package.downloadURL { seen.insert(primaryURL) }
        return cachedApps
            .filter {
                $0.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == bundleIdentifier
            }
            .sorted { $0.updatedAt > $1.updatedAt }
            .compactMap { candidate in
                guard let url = candidate.downloadURL,
                      url.scheme?.lowercased() == "https",
                      url.host != nil,
                      seen.insert(url).inserted else { return nil }
                let sameVersion = !PreSignValidator.compareVersions(package.version, isLessThan: candidate.version)
                    && !PreSignValidator.compareVersions(candidate.version, isLessThan: package.version)
                guard sameVersion else { return nil }
                if let expectedSHA256 {
                    guard DownloadIntegrity.normalizedSHA256(candidate.sha256) == expectedSHA256 else { return nil }
                }
                return url
            }
    }

    @MainActor
    private func updateAll() {
        let packages = tracker.updatesToEnqueue(from: summary).filter { $0.requiresPatreon != true }
        guard !packages.isEmpty else {
            statusMessage = summary.actionable.contains(where: { $0.available?.requiresPatreon == true })
                ? "Some pending updates require creator support and were not queued."
                : "None of the pending updates include a download URL."
            return
        }
        guard !(wifiOnlyDownloads && !cellularMonitor.isUsingWiFi) else {
            statusMessage = "Wi-Fi Only is enabled. Updates will be queued when Wi-Fi is available."
            return
        }
        guard !isQueueing else { return }
        isQueueing = true
        Task {
            defer { isQueueing = false }
            var backupCount = 0
            var backupFailures = 0
            for entry in summary.actionable where entry.available?.downloadURL != nil
                && entry.available?.requiresPatreon != true {
                do {
                    try await rollbackStore.createBackup(
                        appID: entry.installed.id,
                        appName: entry.installed.name,
                        version: entry.installed.version,
                        archiveURL: entry.installed.archiveURL ?? entry.installed.originalArchiveURL
                    )
                    backupCount += 1
                } catch {
                    backupFailures += 1
                }
            }
            for package in packages {
                guard let url = package.downloadURL else { continue }
                container.downloads.enqueue(
                    name: package.name,
                    from: url,
                    iconURL: package.iconURL,
                    fallbackURLs: fallbackURLs(for: package),
                    expectedBytes: package.fileSizeBytes,
                    expectedSHA256: package.sha256
                )
            }
            await loadRollbackRecords()
            let backupSummary = "\(backupCount) backup\(backupCount == 1 ? "" : "s") saved"
            let failureSummary = backupFailures == 0 ? "" : "; \(backupFailures) app archive(s) unavailable"
            statusMessage = "Queued \(packages.count) download\(packages.count == 1 ? "" : "s"); "
                + backupSummary + failureSummary + "."
        }
    }

    @MainActor
    private func loadRollbackRecords() async {
        rollbackRecords = await rollbackStore.records()
    }

    @MainActor
    private func deleteBackup(_ record: UpdateRollbackStore.BackupRecord) async {
        try? await rollbackStore.deleteBackup(id: record.id)
        await loadRollbackRecords()
    }
}
