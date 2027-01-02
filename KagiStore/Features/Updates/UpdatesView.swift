//
//  UpdatesView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Source-backed update choices for Library packages. This screen never treats
/// a retained package as proof of installation and never silently picks a feed.
struct UpdatesView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var sourceStore: SourceStore

    @State private var isChecking = false
    @State private var checkTask: Task<Void, Never>?
    @State private var checkedAt: Date?
    @State private var checkedCatalogRevision: UInt64?
    @State private var errorMessage: String?
    /// Kept builds, read once per appearance; a restore is an ordinary import.
    @State private var rollbackCopies: [UpdateRollbackStore.BackupRecord] = []
    @State private var rollbackMessage: String?
    @State private var rollbackTask: Task<Void, Never>?
    @State private var rollbackStore = UpdateRollbackStore()
    @State private var updateAllTask: Task<Void, Never>?
    @State private var updateAllProgress: String?
    @State private var isQueueingAll = false

    private struct AppUpdate: Identifiable {
        let entry: LibraryEntry
        let candidates: [UpdateDiscovery.Candidate]
        let hasDuplicateBundleRecords: Bool
        let invalidVersionCount: Int
        var id: String { entry.bundleIdentifier }
    }

    private var invalidReleaseMetadataCount: Int {
        libraryStore.entries.reduce(into: 0) { total, entry in
            total +=
                UpdateDiscovery.candidates(
                    bundleIdentifier: entry.bundleIdentifier,
                    currentVersion: entry.updateComparisonVersion.rawValue,
                    catalog: sourceStore.catalog
                ).invalidVersionCount
        }
    }

    private var appUpdates: [AppUpdate] {
        libraryStore.entries.compactMap { entry in
            guard !entry.updatesIgnored else { return nil }
            let result = UpdateDiscovery.candidates(
                bundleIdentifier: entry.bundleIdentifier,
                currentVersion: entry.updateComparisonVersion.rawValue,
                catalog: sourceStore.catalog)
            let visibleCandidates = result.candidates.filter { candidate in
                guard let skippedVersion = entry.skippedVersion else { return true }
                return candidate.version.parsedVersion != VersionNumber(skippedVersion)
            }
            let channelLatest = UpdateDiscovery.latestCandidatesByChannel(visibleCandidates)
            guard !channelLatest.isEmpty else { return nil }
            let rankedCandidates = UpdateDiscovery.prioritizingPreferredSource(
                channelLatest, preferredSourceURL: entry.preferredUpdateSourceURL)
            return AppUpdate(
                entry: entry, candidates: rankedCandidates,
                hasDuplicateBundleRecords: result.hasDuplicateBundleRecords,
                invalidVersionCount: result.invalidVersionCount)
        }
        .sorted { $0.entry.name.localizedCaseInsensitiveCompare($1.entry.name) == .orderedAscending }
    }

    var body: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.title2)
                        .foregroundStyle(Theme.accent)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Available updates").font(.headline)
                        Text(statusDescription).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        if isChecking {
                            checkTask?.cancel()
                        } else {
                            checkTask = Task { await checkForUpdates() }
                        }
                    } label: {
                        if isChecking {
                            Label("Cancel", systemImage: "xmark").labelStyle(.iconOnly)
                        } else {
                            Label("Check", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                        }
                    }
                    .disabled(sourceStore.isRefreshing && !isChecking)
                    .accessibilityLabel(isChecking ? "Cancel update check" : "Check for updates")
                }
                if sourceStore.isRefreshing {
                    ProgressView("Refreshing enabled sources…")
                }
                if !appUpdates.isEmpty {
                    Button {
                        if isQueueingAll {
                            updateAllTask?.cancel()
                        } else {
                            updateAllTask = Task { await queueAllUnambiguousUpdates() }
                        }
                    } label: {
                        Label(
                            isQueueingAll ? "Cancel Update All" : "Update All",
                            systemImage: isQueueingAll ? "xmark.circle" : "arrow.down.circle")
                    }
                    .disabled(sourceStore.isRefreshing && !isQueueingAll)
                    if let updateAllProgress {
                        Text(updateAllProgress)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Text(
                        "Update All queues downloads only. Apps are not signed or installed automatically. Ambiguous publisher/channel choices are skipped."
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
                if !sourceStore.lastRefreshErrors.isEmpty {
                    Text("Some sources could not be refreshed. Results below use the last accepted cache and may be stale.")
                        .font(.footnote)
                        .foregroundStyle(Theme.warning)
                }
                if invalidReleaseMetadataCount > 0 {
                    Label(
                        "Ignored \(invalidReleaseMetadataCount) malformed release version record(s).",
                        systemImage: "exclamationmark.triangle"
                    )
                    .font(.footnote)
                    .foregroundStyle(Theme.warning)
                }
            }

            if !rollbackCopies.isEmpty {
                Section {
                    ForEach(rollbackCopies) { record in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(record.appName).font(.subheadline.weight(.medium))
                            Text("\(record.version) · kept \(Theme.shortDate(record.createdAt))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                rollbackTask = Task { await deleteRollback(record) }
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            Button {
                                rollbackTask = Task { await restore(record) }
                            } label: {
                                Label("Restore", systemImage: "arrow.uturn.backward")
                            }
                        }
                    }
                    if let rollbackMessage {
                        Text(rollbackMessage).font(.footnote).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Rollback copies")
                } footer: {
                    Text(
                        "A copy of the build an update replaced. Restoring imports it into the library so it can be signed and installed like any other package."
                    )
                }
            }

            if appUpdates.isEmpty {
                ContentUnavailableView(
                    "No source-backed updates",
                    systemImage: "checkmark.circle",
                    description: Text(emptyDescription))
            } else {
                ForEach(appUpdates) { update in
                    Section {
                        ForEach(update.candidates) { candidate in
                            candidateRow(update.entry, candidate: candidate)
                        }
                    } header: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(update.entry.name)
                            Text("\(update.entry.bundleIdentifier) · Baseline: \(update.entry.updateComparisonVersion.rawValue)")
                                .font(.caption2.monospaced())
                        }
                    } footer: {
                        if update.candidates.count > 1 {
                            Text(
                                "Multiple release candidates are listed separately. Choose the exact source and channel; no publisher is selected on your behalf."
                            )
                            .foregroundStyle(Theme.warning)
                        }
                        if update.hasDuplicateBundleRecords {
                            Text(
                                "This feed publishes duplicate records for the same bundle identifier. Review each source candidate; no record is selected automatically."
                            )
                            .foregroundStyle(Theme.warning)
                        }
                        if update.invalidVersionCount > 0 {
                            Text("Ignored \(update.invalidVersionCount) release record(s) with malformed version metadata.")
                                .foregroundStyle(Theme.warning)
                        }
                        if let installed = update.entry.installedVersionString {
                            Text(
                                "Last device-reported installed version: \(installed). Candidates must be newer than this version and the retained package, when present."
                            )
                        } else if update.entry.packageURL != nil {
                            Text(
                                "Compared with retained local package version \(update.entry.parsedVersion.rawValue). Device-installed state is not inferred from Library presence."
                            )
                        } else {
                            Text("Compared with recorded package metadata; no device-reported installed version is known.")
                        }
                    }
                }
            }

            let mutedEntries = libraryStore.entries.filter(\.updatesIgnored)
            if !mutedEntries.isEmpty {
                Section("Muted apps") {
                    ForEach(mutedEntries) { entry in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(entry.name).font(.subheadline.weight(.medium))
                                Text(entry.bundleIdentifier).font(.caption2.monospaced()).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Resume") {
                                libraryStore.resumeUpdates(bundleIdentifier: entry.bundleIdentifier)
                                libraryStore.checkForUpdates(catalog: sourceStore.catalog)
                            }
                        }
                    }
                }
            }

            Section {
                Text(
                    "Downloading verifies transfer size or digest when published. IPA integrity and expected identity/version are checked before Library publication. A download does not sign, replace the retained package, or confirm installation."
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Updates")
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadRollbackCopies() }
        .refreshable { await checkForUpdates() }
        .onChange(of: sourceStore.catalogRevision) { _, _ in
            libraryStore.checkForUpdates(catalog: sourceStore.catalog)
        }
        .alert(
            "Update",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } })
        ) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var statusDescription: String {
        if isChecking { return "Checking enabled source feeds…" }
        if let checkedAt, checkedCatalogRevision == sourceStore.catalogRevision {
            return "Checked \(checkedAt.formatted(date: .abbreviated, time: .shortened)) · \(appUpdates.count) apps with updates"
        }
        guard !sourceStore.catalog.sources.isEmpty else {
            return "No accepted source feeds · Add or refresh a source"
        }
        let lastSuccessfulRefresh = sourceStore.records
            .filter(\.isEnabled)
            .compactMap(\.lastRefreshed)
            .max()
        guard let lastSuccessfulRefresh else {
            return "Using cached source metadata · No successful refresh recorded"
        }
        let staleSuffix =
            Date().timeIntervalSince(lastSuccessfulRefresh) > 24 * 60 * 60
            ? " · older than 24 hours" : ""
        return
            "Latest successful feed refresh \(lastSuccessfulRefresh.formatted(date: .abbreviated, time: .shortened))\(staleSuffix) · Source metadata only"
    }

    private var emptyDescription: String {
        sourceStore.catalog.sources.isEmpty
            ? "Add or enable a source and refresh its release metadata. A Library item alone is not an update source."
            : "No newer valid source versions match the package identities currently tracked in your Library."
    }

    private func candidateRow(
        _ entry: LibraryEntry, candidate: UpdateDiscovery.Candidate
    ) -> some View {
        let isPreferredSource =
            LibraryEntry.stableFeedIdentity(for: candidate.source.id)
            == entry.preferredUpdateSourceURL
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(entry.updateComparisonVersion.rawValue) → \(candidate.version.versionString)")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(candidate.channelLabel)
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Theme.accent.opacity(0.12), in: Capsule())
            }
            LabeledContent(
                "Source",
                value: "\(candidate.source.name) · \(candidate.source.id.host ?? "publisher feed")")
            if isPreferredSource {
                Label("Preferred publisher", systemImage: "pin.fill")
                    .font(.caption)
                    .foregroundStyle(Theme.accent)
            }
            LabeledContent("Feed record", value: candidate.recordLabel)
            if let link = candidate.link {
                let size = link.size.map { Theme.byteCount($0) } ?? "size unavailable"
                LabeledContent(
                    "Package metadata",
                    value: "\(size) · \(link.checksum == nil ? "no source digest" : "source SHA-256 published")")
            }
            if let date = candidate.version.date {
                LabeledContent("Released", value: date.formatted(date: .abbreviated, time: .omitted))
            }
            if let minimumOS = candidate.version.minOSVersion {
                LabeledContent("Source minimum OS", value: minimumOS)
            }
            if let notes = candidate.version.localizedDescription,
                !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                Text(notes)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(5)
                    .textSelection(.enabled)
            }
            if candidate.link != nil {
                HStack {
                    Button {
                        Task { await queueUpdate(entry, candidate: candidate) }
                    } label: {
                        Label("Download this release", systemImage: "arrow.down.circle")
                    }
                    .font(.subheadline.weight(.medium))
                    Spacer()
                    Button {
                        libraryStore.setPreferredUpdateSource(
                            bundleIdentifier: entry.bundleIdentifier,
                            sourceURL: isPreferredSource ? nil : candidate.source.id)
                    } label: {
                        Label(
                            isPreferredSource ? "Unpin source" : "Prefer source",
                            systemImage: isPreferredSource ? "pin.slash" : "pin")
                    }
                    .font(.caption)
                    Button("Skip release") {
                        libraryStore.skipUpdate(
                            bundleIdentifier: entry.bundleIdentifier,
                            version: candidate.version.versionString)
                        libraryStore.checkForUpdates(catalog: sourceStore.catalog)
                    }
                    .font(.caption)
                    Button("Mute") {
                        libraryStore.ignoreUpdates(bundleIdentifier: entry.bundleIdentifier)
                    }
                    .font(.caption)
                }
            } else {
                Label("This source release has no HTTPS device package link.", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(Theme.warning)
            }
        }
        .padding(.vertical, 5)
    }

    private func queueUpdate(
        _ entry: LibraryEntry,
        candidate: UpdateDiscovery.Candidate
    ) async {
        let refreshed = UpdateDiscovery.candidates(
            bundleIdentifier: entry.bundleIdentifier,
            currentVersion: entry.updateComparisonVersion.rawValue,
            catalog: sourceStore.catalog
        )
        .candidates.first { candidateToRefresh in
            candidateToRefresh.id == candidate.id
                && (entry.skippedVersion.map {
                    candidateToRefresh.version.parsedVersion != VersionNumber($0)
                } ?? true)
        }
        guard let refreshed, let link = refreshed.link,
            refreshed.version.parsedVersion.isValid,
            refreshed.version.parsedVersion > entry.updateComparisonVersion
        else {
            errorMessage =
                "This source publication changed or is no longer newer than the current package. Refresh sources, review the current candidates, and choose one again."
            return
        }
        let provenance = LibraryEntry.SourceProvenance(
            feedID: refreshed.source.id,
            appRecordID: refreshed.app.bundleIdentifier,
            version: refreshed.version.versionString,
            linkID: refreshed.publication?.linkID ?? "unavailable")
        await environment.downloadStore.enqueueDownload(
            url: link.url,
            title: "Update · \(entry.name) · \(refreshed.version.versionString)",
            expectedChecksum: link.checksum,
            expectedSize: link.size,
            releaseChannel: refreshed.channelLabel,
            libraryOrigin: .source(refreshed.source.id),
            librarySourceProvenance: provenance,
            expectedBundleIdentifier: entry.bundleIdentifier,
            expectedVersion: refreshed.version.versionString)
    }

    // MARK: - Rollback copies

    @MainActor
    private func loadRollbackCopies() async {
        let store = rollbackStore
        let kept = await store.records()
        let identifiers = Set(libraryStore.entries.map(\.bundleIdentifier))
        // A copy for an app the user removed is dead weight; drop it here rather
        // than at every update, so the list is only ever what it claims to be.
        try? await store.prune(keeping: identifiers)
        rollbackCopies = kept.filter { identifiers.contains($0.bundleIdentifier) }
    }

    @MainActor
    private func restore(_ record: UpdateRollbackStore.BackupRecord) async {
        let source: URL
        do {
            source = try await rollbackStore.verifiedArchiveURL(for: record.id)
        } catch {
            rollbackMessage =
                "The rollback archive failed its safety or SHA-256 check. The current Library package was left unchanged: \(error.localizedDescription)"
            return
        }
        guard source.isFileURL,
            let values = try? source.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
            values.isRegularFile == true,
            values.isSymbolicLink != true,
            let size = values.fileSize, size > 0,
            Int64(size) <= UpdateRollbackStore.maximumBackupBytes
        else {
            rollbackMessage = "The verified rollback archive is missing or unsafe. The current Library package was left unchanged."
            return
        }

        let stagingDirectory = AppEnvironment.workspaceDirectory
            .appendingPathComponent("IncomingImports", isDirectory: true)
        let staged = stagingDirectory.appendingPathComponent(
            "rollback-\(UUID().uuidString).ipa")
        do {
            try FileManager.default.createDirectory(
                at: stagingDirectory, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: source, to: staged)
        } catch {
            rollbackMessage = "The rollback archive could not be staged: \(error.localizedDescription)"
            return
        }

        let restored = await libraryStore.importStagedPackage(
            at: staged,
            replaceExisting: true,
            expectedBundleIdentifier: record.bundleIdentifier,
            expectedVersion: record.version)
        guard restored != nil else {
            try? FileManager.default.removeItem(at: staged)
            rollbackMessage =
                libraryStore.importError
                ?? "The previous build could not be restored. The current package remains unchanged."
            return
        }
        guard
            let restoredEntry = libraryStore.entries.first(where: {
                $0.bundleIdentifier == record.bundleIdentifier
            }), let packageURL = restoredEntry.packageURL
        else {
            rollbackMessage =
                "The previous package is back in Library, but its retained path could not be resolved. No device install was queued."
            await loadRollbackCopies()
            return
        }

        guard environment.signingStore.hasUsableIdentity,
            environment.signingStore.hasProfileForSigning(
                bundleIdentifier: record.bundleIdentifier)
        else {
            rollbackMessage =
                "Restored \(record.version) of \(record.appName) in Library. A usable signing identity and matching profile are required before device rollback can continue."
            await loadRollbackCopies()
            return
        }
        guard case .ready(let connectedDevice) = await environment.deviceLink.state,
            InstallTargetResolver.storedDeviceUDID()?.caseInsensitiveCompare(
                connectedDevice) == .orderedSame
        else {
            rollbackMessage =
                "Restored \(record.version) of \(record.appName) in Library. Reconnect the paired target device to queue the rollback install."
            await loadRollbackCopies()
            return
        }

        let options = environment.packageOptionsStore
        let request = InstallRequest(
            source: .local(packageURL),
            channel: .tunnel,
            entitlementOverrides: options.installEntitlementOverrides,
            workspaceDirectory: AppEnvironment.workspaceDirectory,
            deviceUDID: connectedDevice,
            edits: options.installEdits,
            injections: options.injections(forBundleIdentifier: record.bundleIdentifier),
            injectionOptions: options.injectionOptions,
            appGroups: options.installAppGroups,
            expectedBundleIdentifier: record.bundleIdentifier,
            expectedVersion: record.version,
            displayNameOverride: record.appName)
        await environment.downloadStore.startInstall(
            request,
            title: "Rollback · \(record.appName) · \(record.version)",
            idempotencyKey: "rollback:\(record.bundleIdentifier):\(record.id)",
            sourceProvenance: restoredEntry.sourceProvenance)
        rollbackMessage =
            "Restored \(record.version) of \(record.appName) in Library and queued the normal signing + authenticated device-install pipeline. Verify the installed build in Library after the queue finishes."
        await loadRollbackCopies()
    }

    @MainActor
    private func deleteRollback(_ record: UpdateRollbackStore.BackupRecord) async {
        try? await rollbackStore.deleteBackup(id: record.id)
        rollbackCopies.removeAll { $0.id == record.id }
        rollbackMessage = "Deleted the kept copy of \(record.appName)."
    }

    /// Queues only candidates that can be selected without guessing a publisher
    /// or release channel. A pinned source wins only when it has one candidate;
    /// otherwise the app is skipped for explicit user review.
    @MainActor
    private func queueAllUnambiguousUpdates() async {
        guard !isQueueingAll else { return }
        isQueueingAll = true
        defer {
            isQueueingAll = false
            updateAllTask = nil
        }

        let work: [(LibraryEntry, UpdateDiscovery.Candidate)] = appUpdates.compactMap { update in
            let pinned = update.candidates.filter {
                LibraryEntry.stableFeedIdentity(for: $0.source.id)
                    == update.entry.preferredUpdateSourceURL
                    && update.entry.preferredUpdateSourceURL != nil
            }
            if pinned.count == 1, let candidate = pinned.first, candidate.link != nil {
                return (update.entry, candidate)
            }
            guard update.candidates.count == 1,
                let candidate = update.candidates.first, candidate.link != nil
            else { return nil }
            return (update.entry, candidate)
        }

        let skipped = max(0, appUpdates.count - work.count)
        guard !work.isEmpty else {
            updateAllProgress = "No unambiguous update candidates. Review each publisher and channel."
            return
        }

        var queued = 0
        var failed = 0
        for (index, item) in work.enumerated() {
            guard !Task.isCancelled else { break }
            updateAllProgress = "Queueing \(index + 1) of \(work.count): \(item.0.name)"
            errorMessage = nil
            await queueUpdate(item.0, candidate: item.1)
            if errorMessage == nil {
                queued += 1
            } else {
                failed += 1
                errorMessage = nil
            }
        }
        let cancelled = Task.isCancelled
        updateAllProgress =
            "Queued \(queued) download(s); \(failed) failed; \(skipped) ambiguous app(s) skipped."
            + (cancelled ? " Cancelled before the batch finished." : "")
    }

    private func checkForUpdates() async {
        guard !isChecking else { return }
        isChecking = true
        defer {
            isChecking = false
            checkTask = nil
        }
        await sourceStore.refreshAll()
        guard !Task.isCancelled else { return }
        await sourceStore.refreshCatalogFromCache()
        guard !Task.isCancelled else { return }
        libraryStore.checkForUpdates(catalog: sourceStore.catalog)
        checkedAt = Date()
        checkedCatalogRevision = sourceStore.catalogRevision
    }
}
