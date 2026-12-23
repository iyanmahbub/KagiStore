//
//  UpdatesView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Update review for entries already tracked by the local library.
/// Installation still follows the existing Library/Store install pipeline.
struct UpdatesView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var sourceStore: SourceStore
    @EnvironmentObject private var signingStore: SigningStore

    @State private var isChecking = false
    @State private var isUpdatingAll = false
    @State private var checkedAt: Date?
    @State private var errorMessage: String?

    private var pendingUpdates: [LibraryEntry] {
        libraryStore.updatesAvailable.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    private func canSignUpdate(_ entry: LibraryEntry) -> Bool {
        signingStore.hasUsableIdentity
            && signingStore.hasProfileForSigning(
                bundleIdentifier: entry.bundleIdentifier)
            && downloadableVersion(for: entry) != nil
    }

    var body: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.title2)
                        .foregroundStyle(Theme.accent)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Available updates")
                            .font(.headline)
                        Text(statusDescription)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        Task { await checkForUpdates() }
                    } label: {
                        if isChecking {
                            ProgressView()
                        } else {
                            Label("Check", systemImage: "arrow.clockwise")
                                .labelStyle(.iconOnly)
                        }
                    }
                    .disabled(isChecking)
                    .accessibilityLabel("Check for updates")
                }
                .padding(.vertical, 4)
            }

            if !pendingUpdates.isEmpty {
                Section {
                    Button {
                        Task { await queueAllUpdates() }
                    } label: {
                        Label(
                            isUpdatingAll ? "Queueing updates…" : "Queue all updates",
                            systemImage: "arrow.down.circle.fill")
                    }
                    .disabled(
                        isUpdatingAll || isChecking
                            || !pendingUpdates.contains(where: canSignUpdate))
                    if !pendingUpdates.contains(where: canSignUpdate) {
                        Text("Updates remain listed, but signing requires a usable identity, covering profile, and device IPA.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if pendingUpdates.isEmpty {
                Section {
                    ContentUnavailableView(
                        "No updates available",
                        systemImage: "checkmark.circle",
                        description: Text(emptyDescription))
                }
            } else {
                Section("Ready to review") {
                    ForEach(pendingUpdates) { entry in
                        updateRow(entry)
                    }
                }
            }

            let muted = libraryStore.entries.filter(\.updatesIgnored)
            if !muted.isEmpty {
                Section("Muted apps") {
                    ForEach(muted) { entry in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(entry.name).font(.subheadline.weight(.medium))
                                Text(entry.bundleIdentifier)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Resume") {
                                libraryStore.resumeUpdates(bundleIdentifier: entry.bundleIdentifier)
                            }
                            .font(.subheadline)
                        }
                    }
                }
            }
        }
        .navigationTitle("Updates")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await checkForUpdates() }
        .alert(
            "Update",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var statusDescription: String {
        if let checkedAt {
            return "Checked \(checkedAt.formatted(date: .abbreviated, time: .shortened)) · \(pendingUpdates.count) available"
        }
        return "\(pendingUpdates.count) available · Check sources for the latest catalog"
    }

    private var emptyDescription: String {
        "Check enabled sources to compare the newest published package versions with versions tracked in your Library. Signing identity and profile readiness are checked separately when you queue an update."
    }

    private func updateRow(_ entry: LibraryEntry) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.name)
                        .font(.headline)
                    Text(entry.bundleIdentifier)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "arrow.up.circle.fill")
                    .foregroundStyle(Theme.success)
            }
            HStack(spacing: 6) {
                Text(entry.installedVersionString ?? entry.versionString)
                Image(systemName: "arrow.right")
                Text(entry.updateAvailableVersion ?? "Unknown")
                    .fontWeight(.semibold)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            if entry.packageURL != nil,
                let installedVersion = entry.installedVersionString,
                installedVersion != entry.versionString
            {
                Text("A local package (\(entry.versionString)) is already retained; the device still reports \(installedVersion).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Button {
                Task { await queueUpdate(entry) }
            } label: {
                Label("Sign & Export Update", systemImage: "square.and.arrow.down")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .disabled(isUpdatingAll || !canSignUpdate(entry))

            if let sourceMessage = updateSourceAvailabilityMessage(for: entry) {
                Text(sourceMessage)
                    .font(.caption)
                    .foregroundStyle(Theme.warning)
                Button {
                    environment.pendingAppDetail = entry.bundleIdentifier
                    environment.pendingAppSourceURL = entry.sourceProvenance?.feedID
                    environment.pendingRoute = .apps
                } label: {
                    Label("Choose source in App Details", systemImage: "arrow.up.right.square")
                }
                .font(.caption.weight(.medium))
            } else if !canSignUpdate(entry) {
                Text(!signingStore.hasUsableIdentity
                    ? "Import a usable signing identity to sign and export this update."
                    : "Import a valid profile covering this app and identity.")
                    .font(.caption)
                    .foregroundStyle(Theme.warning)
            }

            HStack {
                Button("Skip this version") {
                    guard let version = entry.updateAvailableVersion else { return }
                    libraryStore.skipUpdate(
                        bundleIdentifier: entry.bundleIdentifier,
                        version: version)
                }
                .font(.caption)
                Spacer()
                Button("Mute") {
                    libraryStore.ignoreUpdates(bundleIdentifier: entry.bundleIdentifier)
                }
                .font(.caption)
            }
        }
        .padding(.vertical, 5)
    }

    private func downloadableVersion(
        for entry: LibraryEntry
    ) -> (AppVersion, SourceCatalog.Publication)? {
        guard let target = entry.updateAvailableVersion else { return nil }
        let candidates = sourceStore.catalog.publications(
            bundleIdentifier: entry.bundleIdentifier,
            versionString: target
        ).filter {
            $0.link.platform == .device && $0.link.url.scheme?.lowercased() == "https"
        }
        if let previousFeed = entry.sourceProvenance?.feedID {
            let sourceIdentity = AppManagementFeedIdentity.canonical(previousFeed)
            let sameFeed = candidates.filter {
                AppManagementFeedIdentity.canonical($0.source.id) == sourceIdentity
            }
            return sameFeed.count == 1 ? (sameFeed[0].version, sameFeed[0]) : nil
        }
        return candidates.count == 1 ? (candidates[0].version, candidates[0]) : nil
    }

    private func updateSourceAvailabilityMessage(for entry: LibraryEntry) -> String? {
        guard let target = entry.updateAvailableVersion else { return nil }
        let candidates = sourceStore.catalog.publications(
            bundleIdentifier: entry.bundleIdentifier,
            versionString: target
        ).filter {
            $0.link.platform == .device && $0.link.url.scheme?.lowercased() == "https"
        }
        if candidates.isEmpty { return "No HTTPS device package is available for this update." }
        if entry.sourceProvenance != nil {
            return "The original publisher no longer has a unique link for this update. Open App Details and choose an exact source publication."
        }
        return "Multiple publishers offer this update. Open App Details and choose the exact source publication."
    }

    private func queueUpdate(_ entry: LibraryEntry) async {
        guard canSignUpdate(entry), let (version, publication) = downloadableVersion(for: entry) else {
            errorMessage = updateSourceAvailabilityMessage(for: entry)
                ?? "\(entry.name) is not ready to sign and export. Check for a usable identity and a covering profile."
            return
        }
        let link = publication.link
        let provenance = LibraryEntry.SourceProvenance(
            feedID: publication.source.id,
            appRecordID: publication.app.bundleIdentifier,
            version: version.versionString,
            linkID: publication.linkID)
        let options = environment.packageOptionsStore
        let request = InstallRequest(
            source: .remote(link.url),
            channel: .export,
            workspaceDirectory: AppEnvironment.workspaceDirectory,
            deviceUDID: UserDefaults.standard.string(forKey: "deviceUDID"),
            edits: options.installEdits,
            injections: options.injections,
            injectionOptions: options.injectionOptions,
            appGroups: options.installAppGroups,
            entitlementOverrides: options.installEntitlementOverrides,
            expectedChecksum: link.checksum,
            expectedSize: link.size)
        await environment.downloadStore.startInstall(
            request,
            title: "Update · \(entry.name) \(version.versionString)",
            sourceProvenance: provenance)
    }

    private func queueAllUpdates() async {
        guard !isUpdatingAll else { return }
        isUpdatingAll = true
        defer { isUpdatingAll = false }
        // The existing InstallQueue is the only worker queue; submit each
        // eligible bundle once in the displayed order, without a second batch worker.
        var seen = Set<String>()
        var queued = 0
        var skipped = 0
        for entry in pendingUpdates where seen.insert(entry.bundleIdentifier).inserted {
            guard canSignUpdate(entry) else {
                skipped += 1
                continue
            }
            await queueUpdate(entry)
            queued += 1
        }
        if skipped > 0 {
            errorMessage = "Queued \(queued) update(s); skipped \(skipped) that lack a usable identity, covering profile, or device IPA."
        }
    }

    private func checkForUpdates() async {
        guard !isChecking else { return }
        isChecking = true
        await sourceStore.refreshAll()
        await sourceStore.refreshCatalogFromCache()
        libraryStore.checkForUpdates(catalog: sourceStore.catalog)
        checkedAt = Date()
        isChecking = false
    }
}
