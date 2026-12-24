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
    @EnvironmentObject private var signingStore: SigningStore
    @EnvironmentObject private var settingsStore: SettingsStore

    @State private var showImporter = false
    @State private var showDownloads = false
    @State private var showUpdates = false
    @State private var downloadActivityID: String?
    @State private var showLibraryDetail = false
    @State private var packageComparisonURL: URL?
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

    private var hasActionableSelectedBatchEntry: Bool {
        libraryStore.entries.contains { entry in
            selectedBatchIDs.contains(entry.bundleIdentifier)
                && signingStore.hasProfileForSigning(bundleIdentifier: entry.bundleIdentifier)
                && safeLocalPackageURL(for: entry) != nil
        }
    }

    private func safeLocalPackageURL(for entry: LibraryEntry) -> URL? {
        guard let packageURL = entry.packageURL,
            packageURL.isFileURL,
            ["ipa", "tipa"].contains(packageURL.pathExtension.lowercased()),
            let values = try? packageURL.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
            values.isRegularFile == true, values.isSymbolicLink != true
        else { return nil }
        let workspace = AppEnvironment.workspaceDirectory.standardizedFileURL
            .resolvingSymlinksInPath()
        let resolved = packageURL.standardizedFileURL.resolvingSymlinksInPath()
        return resolved.path.hasPrefix(workspace.path + "/") ? resolved : nil
    }

    var body: some View {
        Group {
            if sizeClass == .regular {
                librarySplit
            } else {
                libraryCompact
            }
        }
        .sheet(isPresented: $showDownloads, onDismiss: {
            downloadActivityID = nil
        }) {
            AnyView(DownloadsView(initialActivityID: downloadActivityID))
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
        .sheet(isPresented: $showUpdates) {
            NavigationStack { UpdatesView() }
        }
        .sheet(isPresented: Binding(
            get: { packageComparisonURL != nil },
            set: { if !$0 { packageComparisonURL = nil } })) {
                NavigationStack {
                    IPAInspectionView(packageURL: packageComparisonURL)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("Done") { packageComparisonURL = nil }
                            }
                        }
                }
            }
        .onAppear {
            libraryStore.checkForUpdates(catalog: sourceStore.catalog)
            openPendingDownloads()
            openPendingLibraryDetail()
        }
        .onChange(of: environment.pendingDownloadsOpen) { _, open in
            guard open else { return }
            openPendingDownloads()
        }
        .onChange(of: environment.pendingLibraryDetail) { _, identifier in
            guard identifier != nil else { return }
            openPendingLibraryDetail()
        }
        .onChange(of: libraryStore.revision) { _, _ in
            openPendingLibraryDetail()
        }
        .onChange(of: sourceStore.catalogRevision) { _, _ in
            libraryStore.checkForUpdates(catalog: sourceStore.catalog)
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
            VStack(spacing: 0) {
                libraryHeader
                SourceRefreshBanner()
                    .padding(.horizontal)
                rowsList(presentsDetail: true)
            }
            .screenBackground()
        )
    }

    /// Regular width (iPad): a plain two-column layout avoids adding a
    /// second navigation graph beneath the root tab controller.
    private var librarySplit: some View {
        libraryChrome(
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
            .screenBackground()
        )
    }

    private var splitDetail: some View {
        Group {
            if let identifier = selectedLibraryID {
                LibraryDetailView(bundleIdentifier: identifier)
            } else {
                EmptyStateView(
                    icon: "square.stack",
                    title: "Select an app",
                    message: "Pick an app from the list to see its details, updates, and actions.")
            }
        }
        .background(Theme.backdrop)
    }

    /// Importer, refresh report, and import notice — identical in
    /// both containers.
    private func libraryChrome<Content: View>(_ base: Content) -> some View {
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
                .disabled(
                    selectedBatchIDs.isEmpty || !signingStore.hasUsableIdentity
                        || !hasActionableSelectedBatchEntry)
                if !signingStore.hasUsableIdentity {
                    Text("Import a usable signing identity before queueing signing work.")
                } else if !selectedBatchIDs.isEmpty && !hasActionableSelectedBatchEntry {
                    Text("Select an app with a safe local IPA/TIPA and a valid covering profile.")
                }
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
                && environment.durableExtractionSessions.isEmpty
                && environment.archivePreparationProgress.isEmpty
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
                    List {
                        if let persistenceError = libraryStore.persistenceError {
                            Label(persistenceError, systemImage: "exclamationmark.triangle.fill")
                                .font(.footnote)
                                .foregroundStyle(Theme.danger)
                                .cardStyle()
                        }
                        DurableExtractionSessionsSection(finishZIPImportsInLibrary: true)
                        ForEach(environment.activeImports) { controller in
                            LibraryImportProgressRow(controller: controller)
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
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                    .refreshable {
                        await sourceStore.refreshCatalogFromCache()
                        libraryStore.checkForUpdates(catalog: sourceStore.catalog)
                    }
                }
            }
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
                LibraryRow(
                    entry: entry,
                    canComparePackage: safeLocalPackageURL(for: entry) != nil,
                    onComparePackage: { openPackageComparison(for: entry) })
            }
            .buttonStyle(.plain)
            .swipeActions(edge: .leading, allowsFullSwipe: false) {
                Button {
                    libraryStore.toggleFavorite(bundleIdentifier: entry.bundleIdentifier)
                } label: {
                    Label(
                        entry.isFavorite ? "Unfavorite" : "Favorite",
                        systemImage: entry.isFavorite ? "star.slash" : "star")
                }
                .tint(Theme.accent)
                Button {
                    libraryStore.togglePinned(bundleIdentifier: entry.bundleIdentifier)
                } label: {
                    Label(entry.isPinned ? "Unpin" : "Pin", systemImage: "pin")
                }
                .tint(Theme.accentSoft)
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button {
                    selectedLibraryID = entry.bundleIdentifier
                    showLibraryDetail = presentsDetail
                } label: {
                    Label("Details", systemImage: "info.circle")
                }
                .tint(Theme.accent)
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
            Button("Review") { showUpdates = true }
                .font(.subheadline.weight(.medium))
            Button("Refresh cache") {
                Task {
                    await sourceStore.refreshCatalogFromCache()
                    libraryStore.checkForUpdates(catalog: sourceStore.catalog)
                }
            }
            .font(.caption)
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
        var missingSigningInputs: [String] = []
        let selected = libraryStore.entries
            .filter { selectedBatchIDs.contains($0.bundleIdentifier) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        for entry in selected {
            guard signingStore.hasUsableIdentity,
                signingStore.hasProfileForSigning(
                    bundleIdentifier: entry.bundleIdentifier)
            else {
                missingSigningInputs.append(entry.name)
                continue
            }
            guard let resolved = safeLocalPackageURL(for: entry) else {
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
                appGroups: options.installAppGroups,
                entitlementOverrides: options.installEntitlementOverrides,
                expectedBundleIdentifier: entry.bundleIdentifier,
                expectedVersion: entry.versionString)
            await downloadStore.startInstall(
                request,
                title: "Batch · \(entry.name)",
                sourceProvenance: entry.sourceProvenance)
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
        if !missingSigningInputs.isEmpty {
            message +=
                " Skipped \(missingSigningInputs.count) without a usable identity and valid covering profile: "
                + missingSigningInputs.joined(separator: ", ") + "."
        }
        batchNotice = message
    }

    private func openPendingDownloads() {
        guard environment.pendingDownloadsOpen else { return }
        downloadActivityID = environment.pendingDownloadActivityID
        environment.pendingDownloadActivityID = nil
        environment.pendingDownloadsOpen = false
        showDownloads = true
    }

    private func openPendingLibraryDetail() {
        guard let identifier = environment.pendingLibraryDetail else { return }
        Task { @MainActor in
            await Task.yield()
            guard environment.pendingLibraryDetail == identifier,
                libraryStore.entries.contains(where: { $0.bundleIdentifier == identifier })
            else { return }
            selectedLibraryID = identifier
            showLibraryDetail = true
            environment.pendingLibraryDetail = nil
        }
    }

    private func openPackageComparison(for entry: LibraryEntry) {
        guard let packageURL = safeLocalPackageURL(for: entry) else { return }
        packageComparisonURL = packageURL
    }

    private func refreshAll() async {
        await sourceStore.refreshCatalogFromCache()
        libraryStore.checkForUpdates(catalog: sourceStore.catalog)
        let report =
            "Checked \(libraryStore.entries.count) apps. " + "\(libraryStore.updatesAvailable.count) updates, "
            + "\(libraryStore.needsRefresh.count) need a profile refresh."
        refreshReport = report
    }
}

/// Row for one library entry.
struct LibraryRow: View {
    let entry: LibraryEntry
    var canComparePackage = false
    var onComparePackage: () -> Void = {}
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
                    if entry.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(Theme.accent)
                    }
                    if entry.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.caption2)
                            .foregroundStyle(Theme.accent)
                    }
                }
                Text("\(entry.bundleIdentifier) · Package \(entry.versionString)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let installedVersion = entry.installedVersionString,
                    entry.packageURL != nil, installedVersion != entry.versionString
                {
                    Text("Installed version \(installedVersion)")
                        .font(.caption2)
                        .foregroundStyle(Theme.success)
                        .lineLimit(1)
                }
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
            if canComparePackage {
                Button(action: onComparePackage) {
                    Label("Compare with Library packages", systemImage: "arrow.left.arrow.right")
                }
            }
            Button {
                libraryStore.toggleFavorite(bundleIdentifier: entry.bundleIdentifier)
            } label: {
                Label(
                    entry.isFavorite ? "Remove favorite" : "Add to favorites",
                    systemImage: entry.isFavorite ? "star.slash" : "star")
            }
            Button {
                libraryStore.togglePinned(bundleIdentifier: entry.bundleIdentifier)
            } label: {
                Label(
                    entry.isPinned ? "Unpin app" : "Pin app",
                    systemImage: entry.isPinned ? "pin.slash" : "pin")
            }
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
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var sourceStore: SourceStore
    @EnvironmentObject private var downloadStore: DownloadStore
    @EnvironmentObject private var packageOptionsStore: PackageOptionsStore
    @EnvironmentObject private var signingStore: SigningStore
    @EnvironmentObject private var settingsStore: SettingsStore
    @State private var confirmDelete = false
    @State private var confirmPackageReplacement = false
    @State private var showingReplacementImporter = false
    @State private var replacementMessage: String?
    @State private var showIPAInspector = false
    @State private var showPackageEditor = false
    @State private var showPackageOptions = false
    @State private var updateActionMessage: String?
    @State private var inspection: AppBundleInfo?
    @State private var compatibilityPassportReport: IPAInspectionReport?
    @State private var packageIntegrity: IPAPackageIntegrityValidator.Result?
    @State private var readiness: RefreshReadiness?
    @Environment(\.scenePhase) private var scenePhase

    private var entry: LibraryEntry? {
        libraryStore.entries.first { $0.bundleIdentifier == bundleIdentifier }
    }

    private var latestSigningHistory: SigningHistoryRecord? {
        downloadStore.signingHistory.first {
            $0.bundleIdentifier == bundleIdentifier
        }
    }

    private var availableUpdateCandidates: [UpdateDiscovery.Candidate] {
        guard let entry else { return [] }
        let candidates = UpdateDiscovery.candidates(
            bundleIdentifier: bundleIdentifier,
            currentVersion: entry.updateComparisonVersion.rawValue,
            catalog: sourceStore.catalog).candidates.filter { candidate in
                guard let skipped = entry.skippedVersion else { return true }
                return candidate.version.parsedVersion != VersionNumber(skipped)
            }
        return UpdateDiscovery.latestCandidatesByChannel(candidates)
    }

    private var hasSigningInputs: Bool {
        signingStore.hasUsableIdentity
            && signingStore.hasProfileForSigning(bundleIdentifier: bundleIdentifier)
    }

    private var signingPrerequisiteText: String? {
        if !signingStore.hasUsableIdentity {
            return "Import a usable signing identity in Profile → Certificates to enable signing."
        }
        if !signingStore.hasProfileForSigning(bundleIdentifier: bundleIdentifier) {
            return "Import a valid provisioning profile for this bundle and identity in Profile → Certificates."
        }
        return nil
    }

    private func startLibraryPackageDelivery(
        _ entry: LibraryEntry, channel: InstallRequest.Channel
    ) {
        guard hasSigningInputs, let packageURL = entry.packageURL,
            packageURL.isFileURL,
            ["ipa", "tipa"].contains(packageURL.pathExtension.lowercased()),
            let values = try? packageURL.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
            values.isRegularFile == true, values.isSymbolicLink != true
        else { return }
        let workspace = AppEnvironment.workspaceDirectory.standardizedFileURL
            .resolvingSymlinksInPath()
        let resolved = packageURL.standardizedFileURL.resolvingSymlinksInPath()
        guard resolved.path.hasPrefix(workspace.path + "/") else { return }
        let request = InstallRequest(
            source: .local(resolved),
            channel: channel,
            workspaceDirectory: workspace,
            deviceUDID: UserDefaults.standard.string(forKey: "deviceUDID"),
            edits: packageOptionsStore.installEdits,
            injections: packageOptionsStore.injections,
            injectionOptions: packageOptionsStore.injectionOptions,
            appGroups: packageOptionsStore.installAppGroups,
            entitlementOverrides: packageOptionsStore.installEntitlementOverrides,
            expectedBundleIdentifier: entry.bundleIdentifier,
            expectedVersion: entry.versionString,
            displayNameOverride: entry.name)
        Task {
            await downloadStore.startInstall(
                request,
                title: entry.name,
                idempotencyKey: "library-package:\(entry.bundleIdentifier):\(channel.rawValue)",
                sourceProvenance: entry.sourceProvenance)
        }
    }

    private func refreshedUpdateCandidate(
        _ candidate: UpdateDiscovery.Candidate
    ) -> UpdateDiscovery.Candidate? {
        guard let entry else { return nil }
        let refreshed = UpdateDiscovery.candidates(
            bundleIdentifier: entry.bundleIdentifier,
            currentVersion: entry.updateComparisonVersion.rawValue,
            catalog: sourceStore.catalog)
            .candidates.first { candidateToRefresh in
                candidateToRefresh.id == candidate.id
                    && (entry.skippedVersion.map {
                        candidateToRefresh.version.parsedVersion != VersionNumber($0)
                    } ?? true)
            }
        guard let refreshed, refreshed.link != nil, refreshed.publication != nil,
            refreshed.version.parsedVersion.isValid,
            refreshed.version.parsedVersion > entry.updateComparisonVersion
        else { return nil }
        return refreshed
    }

    private func updateProvenance(
        for candidate: UpdateDiscovery.Candidate
    ) -> LibraryEntry.SourceProvenance? {
        guard let publication = candidate.publication else { return nil }
        return LibraryEntry.SourceProvenance(
            feedID: publication.source.id,
            appRecordID: publication.app.bundleIdentifier,
            version: publication.version.versionString,
            linkID: publication.linkID)
    }

    private func startUpdate(_ candidate: UpdateDiscovery.Candidate) {
        guard let entry, let refreshed = refreshedUpdateCandidate(candidate),
            let link = refreshed.link,
            let provenance = updateProvenance(for: refreshed),
            let publication = refreshed.publication
        else {
            updateActionMessage = "This source candidate changed or is no longer newer than the known package/device version. Refresh sources, review the available versions, and choose again."
            return
        }
        Task {
            await downloadStore.enqueueDownload(
                url: link.url,
                title: "Update · \(entry.name) · \(refreshed.version.versionString)",
                expectedChecksum: link.checksum,
                expectedSize: link.size,
                releaseChannel: refreshed.channelLabel,
                libraryOrigin: .source(publication.source.id),
                librarySourceProvenance: provenance,
                expectedBundleIdentifier: entry.bundleIdentifier,
                expectedVersion: refreshed.version.versionString)
        }
    }

    private func startUpdateDelivery(
        _ candidate: UpdateDiscovery.Candidate,
        channel: InstallRequest.Channel
    ) {
        guard hasSigningInputs, let entry,
            let refreshed = refreshedUpdateCandidate(candidate),
            let link = refreshed.link,
            let provenance = updateProvenance(for: refreshed)
        else {
            updateActionMessage = "The selected source candidate changed, is no longer newer, or signing prerequisites are unavailable. Refresh and review the release, then verify signing inputs in Profile."
            return
        }
        let request = InstallRequest(
            source: .remote(link.url),
            channel: channel,
            workspaceDirectory: AppEnvironment.workspaceDirectory,
            deviceUDID: UserDefaults.standard.string(forKey: "deviceUDID"),
            edits: packageOptionsStore.installEdits,
            injections: packageOptionsStore.injections,
            injectionOptions: packageOptionsStore.injectionOptions,
            appGroups: packageOptionsStore.installAppGroups,
            entitlementOverrides: packageOptionsStore.installEntitlementOverrides,
            expectedChecksum: link.checksum,
            expectedSize: link.size,
            expectedBundleIdentifier: entry.bundleIdentifier,
            expectedVersion: refreshed.version.versionString)
        Task {
            await downloadStore.startInstall(
                request,
                title: "Update · \(entry.name) · \(refreshed.version.versionString)",
                idempotencyKey: "library-update:\(entry.bundleIdentifier):\(refreshed.id):\(channel.rawValue)",
                sourceProvenance: provenance)
        }
    }

    /// Reads the kept package once so inspection, profile coverage,
    /// and refresh readiness can all speak about the real bundle.
    private func loadInspection() async {
        recomputeReadiness()
        guard let url = entry?.packageURL else { return }
        if inspection == nil {
            inspection = await libraryStore.inspectPackageInBackground(at: url)
        }
        if compatibilityPassportReport == nil {
            compatibilityPassportReport = await Task.detached(priority: .utility) {
                try? IPAInspectionService().inspect(url)
            }.value
        }
        if packageIntegrity == nil {
            packageIntegrity = await IPAPackageIntegrityValidator().validateInBackground(url)
        }
    }

    @ViewBuilder
    private func packageIntegritySection(_ url: URL) -> some View {
        Section("Package Integrity") {
            if let result = packageIntegrity {
                let title: String = switch result.status {
                case .valid: "Validated"
                case .warnings: "Inspected with warnings"
                case .blocked: "Validation blocked"
                case .unavailable: "Validation unavailable"
                }
                Label(title, systemImage: result.status == .valid ? "checkmark.shield" : "exclamationmark.shield")
                    .foregroundStyle(result.status == .valid ? Theme.success : Theme.warning)
                if result.archiveMembersVerified {
                    Label("Local headers, expanded bounds, and member CRCs verified", systemImage: "checkmark.circle")
                        .font(.caption)
                        .foregroundStyle(Theme.success)
                } else {
                    Label("Full archive member verification unavailable", systemImage: "exclamationmark.circle")
                        .font(.caption)
                        .foregroundStyle(Theme.warning)
                }
                if let report = result.inspection {
                    LabeledContent("Archive entries", value: "\(report.archiveEntryCount)")
                    LabeledContent("Nested extensions", value: "\(report.extensionInventory.count)")
                    LabeledContent("Frameworks", value: "\(report.frameworkInventory.count)")
                    LabeledContent("Architectures (static)", value: report.architectures.isEmpty ? "Unavailable" : report.architectures.joined(separator: ", "))
                    LabeledContent("Declared minimum OS", value: report.minimumOSVersion ?? "Unavailable")
                    LabeledContent("Main executable", value: report.executableSignatureSlotDetected == true ? "Signature slot detected; authenticity not established" : "Not verified")
                    if let profile = report.embeddedProfile {
                        LabeledContent("Embedded profile", value: profile.signatureVerified ? "Signature parsed and verified" : "Unverified signature")
                        LabeledContent("Profile covers app ID", value: profile.coversMainBundle ? "Declared match" : "No declared match")
                    } else {
                        LabeledContent("Embedded profile", value: "Unavailable or absent")
                    }
                    ForEach(report.extensionInventory, id: \.bundleIdentifier) { ext in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ext.bundleIdentifier).font(.caption.weight(.medium))
                            Text("\(ext.architectures?.joined(separator: ", ") ?? "Architecture unavailable") · minimum OS \(ext.minimumOSVersion ?? "unavailable")")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    ForEach(report.compatibilityFindings, id: \.id) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.message).font(.caption)
                            Text(item.recommendation).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    Text("Static inspection is not runtime compatibility or signature authenticity proof.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(result.findings) { finding in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(finding.message).font(.footnote)
                        Text(finding.remediation).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Button("Open detailed package inspection") { showIPAInspector = true }
                if result.status == .blocked || result.status == .unavailable {
                    Text("Signing and package import remain subject to the strict validation and signing gates.")
                        .font(.caption)
                        .foregroundStyle(Theme.warning)
                }
            } else {
                Label("Validation unavailable", systemImage: "exclamationmark.shield")
                    .foregroundStyle(Theme.warning)
                Text("Required package validation has not completed; no success status is shown.")
                    .font(.footnote)
            }
        }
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

    private func deliveryExplanation(
        _ status: SigningHistoryRecord.DeliveryStatus?
    ) -> String {
        switch status {
        case .some(.exported):
            "A signed IPA was exported. It has not been confirmed installed."
        case .some(.otaHandoffAccepted):
            "iOS accepted the OTA handoff; installation is not confirmed."
        case .some(.deviceInstallRequested):
            "A device install request is pending authoritative confirmation."
        case .some(.deviceInstallConfirmed):
            "The device reported this installation as confirmed."
        case .some(.signedArtifact):
            "A signed artifact exists without a delivery receipt."
        case .some(.failed):
            "Delivery failed or did not produce a receipt."
        case .some(.cancelled):
            "The delivery attempt was cancelled."
        case .some(.interrupted):
            "The operation was interrupted and was not replayed automatically."
        case .some(.notStarted), .none:
            "No delivery receipt was recorded."
        }
    }

    var body: some View {
        Group {
            if let entry {
                List {
                    Section(entry.name) {
                        LabeledContent("Name", value: entry.name)
                        LabeledContent("Bundle ID", value: entry.bundleIdentifier)
                        LabeledContent("Package version", value: entry.versionString)
                        if let installedVersion = entry.installedVersionString {
                            LabeledContent("Installed version", value: installedVersion)
                        }
                        LabeledContent("Status", value: entry.status.rawValue)
                    }
                    if let latestSigningHistory {
                        Section("Latest signing & delivery") {
                            LabeledContent(
                                "Signing",
                                value: latestSigningHistory.outcome.rawValue.capitalized)
                            LabeledContent(
                                "Delivery",
                                value: latestSigningHistory.deliveryStatus?.displayName ?? "No receipt")
                            LabeledContent("Recorded", value: latestSigningHistory.signedAt.formatted(date: .abbreviated, time: .shortened))
                            if let provenance = latestSigningHistory.sourceProvenance {
                                LabeledContent(
                                    "Source publication",
                                    value: "\(provenance.feedID.host ?? "feed") · \(provenance.appRecordID) · \(provenance.version)")
                            }
                            Text(deliveryExplanation(latestSigningHistory.deliveryStatus))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            if let failure = latestSigningHistory.failureReason {
                                Text(failure)
                                    .font(.footnote)
                                    .foregroundStyle(Theme.warning)
                            }
                            if let recovery = latestSigningHistory.recoverySuggestion {
                                Text(recovery)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    Section("Organization") {
                        Button {
                            libraryStore.toggleFavorite(bundleIdentifier: bundleIdentifier)
                        } label: {
                            Label(
                                entry.isFavorite ? "Remove from favorites" : "Add to favorites",
                                systemImage: entry.isFavorite ? "star.slash" : "star")
                        }
                        Button {
                            libraryStore.togglePinned(bundleIdentifier: bundleIdentifier)
                        } label: {
                            Label(
                                entry.isPinned ? "Unpin app" : "Pin app",
                                systemImage: entry.isPinned ? "pin.slash" : "pin")
                        }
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
                    if let packageURL = entry?.packageURL {
                        packageIntegritySection(packageURL)
                    }
                    if !entry.packageLineage.isEmpty {
                        Section("Package provenance & history") {
                            ForEach(Array(entry.packageLineage.reversed().prefix(25))) { event in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(event.operation.rawValue.capitalized)
                                        .font(.subheadline.weight(.medium))
                                    Text(event.recordedAt.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption).foregroundStyle(.secondary)
                                    Text("Package SHA-256 · \(event.packageSHA256)")
                                        .font(.caption2.monospaced()).textSelection(.enabled)
                                    if let parent = event.parentSHA256 {
                                        Text("Parent SHA-256 · \(parent)")
                                            .font(.caption2.monospaced()).textSelection(.enabled)
                                    }
                                    if let source = event.sourceProvenance {
                                        Text("Feed \(source.feedID.absoluteString) · app \(source.appRecordID) · version \(source.version) · link \(source.linkID)")
                                            .font(.caption2).textSelection(.enabled)
                                    }
                                }.padding(.vertical, 3)
                            }
                            Text("History is limited to the latest 100 recorded events. Provenance identifies publication metadata; it is not proof of publisher identity or package authenticity.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if let inspection {
                        inspectionSection(inspection)
                    }
                    if let compatibilityPassportReport {
                        CompatibilityPassportSection(
                            report: compatibilityPassportReport,
                            packageURL: entry.packageURL,
                            publisher: sourceStore.catalog.entry(bundleIdentifier: entry.bundleIdentifier)?.app.developerName)
                    }
                    provisioningCoverageSection
                    refreshReadinessSection
                    if entry.packageURL != nil {
                        Section("Package actions") {
                            if let packageURL = entry.packageURL {
                                NavigationLink {
                                    SigningPreparationSummaryView(
                                        packageURL: packageURL,
                                        expectedBundleIdentifier: entry.bundleIdentifier,
                                        sourceOrigin: entry.origin,
                                        sourceProvenance: entry.sourceProvenance)
                                } label: {
                                    Label("Signing preparation summary", systemImage: "checklist")
                                }
                            }
                            Button {
                                showIPAInspector = true
                            } label: {
                                Label("Inspect or compare package", systemImage: "doc.viewfinder")
                            }
                            Text("IPA Inspector can compare this retained package with other retained Library packages or a multi-file selection.")
                                .font(.caption).foregroundStyle(.secondary)
                            if let packageURL = entry.packageURL,
                                ["ipa", "tipa"].contains(packageURL.pathExtension.lowercased()) {
                                Button(role: .destructive) {
                                    confirmPackageReplacement = true
                                } label: {
                                    Label("Replace retained package…", systemImage: "arrow.triangle.2.circlepath")
                                }
                                Text("Replacement requires explicit confirmation, matching bundle identity, full package validation, and a successful Library-index save. The previous retained archive is kept until that transaction succeeds.")
                                    .font(.caption).foregroundStyle(.secondary)
                                Button {
                                    showPackageEditor = true
                                } label: {
                                    Label("Edit package copy", systemImage: "pencil.and.list.clipboard")
                                }
                                Text("Edits are made in an isolated copy. The Library archive and its inspection results remain unchanged; each export is revalidated before signing handoff.")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            Button {
                                showPackageOptions = true
                            } label: {
                                Label("Configure package edits", systemImage: "slider.horizontal.3")
                            }
                            Button {
                                startLibraryPackageDelivery(entry, channel: .export)
                            } label: {
                                Label("Sign & Export IPA", systemImage: "square.and.arrow.down")
                            }
                            .disabled(!hasSigningInputs)
                            Button {
                                startLibraryPackageDelivery(entry, channel: .ota)
                            } label: {
                                Label("Sign & OTA Handoff", systemImage: "arrow.up.forward.app")
                            }
                            .disabled(!hasSigningInputs)
                            Text("Neither export nor OTA handoff confirms device installation.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            if let signingPrerequisiteText {
                                Text(signingPrerequisiteText)
                                    .font(.footnote)
                                    .foregroundStyle(Theme.warning)
                            }
                        }
                    }
                    if entry.hasUpdate {
                        Section("Available updates") {
                            if availableUpdateCandidates.isEmpty {
                                Text("Source release metadata changed. Refresh sources to recompute update availability.")
                                    .font(.footnote)
                                    .foregroundStyle(Theme.warning)
                            } else {
                                ForEach(availableUpdateCandidates) { candidate in
                                    VStack(alignment: .leading, spacing: 7) {
                                        HStack {
                                            Text("\(candidate.version.versionString) · \(candidate.channelLabel)")
                                                .font(.subheadline.weight(.semibold))
                                            Spacer()
                                            if let released = candidate.version.date {
                                                Text(released.formatted(date: .abbreviated, time: .omitted))
                                                    .font(.caption2).foregroundStyle(.secondary)
                                            }
                                        }
                                        LabeledContent(
                                            "Source",
                                            value: "\(candidate.source.name) · \(candidate.source.id.host ?? "publisher feed") · \(candidate.recordLabel)")
                                        if let link = candidate.link {
                                            let size = link.size.map { Theme.byteCount($0) } ?? "size unavailable"
                                            LabeledContent(
                                                "Package metadata",
                                                value: "\(size) · \(link.checksum == nil ? "no source digest" : "source SHA-256 published")")
                                        }
                                        if let notes = candidate.version.localizedDescription {
                                            Text(notes).font(.footnote).foregroundStyle(.secondary)
                                        }
                                        if candidate.link != nil {
                                            Button {
                                                startUpdate(candidate)
                                            } label: {
                                                Label("Download this update", systemImage: "arrow.down.circle")
                                            }
                                            if hasSigningInputs {
                                                Button {
                                                    startUpdateDelivery(candidate, channel: .export)
                                                } label: {
                                                    Label("Sign & Export Update", systemImage: "square.and.arrow.down")
                                                }
                                                Button {
                                                    startUpdateDelivery(candidate, channel: .ota)
                                                } label: {
                                                    Label("Sign & OTA Handoff", systemImage: "arrow.up.forward.app")
                                                }
                                                Text("Export creates a signed file; OTA opens an iOS handoff. Neither action confirms installation or replaces the retained Library package.")
                                                    .font(.caption2).foregroundStyle(.secondary)
                                            } else if let signingPrerequisiteText {
                                                Text(signingPrerequisiteText)
                                                    .font(.footnote).foregroundStyle(Theme.warning)
                                            }
                                        } else {
                                            Text("This release has no HTTPS device package link.")
                                                .font(.footnote).foregroundStyle(Theme.warning)
                                        }
                                        Text("Transfer goes to Downloads. The inspected IPA must match this bundle and version before Library publication; no retained package is replaced automatically.")
                                            .font(.caption2).foregroundStyle(.secondary)
                                    }
                                    .padding(.vertical, 4)
                                }
                            }
                        }
                    }
                    Section {
                        Button("Remove from library", role: .destructive) {
                            confirmDelete = true
                        }
                    }
                }
                .task(id: entry?.packageURL) {
                    inspection = nil
                    compatibilityPassportReport = nil
                    packageIntegrity = nil
                    await loadInspection()
                }
                .confirmationDialog(
                    "Replace the retained package for \(entry.name)?",
                    isPresented: $confirmPackageReplacement,
                    titleVisibility: .visible
                ) {
                    Button("Choose replacement IPA/TIPA", role: .destructive) {
                        showingReplacementImporter = true
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("The selected package must match \(entry.bundleIdentifier). The old archive is preserved unless validation and index persistence both succeed.")
                }
                .fileImporter(
                    isPresented: $showingReplacementImporter,
                    allowedContentTypes: [.data], allowsMultipleSelection: false
                ) { result in
                    guard case .success(let urls) = result, let url = urls.first else { return }
                    Task {
                        replacementMessage = await environment.replaceLibraryPackage(
                            bundleIdentifier: bundleIdentifier, from: url)
                            ?? "Replacement completed. The new package passed validation and was committed; the previous package was retired afterward."
                    }
                }
                .alert("Package replacement", isPresented: Binding(
                    get: { replacementMessage != nil },
                    set: { if !$0 { replacementMessage = nil } })) {
                        Button("OK", role: .cancel) { replacementMessage = nil }
                    } message: {
                        Text(replacementMessage ?? "")
                    }
                .sheet(isPresented: $showIPAInspector) {
                    NavigationStack {
                        IPAInspectionView(packageURL: entry?.packageURL)
                    }
                }
                .sheet(isPresented: $showPackageEditor) {
                    if let packageURL = entry?.packageURL {
                        PackageEditWorkflowView(
                            sourceURL: packageURL,
                            libraryBundleIdentifier: entry.bundleIdentifier)
                            .environmentObject(downloadStore)
                            .environmentObject(libraryStore)
                            .environmentObject(packageOptionsStore)
                    }
                }
                .sheet(isPresented: $showPackageOptions) {
                    PackageOptionsSheet()
                }
                .alert("Update candidate changed", isPresented: Binding(
                    get: { updateActionMessage != nil },
                    set: { if !$0 { updateActionMessage = nil } })) {
                        Button("OK", role: .cancel) { updateActionMessage = nil }
                    } message: {
                        Text(updateActionMessage ?? "")
                    }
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
                    Button("Remove record only") {
                        libraryStore.remove(bundleIdentifier: bundleIdentifier)
                    }
                    if entry.packageURL != nil {
                        Button("Remove and delete managed package", role: .destructive) {
                            libraryStore.remove(
                                bundleIdentifier: bundleIdentifier,
                                deleteManagedPackage: true)
                        }
                    }
                } message: {
                    Text("Deleting a package only removes a regular IPA/TIPA inside KagiStore's managed Imports folder. Other Files locations are never deleted.")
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
