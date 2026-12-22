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

    @State private var isChecking = false
    @State private var isUpdatingAll = false
    @State private var checkedAt: Date?
    @State private var errorMessage: String?

    private var pendingUpdates: [LibraryEntry] {
        libraryStore.updatesAvailable.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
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
                    .disabled(isUpdatingAll || isChecking)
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
        guard environment.signingStore.hasUsableIdentity else {
            return
                "Import a usable signing identity, then check again. Update eligibility is calculated only for apps this device can sign."
        }
        return "Check your enabled sources to compare installed versions with their latest releases."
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
                Text(entry.versionString)
                Image(systemName: "arrow.right")
                Text(entry.updateAvailableVersion ?? "Unknown")
                    .fontWeight(.semibold)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)

            Button {
                Task { await queueUpdate(entry) }
            } label: {
                Label("Queue update", systemImage: "arrow.down.circle")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .disabled(isUpdatingAll || downloadableVersion(for: entry) == nil)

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

    private func downloadableVersion(for entry: LibraryEntry) -> (AppVersion, AppDownloadLink)? {
        guard let target = entry.updateAvailableVersion,
            let catalogEntry = sourceStore.catalog.entry(
                bundleIdentifier: entry.bundleIdentifier)
        else { return nil }
        let targetVersion = VersionNumber(target)
        return catalogEntry.app.versions
            .filter { $0.parsedVersion == targetVersion }
            .compactMap { version in version.preferredLink.map { (version, $0) } }
            .min { lhs, rhs in
                (lhs.1.size ?? .max) < (rhs.1.size ?? .max)
            }
    }

    private func queueUpdate(_ entry: LibraryEntry) async {
        guard let (version, link) = downloadableVersion(for: entry) else {
            errorMessage = "No installable package is available for \(entry.name) at the selected update version."
            return
        }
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
            expectedChecksum: link.checksum,
            expectedSize: link.size)
        await environment.downloadStore.startInstall(
            request, title: "Update · \(entry.name) \(version.versionString)")
    }

    private func queueAllUpdates() async {
        guard !isUpdatingAll else { return }
        isUpdatingAll = true
        defer { isUpdatingAll = false }
        // The existing InstallQueue is the only worker queue; submitting
        // entries in catalog order keeps signing serialized and deduplicates
        // app identifiers without introducing a batch subsystem.
        var seen = Set<String>()
        for entry in pendingUpdates where seen.insert(entry.bundleIdentifier).inserted {
            await queueUpdate(entry)
        }
    }

    private func checkForUpdates() async {
        guard !isChecking else { return }
        isChecking = true
        await sourceStore.refreshAll()
        await sourceStore.refreshCatalogFromCache()
        libraryStore.checkForUpdates(
            catalog: sourceStore.catalog,
            hasUsableIdentity: environment.signingStore.hasUsableIdentity)
        checkedAt = Date()
        isChecking = false
    }
}
