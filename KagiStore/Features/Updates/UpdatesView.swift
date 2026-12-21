import SwiftUI
import KagiStoreKit

/// Update review for entries already tracked by the local library.
/// Installation still follows the existing Library/Store install pipeline.
struct UpdatesView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var sourceStore: SourceStore

    @State private var isChecking = false
    @State private var checkedAt: Date?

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
    }

    private var statusDescription: String {
        if let checkedAt {
            return "Checked \(checkedAt.formatted(date: .abbreviated, time: .shortened)) · \(pendingUpdates.count) available"
        }
        return "\(pendingUpdates.count) available · Check sources for the latest catalog"
    }

    private var emptyDescription: String {
        guard environment.signingStore.hasUsableIdentity else {
            return "Import a usable signing identity, then check again. Update eligibility is calculated only for apps this device can sign."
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

            HStack {
                Button("Skip this version") {
                    guard let version = entry.updateAvailableVersion else { return }
                    libraryStore.skipUpdate(bundleIdentifier: entry.bundleIdentifier,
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

    private func checkForUpdates() async {
        guard !isChecking else { return }
        isChecking = true
        await sourceStore.refreshAll()
        sourceStore.rebuildCatalog()
        libraryStore.checkForUpdates(
            catalog: sourceStore.catalog,
            hasUsableIdentity: environment.signingStore.hasUsableIdentity)
        checkedAt = Date()
        isChecking = false
    }
}
