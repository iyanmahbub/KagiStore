//
//  LibraryView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit
import UniformTypeIdentifiers

/// The local library: imported and installed apps, expiry, updates.
struct LibraryView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var sourceStore: SourceStore
    @EnvironmentObject private var downloadStore: DownloadStore
    @EnvironmentObject private var settingsStore: SettingsStore

    @State private var showImporter = false
    @State private var showDownloads = false
    @State private var showLibraryDetail = false
    @State private var refreshReport: String?
    @State private var selectedLibraryID: String?
    @State private var isSelectingBatch = false
    @State private var selectedBatchIDs: Set<String> = []
    @State private var batchNotice: String?
    @State private var selectedFilter: LibraryListFilter = .all
    @State private var sortedEntries: [LibraryEntry] = []

    @Environment(\.horizontalSizeClass) private var sizeClass

    private var sortTaskID: String {
        "\(libraryStore.revision)|\(settingsStore.configuration.librarySort.rawValue)|\(selectedFilter.rawValue)"
    }

    var body: some View {
        Group {
            if sizeClass == .regular {
                librarySplit
            } else {
                libraryCompact
            }
        }
        .sheet(isPresented: $showDownloads) {
            AnyView(DownloadsView())
        }
        .sheet(isPresented: $showLibraryDetail, onDismiss: {
            selectedLibraryID = nil
        }) {
            if let selectedLibraryID {
                VStack(spacing: 0) {
                    HStack {
                        Text(
                            libraryStore.entries.first {
                                $0.bundleIdentifier == selectedLibraryID
                            }?.name ?? "App details"
                        )
                        .font(.headline)
                        .lineLimit(1)
                        Spacer()
                        Button("Done") { showLibraryDetail = false }
                    }
                    .padding()
                    Divider()
                    AnyView(LibraryDetailView(bundleIdentifier: selectedLibraryID))
                        .frame(maxHeight: .infinity)
                }
            } else {
                EmptyView()
            }
        }
        .task(id: sortTaskID) {
            let snapshot = libraryStore.entries
            let sorted = await LibraryListQueryService.shared.sortedEntries(
                snapshot,
                revision: libraryStore.revision,
                sort: settingsStore.configuration.librarySort,
                filter: selectedFilter)
            guard !Task.isCancelled else { return }
            sortedEntries = sorted
        }
    }

    /// Compact width: rows select an entry and present its detail in a
    /// separate sheet instead of registering a stack-wide destination.
    private var libraryCompact: some View {
        libraryChrome(
            AnyView(
                ZStack {
                    screenBackground()
                    VStack(spacing: 0) {
                        libraryHeader
                        SourceRefreshBanner()
                            .padding(.horizontal)
                        rowsList(presentsDetail: true)
                    }
                }
            )
        )
    }

    /// Regular width (iPad): a plain two-column layout avoids adding a
    /// second navigation graph beneath the root tab controller.
    private var librarySplit: some View {
        libraryChrome(
            AnyView(
                ZStack {
                    screenBackground()
                    VStack(spacing: 0) {
                        libraryHeader
                        SourceRefreshBanner()
                            .padding(.horizontal)
                        HStack(spacing: 0) {
                            rowsList(presentsDetail: false)
                                .frame(minWidth: 280, idealWidth: 360, maxWidth: 420)
                                .frame(maxHeight: .infinity)
                            Divider()
                            splitDetail
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                }
            )
        )
    }

    private var splitDetail: some View {
        ZStack {
            screenBackground()
            if let identifier = selectedLibraryID {
                LibraryDetailView(bundleIdentifier: identifier)
            } else {
                EmptyStateView(
                    icon: "square.stack",
                    title: "Select an app",
                    message: "Pick an app from the list to see its details, updates, and actions.")
            }
        }
    }

    /// Importer, refresh report, and import notice — identical in
    /// both containers.
    private func libraryChrome(_ base: AnyView) -> AnyView {
        AnyView(
            base
            .alert(
                "Import",
                isPresented: Binding(
                    get: { environment.importStatus != nil },
                    set: { if !$0 { environment.importStatus = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(environment.importStatus ?? "")
            }
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [.archive, .data],
                allowsMultipleSelection: false
            ) { result in
                guard case .success(let urls) = result, let url = urls.first else { return }
                Task { await environment.importSelection(from: url) }
            }
            .alert(
                "Refresh",
                isPresented: Binding(
                    get: { refreshReport != nil },
                    set: { if !$0 { refreshReport = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(refreshReport ?? "")
            }
            .alert(
                "Batch signing",
                isPresented: Binding(
                    get: { batchNotice != nil },
                    set: { if !$0 { batchNotice = nil } }
                )
            ) {
                Button("OK", role: .cancel) { batchNotice = nil }
            } message: {
                Text(batchNotice ?? "")
            }
        )
    }

    private var libraryHeader: some View {
        StoreRootBar(title: "Library") {
            HStack(spacing: 0) {
                Button {
                    showDownloads = true
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "arrow.down.circle")
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                        if downloadStore.activeCount > 0 {
                            Text("\(downloadStore.activeCount)")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(4)
                                .background(Theme.accent, in: Capsule())
                                .offset(x: 5, y: -2)
                        }
                    }
                }
                .accessibilityLabel("Downloads, \(downloadStore.activeCount) active")
                libraryMenu
            }
        }
    }

    private var libraryMenu: some View {
        Menu {
            Button {
                isSelectingBatch.toggle()
                if !isSelectingBatch { selectedBatchIDs.removeAll() }
            } label: {
                Label(
                    isSelectingBatch ? "Cancel app selection" : "Select apps",
                    systemImage: isSelectingBatch ? "xmark.circle" : "checkmark.circle")
            }
            if isSelectingBatch {
                Button {
                    Task { await signSelectedApps() }
                } label: {
                    Label(
                        "Sign & export \(selectedBatchIDs.count)",
                        systemImage: "signature")
                }
                .disabled(selectedBatchIDs.isEmpty)
            }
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
                ForEach(StoreConfiguration.LibrarySort.allCases, id: \.self) { sort in
                    Text(sort.displayName).tag(sort)
                }
            } label: {
                Label("Sort", systemImage: "arrow.up.arrow.down")
            }
        } label: {
            Image(systemName: "plus.circle")
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Library actions")
    }

    /// The list column: identical content in both containers; only
    /// the row interaction differs (push vs selection).
    private func rowsList(presentsDetail: Bool) -> some View {
        Group {
            if libraryStore.entries.isEmpty && environment.activeImports.isEmpty
                && libraryStore.persistenceError == nil
            {
                EmptyStateView(
                    icon: "square.stack",
                    title: "Nothing here yet",
                    message:
                        "Import an IPA or TIPA from Files, or install something from Store. Imported packages are inspected before anything is signed."
                )
            } else {
                VStack(spacing: 0) {
                    filterBar
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            if let persistenceError = libraryStore.persistenceError {
                                Label(persistenceError, systemImage: "exclamationmark.triangle.fill")
                                    .font(.footnote)
                                    .foregroundStyle(Theme.danger)
                                    .cardStyle()
                            }
                            if !environment.activeImports.isEmpty {
                                ForEach(environment.activeImports) { controller in
                                    LibraryImportProgressRow(controller: controller)
                                }
                            }
                            if !libraryStore.updatesAvailable.isEmpty && selectedFilter == .all {
                                updatesBanner
                            }
                            if sortedEntries.isEmpty && environment.activeImports.isEmpty {
                                ContentUnavailableView(
                                    selectedFilter == .smart ? "Nothing needs attention" : "No matching apps",
                                    systemImage: selectedFilter == .updates ? "arrow.down.circle" : "square.stack",
                                    description: Text("Choose another Library view or add an app to continue."))
                            } else {
                                ForEach(sortedEntries) { entry in
                                    entryRow(entry, presentsDetail: presentsDetail)
                                }
                            }
                        }
                        .padding()
                    }
                }
            }
        }
        .refreshable {
            await sourceStore.refreshCatalogFromCache()
            libraryStore.checkForUpdates(
                catalog: sourceStore.catalog,
                hasUsableIdentity: environment.signingStore.hasUsableIdentity)
        }
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(LibraryListFilter.allCases) { filter in
                    Button {
                        selectedFilter = filter
                    } label: {
                        Label(filter.title, systemImage: filter.systemImage)
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(
                                selectedFilter == filter
                                    ? Theme.accent.opacity(0.16)
                                    : Theme.cardBackground,
                                in: Capsule())
                            .foregroundStyle(
                                selectedFilter == filter ? Theme.accent : Color.primary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selectedFilter == filter ? .isSelected : [])
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
    }

    @ViewBuilder
    private func entryRow(_ entry: LibraryEntry, presentsDetail: Bool) -> some View {
        if isSelectingBatch {
            Button {
                if !selectedBatchIDs.insert(entry.bundleIdentifier).inserted {
                    selectedBatchIDs.remove(entry.bundleIdentifier)
                }
            } label: {
                HStack(spacing: 10) {
                    Image(
                        systemName: selectedBatchIDs.contains(entry.bundleIdentifier)
                            ? "checkmark.circle.fill" : "circle"
                    )
                    .foregroundStyle(
                        selectedBatchIDs.contains(entry.bundleIdentifier)
                            ? Theme.accent : Color.secondary)
                    LibraryRow(entry: entry)
                }
            }
            .buttonStyle(.plain)
        } else {
            Button {
                selectedLibraryID = entry.bundleIdentifier
                showLibraryDetail = presentsDetail
            } label: {
                LibraryRow(entry: entry)
            }
            .buttonStyle(.plain)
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
                libraryStore.checkForUpdates(
                    catalog: sourceStore.catalog,
                    hasUsableIdentity: environment.signingStore.hasUsableIdentity)
            }
            .font(.subheadline)
        }
        .cardStyle()
    }

    /// Submits selected local packages to the existing serial install queue.
    /// The queue supplies the established validation, signing, verification,
    /// cancellation, retry, and export lifecycles for each row.
    private func signSelectedApps() async {
        guard !selectedBatchIDs.isEmpty else { return }
        let workspace = AppEnvironment.workspaceDirectory.standardizedFileURL
            .resolvingSymlinksInPath()
        let options = environment.packageOptionsStore
        var queued = 0
        var rejected: [String] = []
        let selected = libraryStore.entries
            .filter { selectedBatchIDs.contains($0.bundleIdentifier) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        for entry in selected {
            guard let packageURL = entry.packageURL,
                packageURL.isFileURL,
                ["ipa", "tipa"].contains(packageURL.pathExtension.lowercased()),
                let values = try? packageURL.resourceValues(
                    forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                values.isRegularFile == true, values.isSymbolicLink != true
            else {
                rejected.append(entry.name)
                continue
            }
            let resolved = packageURL.standardizedFileURL.resolvingSymlinksInPath()
            guard resolved.path.hasPrefix(workspace.path + "/") else {
                rejected.append(entry.name)
                continue
            }
            let request = InstallRequest(
                source: .local(resolved),
                channel: .export,
                workspaceDirectory: workspace,
                deviceUDID: UserDefaults.standard.string(forKey: "deviceUDID"),
                edits: options.installEdits,
                injections: options.injections,
                injectionOptions: options.injectionOptions,
                appGroups: options.installAppGroups)
            await downloadStore.startInstall(request, title: "Batch · \(entry.name)")
            queued += 1
        }

        selectedBatchIDs.removeAll()
        isSelectingBatch = false
        var message = "Queued \(queued) app\(queued == 1 ? "" : "s") in the existing serial signing pipeline."
        if !rejected.isEmpty {
            message +=
                " Skipped \(rejected.count) without a safe local IPA/TIPA: "
                + rejected.joined(separator: ", ") + "."
        }
        batchNotice = message
    }

    private func refreshAll() async {
        await sourceStore.refreshCatalogFromCache()
        libraryStore.checkForUpdates(
            catalog: sourceStore.catalog,
            hasUsableIdentity: environment.signingStore.hasUsableIdentity)
        let report =
            "Checked \(libraryStore.entries.count) apps. " + "\(libraryStore.updatesAvailable.count) updates, "
            + "\(libraryStore.needsRefresh.count) need a profile refresh."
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
                    libraryStore.skipUpdate(
                        bundleIdentifier: entry.bundleIdentifier,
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
    @EnvironmentObject private var settingsStore: SettingsStore
    @State private var confirmDelete = false
    @State private var inspection: AppBundleInfo?
    @State private var readiness: RefreshReadiness?
    @Environment(\.scenePhase) private var scenePhase

    private var entry: LibraryEntry? {
        libraryStore.entries.first { $0.bundleIdentifier == bundleIdentifier }
    }

    /// Reads the kept package once so inspection, profile coverage,
    /// and refresh readiness can all speak about the real bundle.
    private func loadInspection() {
        recomputeReadiness()
        guard inspection == nil, let url = entry?.packageURL else { return }
        inspection = libraryStore.inspectPackage(at: url)
    }

    /// Collects the package, identity, and profile ingredients into the
    /// shared verdict type.
    private func recomputeReadiness() {
        guard let entry else {
            readiness = RefreshReadiness(status: .needsPackage)
            return
        }
        let profile = signingStore.matchingProfiles(covering: entry.bundleIdentifier).first
        readiness = RefreshReadiness.evaluate(
            hasPackage: entry.packageURL != nil,
            hasIdentity: !signingStore.identities.isEmpty,
            profile: profile)
    }

    /// What the kept package's executable says: architectures,
    /// encryption state, and any linked tweak libraries.
    @ViewBuilder
    private func inspectionSection(_ info: AppBundleInfo) -> some View {
        Section("Inspection") {
            if let archs = info.architectures, !archs.isEmpty {
                LabeledContent("Architectures") {
                    HStack(spacing: 4) {
                        ForEach(archs, id: \.self) { arch in
                            Text(arch)
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    Theme.accent.opacity(0.15),
                                    in: Capsule())
                        }
                    }
                }
            }
            if let encrypted = info.isEncrypted {
                LabeledContent("Encryption") {
                    Text(encrypted ? "FairPlay encrypted" : "decrypted")
                        .font(.subheadline)
                        .foregroundStyle(encrypted ? Theme.warning : Theme.success)
                }
            }
            if let linked = info.linkedLibraries, !linked.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Linked libraries")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(linked.prefix(8), id: \.self) { path in
                        Text(path)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    if linked.count > 8 {
                        Text("and \(linked.count - 8) more…")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            if info.architectures == nil && info.isEncrypted == nil
                && info.linkedLibraries == nil
            {
                Text("Executable facts are unavailable for this package.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Whether every bundle the package signs would be covered by an
    /// imported profile — the app and each extension, checked against
    /// the wildcard or exact identifier each profile grants.
    private var provisioningCoverageSection: some View {
        Section("Provisioning coverage") {
            let targets = coverageTargets()
            if signingStore.profiles.isEmpty {
                Text("Import a provisioning profile to check coverage.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(targets, id: \.identifier) { target in
                    HStack {
                        Image(
                            systemName: target.covered
                                ? "checkmark.circle.fill" : "xmark.circle.fill"
                        )
                        .foregroundStyle(
                            target.covered
                                ? Theme.success : Theme.danger)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(target.label)
                                .font(.subheadline)
                            Text(target.identifier)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        if let profile = target.coveringProfile {
                            Text(profile.name)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                }
            }
        }
    }

    private struct CoverageTarget {
        let label: String
        let identifier: String
        let covered: Bool
        let coveringProfile: ProvisioningProfile?
    }

    private func coverageTargets() -> [CoverageTarget] {
        var identifiers: [(String, String)] = [("App", bundleIdentifier)]
        if let inspection {
            identifiers += inspection.extensions.map {
                ("Extension", $0.bundleIdentifier)
            }
        }
        return identifiers.map { label, identifier in
            let profile = signingStore.profiles.first {
                $0.covers(bundleIdentifier: identifier)
            }
            return CoverageTarget(
                label: label, identifier: identifier,
                covered: profile != nil,
                coveringProfile: profile)
        }
    }

    /// How ready a refresh is, phrased as the next thing to do.
    private var refreshReadinessSection: some View {
        Section("Refresh") {
            if let readiness {
                Label {
                    Text(readiness.summary)
                        .font(.footnote)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(
                        systemName: readiness.isReady
                            ? "checkmark.circle.fill"
                            : "arrow.triangle.2.circlepath"
                    )
                    .foregroundStyle(readiness.isReady ? Theme.success : Theme.warning)
                }
            } else {
                Text("Checking refresh readiness…")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    var body: some View {
        Group {
            if let entry {
                List {
                    Section(entry.name) {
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
                            let profiles = signingStore.matchingProfiles(covering: bundleIdentifier)
                            if profiles.isEmpty {
                                Text("Import a profile covering this app to refresh it.")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            } else {
                                LabeledContent(
                                    "Renewable profiles",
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
                    if let inspection {
                        inspectionSection(inspection)
                    }
                    provisioningCoverageSection
                    refreshReadinessSection
                    Section {
                        Button("Remove from library", role: .destructive) {
                            confirmDelete = true
                        }
                    }
                }
                .onAppear(perform: loadInspection)
                .onChange(of: scenePhase) { _, phase in
                    guard phase == .active,
                        settingsStore.configuration.expiryRecheckOnActive
                    else { return }
                    recomputeReadiness()
                }
                .confirmationDialog(
                    "Remove \(entry.name)?",
                    isPresented: $confirmDelete, titleVisibility: .visible
                ) {
                    Button("Remove", role: .destructive) {
                        libraryStore.remove(bundleIdentifier: bundleIdentifier)
                    }
                } message: {
                    Text("The package stays in Files; only KagiStore's record is removed.")
                }
            } else {
                EmptyStateView(
                    icon: "questionmark.circle",
                    title: "Not found",
                    message: "This entry is no longer in the library.")
            }
        }
    }
}
