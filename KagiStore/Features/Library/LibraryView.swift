import SwiftUI
import KagiStoreKit
import UniformTypeIdentifiers

/// The local library: imported and installed apps, expiry, updates.
struct LibraryView: View {
    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var sourceStore: SourceStore
    @EnvironmentObject private var downloadStore: DownloadStore
    @EnvironmentObject private var settingsStore: SettingsStore

    @State private var showImporter = false
    @State private var showDownloads = false
    @State private var refreshReport: String?

    /// Rows in the order Settings currently asks for.
    private var entries: [LibraryEntry] {
        let base = libraryStore.entries
        switch settingsStore.configuration.librarySort {
        case .name:
            return base.sorted {
                $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
        case .added:
            return base.sorted { $0.importedAt > $1.importedAt }
        case .version:
            return base.sorted { $0.parsedVersion > $1.parsedVersion }
        case .size:
            return base.sorted { Self.packageSize($0) > Self.packageSize($1) }
        }
    }

    private static func packageSize(_ entry: LibraryEntry) -> Int64 {
        guard let url = entry.packageURL else { return 0 }
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.size] as? Int64) ?? 0
    }

    var body: some View {
        NavigationStack {
            ZStack {
                screenBackground()
                content
            }
            .navigationTitle("Library")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showDownloads = true
                    } label: {
                        Label("Downloads", systemImage: "arrow.down.circle")
                    }
                    .badge(downloadStore.activeCount)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            showImporter = true
                        } label: {
                            Label("Import IPA or TIPA", systemImage: "square.and.arrow.down")
                        }
                        Button {
                            Task { await refreshAll() }
                        } label: {
                            Label("Refresh all apps", systemImage: "arrow.triangle.2.circlepath")
                        }
                        Picker(selection: $settingsStore.configuration.librarySort) {
                            ForEach(StoreConfiguration.LibrarySort.allCases,
                                    id: \.self) { sort in
                                Text(sort.displayName).tag(sort)
                            }
                        } label: {
                            Label("Sort", systemImage: "arrow.up.arrow.down")
                        }
                    } label: {
                        Label("Add", systemImage: "plus")
                    }
                }
            }
            .fileImporter(isPresented: $showImporter,
                          allowedContentTypes: [.archive, .data],
                          allowsMultipleSelection: false) { result in
                guard case .success(let urls) = result, let url = urls.first else { return }
                Task { await libraryStore.importPackage(at: url) }
            }
            .navigationDestination(isPresented: $showDownloads) {
                DownloadsView()
            }
            .alert("Refresh", isPresented: Binding(
                get: { refreshReport != nil },
                set: { if !$0 { refreshReport = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(refreshReport ?? "")
            }
            .refreshable {
                sourceStore.rebuildCatalog()
                libraryStore.checkForUpdates(catalog: sourceStore.catalog)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if libraryStore.entries.isEmpty {
            EmptyStateView(
                icon: "square.stack",
                title: "Nothing here yet",
                message: "Import an IPA or TIPA from Files, or install something from Discover. Imported packages are inspected before anything is signed.")
        } else {
            ScrollView {
                LazyVStack(spacing: 10) {
                    if !libraryStore.updatesAvailable.isEmpty {
                        updatesBanner
                    }
                    ForEach(entries) { entry in
                        NavigationLink(value: entry.bundleIdentifier) {
                            LibraryRow(entry: entry)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding()
            }
            .navigationDestination(for: String.self) { identifier in
                LibraryDetailView(bundleIdentifier: identifier)
            }
        }
    }

    private var updatesBanner: some View {
        HStack {
            Image(systemName: "arrow.down.circle.fill")
                .foregroundStyle(Theme.accent)
            Text("\(libraryStore.updatesAvailable.count) update\(libraryStore.updatesAvailable.count == 1 ? "" : "s") available")
                .font(.subheadline.weight(.medium))
            Spacer()
            Button("Check") {
                libraryStore.checkForUpdates(catalog: sourceStore.catalog)
            }
            .font(.subheadline)
        }
        .cardStyle()
    }

    private func refreshAll() async {
        sourceStore.rebuildCatalog()
        libraryStore.checkForUpdates(catalog: sourceStore.catalog)
        let report = "Checked \(libraryStore.entries.count) apps. " +
            "\(libraryStore.updatesAvailable.count) updates, " +
            "\(libraryStore.needsRefresh.count) need a profile refresh."
        refreshReport = report
    }
}

/// Row for one library entry.
struct LibraryRow: View {
    let entry: LibraryEntry
    @EnvironmentObject private var libraryStore: LibraryStore

    var body: some View {
        HStack(spacing: 12) {
            AppIconView(url: nil, size: 46)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(entry.name)
                        .font(.headline)
                        .lineLimit(1)
                    if entry.hasUpdate {
                        StatusPill(text: "update", color: Theme.accent)
                    }
                }
                Text("\(entry.bundleIdentifier) · \(entry.versionString)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    StatusPill(text: entry.status.rawValue, color: statusColor)
                    ExpiryPill(expiry: entry.profileExpiry)
                }
            }

            Spacer()

            if entry.needsRefresh {
                Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                    .foregroundStyle(Theme.warning)
            }
        }
        .cardStyle()
        .contextMenu {
            if entry.hasUpdate, let update = entry.updateAvailableVersion {
                Button {
                    libraryStore.skipUpdate(bundleIdentifier: entry.bundleIdentifier,
                                            version: update)
                } label: {
                    Label("Skip version \(update)", systemImage: "arrow.uturn.forward")
                }
                Button {
                    libraryStore.ignoreUpdates(bundleIdentifier: entry.bundleIdentifier)
                } label: {
                    Label("Ignore updates", systemImage: "bell.slash")
                }
            }
            if entry.updatesIgnored || entry.skippedVersion != nil {
                Button {
                    libraryStore.resumeUpdates(bundleIdentifier: entry.bundleIdentifier)
                } label: {
                    Label("Resume updates", systemImage: "bell")
                }
            }
        }
    }

    private var statusColor: Color {
        switch entry.status {
        case .installed: return Theme.success
        case .failed: return Theme.danger
        case .signing, .installing: return Theme.accent
        default: return .secondary
        }
    }
}

/// Pushed detail for one library entry: metadata, expiry, actions.
private struct LibraryDetailView: View {
    let bundleIdentifier: String

    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var signingStore: SigningStore
    @State private var confirmDelete = false

    private var entry: LibraryEntry? {
        libraryStore.entries.first { $0.bundleIdentifier == bundleIdentifier }
    }

    var body: some View {
        Group {
            if let entry {
                List {
                    Section("App") {
                        LabeledContent("Name", value: entry.name)
                        LabeledContent("Bundle ID", value: entry.bundleIdentifier)
                        LabeledContent("Version", value: entry.versionString)
                        LabeledContent("Status", value: entry.status.rawValue)
                    }
                    Section("Signing") {
                        LabeledContent("Identity") {
                            Text(entry.signedWith ?? "not signed yet")
                        }
                        LabeledContent("Profile expiry") {
                            ExpiryPill(expiry: entry.profileExpiry)
                        }
                        if entry.signedWith != nil {
                            let profiles = signingStore.profiles(covering: bundleIdentifier)
                            if profiles.isEmpty {
                                Text("Import a profile covering this app to refresh it.")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            } else {
                                LabeledContent("Renewable profiles",
                                               value: "\(profiles.count)")
                            }
                        }
                    }
                    if let error = entry.lastError {
                        Section("Last error") {
                            Text(error)
                                .font(.footnote)
                                .foregroundStyle(Theme.danger)
                        }
                    }
                    Section {
                        Button("Remove from library", role: .destructive) {
                            confirmDelete = true
                        }
                    }
                }
                .navigationTitle(entry.name)
                .navigationBarTitleDisplayMode(.inline)
                .confirmationDialog("Remove \(entry.name)?",
                                    isPresented: $confirmDelete, titleVisibility: .visible) {
                    Button("Remove", role: .destructive) {
                        libraryStore.remove(bundleIdentifier: bundleIdentifier)
                    }
                } message: {
                    Text("The package stays in Files; only KagiStore's record is removed.")
                }
            } else {
                EmptyStateView(icon: "questionmark.circle",
                               title: "Not found",
                               message: "This entry is no longer in the library.")
            }
        }
    }
}
