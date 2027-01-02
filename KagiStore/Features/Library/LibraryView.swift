//
//  LibraryView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import SwiftUI
import KagiStoreKit
import UniformTypeIdentifiers

/// The local library: imported and installed apps, expiry, updates.
struct LibraryView: View {
    private struct BatchReplacementPreview: Identifiable {
        let entry: LibraryEntry
        let sourceURL: URL
        let candidateReport: IPAInspectionReport
        let candidateSHA256: String
        let existingSHA256: String
        let validationStatus: IPAPackageIntegrityValidator.Status
        let validationDiagnostics: [String]
        let assessment: PackageConflictAnalyzer.ReplacementAssessment
        let comparison: PackageComparison?
        var canProceed: Bool { assessment.canContinueToConfirmation && comparison != nil }
        var id: String { entry.bundleIdentifier }
    }

    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var sourceStore: SourceStore
    @EnvironmentObject private var downloadStore: DownloadStore
    @EnvironmentObject private var signingStore: SigningStore
    @EnvironmentObject private var settingsStore: SettingsStore

    @State private var appNotes: [String: String] = [:]
    @State private var noteTarget: AppNoteTarget?
    @State private var noteNotice: String?
    /// Created in `.task`, because the notes file lives under a main-actor-isolated
    /// workspace path and a stored default would have to reach for it at init.
    @State private var appNoteStore: AppNoteStore?

    @State private var headerProgress: CGFloat = 0
    @State private var showQuickImport = false
    @State private var showUniversalImporter = false
    @State private var universalNotice: String?
    @State private var showJITTools = false
    @State private var showContainers = false
    @State private var showImporter = false
    @State private var showDownloads = false
    @State private var showUpdates = false
    @State private var downloadActivityID: String?
    @State private var showLibraryDetail = false
    @State private var showLibraryManagement = false
    @State private var packageComparisonURLs: [URL]?
    @State private var batchShareURLs: [URL]?
    @State private var confirmBatchRemoval = false
    @State private var batchValidationTask: Task<Void, Never>?
    @State private var batchValidationProgress: (completed: Int, total: Int)?
    @State private var batchValidationResults: [PackageBatchValidationService.ItemResult] = []
    @State private var batchCancelledIDs: [String] = []
    @State private var batchRemovalResults: [LibraryStore.BatchRemovalResult] = []
    @State private var showBatchReplacementImporter = false
    @State private var confirmBatchReplacement = false
    @State private var preparingBatchReplacement = false
    @State private var batchReplacementPreparationTask: Task<Void, Never>?
    @State private var batchReplacementTask: Task<Void, Never>?
    @State private var batchReplacementProgress: (completed: Int, total: Int)?
    @State private var pendingBatchReplacements: [BatchReplacementPreview] = []
    @State private var replacementScopedURLs: Set<URL> = []
    @State private var batchReplacementResults: [String] = []
    @State private var refreshReport: String?
    @State private var selectedLibraryID: String?
    @State private var isSelectingBatch = false
    @State private var selectedBatchIDs: Set<String> = []
    @State private var batchNotice: String?
    // Restore the user's Library view per scene. Raw-value decoding is
    // deliberately defensive so removed/renamed filters fall back to All.
    @SceneStorage("library.filter") private var storedFilter = LibraryListFilter.all.rawValue
    @SceneStorage("library.search") private var searchText = ""

    private var selectedFilter: LibraryListFilter {
        get { LibraryListFilter(rawValue: storedFilter) ?? .all }
        set { storedFilter = newValue.rawValue }
    }
    @State private var sortedEntries: [LibraryEntry] = []
    @State private var completedSortTaskID: String?
    @State private var sortDay = Calendar.current.startOfDay(for: Date())

    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase

    private var normalizedSearchText: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var sortTaskID: String {
        "\(libraryStore.revision)|\(settingsStore.configuration.librarySort.rawValue)|\(selectedFilter.rawValue)|\(normalizedSearchText)|\(sortDay.timeIntervalSince1970)"
    }

    private var isListPending: Bool { completedSortTaskID != sortTaskID }

    private func refreshSortDay() {
        let today = Calendar.current.startOfDay(for: Date())
        if sortDay != today { sortDay = today }
    }

    private var selectedBatchEntries: [LibraryEntry] {
        libraryStore.entries.filter { selectedBatchIDs.contains($0.bundleIdentifier) }
    }

    private var selectedBatchPackageURLs: [URL] {
        Array(selectedBatchEntries.compactMap { safeLocalPackageURL(for: $0) }.prefix(64))
    }

    private var localPackageEntries: [LibraryEntry] {
        libraryStore.entries.filter { safeLocalPackageURL(for: $0) != nil }
            .sorted { $0.bundleIdentifier < $1.bundleIdentifier }
    }

    private var libraryPackageURLsForConflictReview: [URL] {
        Array(localPackageEntries.prefix(16).compactMap { safeLocalPackageURL(for: $0) })
    }

    private var retryableBatchIDs: [String] {
        batchValidationResults.filter { $0.outcome == .failed }.map(\.id).sorted()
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

    /// Re-downloads the exact source publication that produced an offloaded
    /// package. It never substitutes the newest version or a different publisher.
    private func redownloadOffloadedPackage(for entry: LibraryEntry) {
        guard entry.isOffloaded, let provenance = entry.sourceProvenance else {
            batchNotice =
                "This package was imported from Files or has no stable source provenance. Re-import the original IPA to restore it."
            return
        }
        let matches = sourceStore.catalog.publications(
            bundleIdentifier: entry.bundleIdentifier,
            versionString: provenance.version
        )
        .filter { $0.source.id == provenance.feedID && $0.linkID == provenance.linkID }
        guard matches.count == 1, let publication = matches.first else {
            batchNotice =
                "The exact original source publication is not currently available. Refresh that source or re-import the original IPA; KagiStore will not substitute another release."
            return
        }
        Task {
            let refusal = await downloadStore.enqueueDownload(
                url: publication.link.url,
                title: "Restore · \(entry.name) · \(provenance.version)",
                expectedChecksum: publication.link.checksum,
                expectedSize: publication.link.size,
                releaseChannel: publication.version.channel,
                libraryOrigin: .source(publication.source.id),
                librarySourceProvenance: provenance,
                expectedBundleIdentifier: entry.bundleIdentifier,
                expectedVersion: provenance.version)
            batchNotice =
                refusal?.detail
                ?? "Re-downloading the exact retained source version for \(entry.name)."
        }
    }

    var body: some View {
        // Two smaller chains instead of one. With every sheet, importer,
        // dialog and lifecycle handler in a single expression the type checker
        // gave up ("unable to type-check this expression in reasonable time"),
        // and the split costs nothing: presentation first, then dialogs and
        // lifecycle, in the same order as before.
        libraryLifecycle(
            libraryPresentations(
                Group {
                    if sizeClass == .regular {
                        librarySplit
                    } else {
                        libraryCompact
                    }
                })
        )
        .storeNavigation(title: "Library") { libraryToolbar }
    }

    /// Every sheet the Library raises. The stores are re-injected at each
    /// boundary so a screen that reads one cannot trap.
    private func libraryPresentations<Content: View>(_ content: Content) -> some View {
        content
            .sheet(
                isPresented: $showDownloads,
                onDismiss: {
                    downloadActivityID = nil
                }
            ) {
                AnyView(DownloadsView(initialActivityID: downloadActivityID))
                    .kagiEnvironment()
            }
            .sheet(
                isPresented: $showLibraryDetail,
                onDismiss: {
                    selectedLibraryID = nil
                }
            ) {
                // A `Group` because the stores are injected on the presented view:
                // `.kagiEnvironment()` after an `if` statement would apply to the
                // statement, not to what it built.
                Group {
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
                .kagiEnvironment()
            }
            .sheet(item: $noteTarget) { target in
                AppNoteSheet(
                    target: target,
                    initialText: appNotes[target.bundleIdentifier] ?? ""
                ) { text in
                    saveNote(text, for: target)
                }
                .kagiEnvironment()
            }
            .task {
                guard appNoteStore == nil else { return }
                let store = AppNoteStore(fileURL: AppNoteTarget.fileURL)
                appNoteStore = store
                appNotes = await store.allNotes()
                pruneNotesIfLibraryLoaded()
            }

            .alert(
                "Note",
                isPresented: Binding(
                    get: { noteNotice != nil },
                    set: { if !$0 { noteNotice = nil } })
            ) {
                Button("OK", role: .cancel) { noteNotice = nil }
            } message: {
                Text(noteNotice ?? "")
            }
            .sheet(isPresented: $showUpdates) {
                NavigationStack { UpdatesView() }
                    .kagiEnvironment()
            }
            .sheet(isPresented: $showLibraryManagement) {
                NavigationStack {
                    LibraryManagementView(manager: environment.libraryManagementStore)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("Done") { showLibraryManagement = false }
                            }
                        }
                }
                .kagiEnvironment()
            }
            .sheet(
                isPresented: Binding(
                    get: { packageComparisonURLs != nil },
                    set: { if !$0 { packageComparisonURLs = nil } })
            ) {
                NavigationStack {
                    IPAInspectionView(packageURLs: packageComparisonURLs ?? [])
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("Done") { packageComparisonURLs = nil }
                            }
                        }
                }
                .kagiEnvironment()
            }
            .sheet(
                isPresented: Binding(
                    get: { batchShareURLs != nil },
                    set: { if !$0 { batchShareURLs = nil } })
            ) {
                if let batchShareURLs {
                    ShareSheet(items: batchShareURLs)
                }
            }
            .fileImporter(
                isPresented: $showBatchReplacementImporter,
                allowedContentTypes: [.data], allowsMultipleSelection: true
            ) { result in
                guard case .success(let urls) = result,
                    batchReplacementPreparationTask == nil
                else { return }
                batchReplacementPreparationTask = Task { @MainActor in
                    await prepareBatchReplacements(from: urls)
                    if Task.isCancelled { releaseReplacementSecurityScopes() }
                    batchReplacementPreparationTask = nil
                }
            }
    }

    /// Replacement and removal dialogs, scene phases, and store observers.
    private func libraryLifecycle<Content: View>(_ content: Content) -> some View {
        content
            .confirmationDialog(
                "Replace validated selected package(s)?",
                isPresented: $confirmBatchReplacement, titleVisibility: .visible
            ) {
                Button("Replace eligible packages", role: .destructive) {
                    Task { await commitBatchReplacements() }
                }
                .disabled(!pendingBatchReplacements.contains(where: { $0.canProceed }))
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(
                    "\(pendingBatchReplacements.filter { $0.canProceed }.count) package(s) will be individually revalidated and committed. Any failure leaves that app's current package in place; earlier successful items remain committed. Package history and provenance are retained. The active item completes before cancellation takes effect.\n\(pendingBatchReplacements.filter { $0.canProceed }.map { "\($0.entry.name): \($0.entry.versionString) → \($0.candidateReport.version)" }.joined(separator: "; "))"
                )
            }
            .confirmationDialog(
                "Remove selected apps from Library?",
                isPresented: $confirmBatchRemoval, titleVisibility: .visible
            ) {
                Button("Remove selected records", role: .destructive) {
                    batchRemovalResults = libraryStore.removeBatch(
                        bundleIdentifiers: selectedBatchIDs.sorted())
                    selectedBatchIDs.removeAll()
                    isSelectingBatch = false
                    let succeeded = batchRemovalResults.filter { $0.status == .succeeded }.count
                    let failed = batchRemovalResults.filter { $0.status == .failed }.count
                    let skipped = batchRemovalResults.filter { $0.status == .skipped }.count
                    batchNotice =
                        "Batch removal: \(succeeded) removed, \(failed) failed, \(skipped) skipped. Package files were preserved; review item-level results before retrying."
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(
                    "This removes up to 64 selected Library records after one atomic index save. Package files are not deleted. Completed signing or installation jobs are not cancelled."
                )
            }
            .onDisappear {
                batchValidationTask?.cancel()
                batchReplacementPreparationTask?.cancel()
                batchReplacementTask?.cancel()
                if batchReplacementPreparationTask == nil && batchReplacementTask == nil {
                    releaseReplacementSecurityScopes()
                }
            }
            .onAppear {
                refreshSortDay()
                libraryStore.checkForUpdates(catalog: sourceStore.catalog)
                openPendingDownloads()
                openPendingLibraryDetail()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { refreshSortDay() }
            }
            .onChange(of: selectedFilter) { _, _ in refreshSortDay() }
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
                if libraryStore.entries.isEmpty { searchText = "" }
                pruneNotesIfLibraryLoaded()
                Task { await environment.libraryManagementStore.refresh(entries: libraryStore.entries) }
            }
            .onChange(of: sourceStore.catalogRevision) { _, _ in
                libraryStore.checkForUpdates(catalog: sourceStore.catalog)
            }
            .task(id: sortTaskID) {
                let taskID = sortTaskID
                if !normalizedSearchText.isEmpty {
                    do { try await Task.sleep(nanoseconds: 150_000_000) } catch { return }
                }
                let snapshot = libraryStore.entries
                let sorted = await LibraryListQueryService.shared.sortedEntries(
                    snapshot,
                    revision: libraryStore.revision,
                    sort: settingsStore.configuration.librarySort,
                    filter: selectedFilter,
                    query: normalizedSearchText)
                guard !Task.isCancelled, taskID == sortTaskID else { return }
                sortedEntries = sorted
                completedSortTaskID = taskID
            }
    }

    /// Compact width: rows select an entry and present its detail in a
    /// separate sheet instead of registering a stack-wide destination.
    private var libraryCompact: some View {
        libraryChrome(
            VStack(spacing: 0) {
                SourceRefreshBanner()
                    .padding(.horizontal)
                libraryQuickActions
                rowsList(presentsDetail: true)
                    .frame(maxHeight: .infinity, alignment: .top)
            }
            .screenBackground()
        )
        .packageImporter(isPresented: $showQuickImport)
        .fileImporter(
            isPresented: $showUniversalImporter,
            allowedContentTypes: PackageFileTypes.universal,
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                // The picker calls back outside the view's actor; the routing
                // touches stores, so it is taken back onto the main actor.
                Task { @MainActor in handleUniversalImport(url) }
            case .failure(let error):
                let message = error.localizedDescription
                Task { @MainActor in universalNotice = message }
            }
        }
        .alert(
            "Import",
            isPresented: Binding(
                get: { universalNotice != nil },
                set: { if !$0 { universalNotice = nil } })
        ) {
            Button("OK", role: .cancel) { universalNotice = nil }
        } message: {
            Text(universalNotice ?? "")
        }
        .sheet(isPresented: $showJITTools) {
            NavigationStack { JITToolsView() }
                .kagiEnvironment()
        }
        .sheet(isPresented: $showContainers) {
            NavigationStack { ContainersView() }
                .kagiEnvironment()
        }
    }

    /// Regular width (iPad): a plain two-column layout avoids adding a
    /// second navigation graph beneath the root tab controller.
    private var librarySplit: some View {
        libraryChrome(
            VStack(spacing: 0) {
                SourceRefreshBanner()
                    .padding(.horizontal)
                libraryQuickActions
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

    /// Certificates and profiles that would refuse a signature right now.
    private var certificatesNeedingReview: Int {
        let certificates = signingStore.identities.filter { identity in
            !CertificateProfileLifecycle.certificateStatus(
                CertificateProfileLifecycle.IdentityEvidence(identity: identity),
                revocation: signingStore.revocation[identity.stableReference],
                certificateDER: identity.certificateDER
            ).isUsable
        }.count
        let profiles = signingStore.profiles.filter {
            !CertificateProfileLifecycle.profileStatus($0).isUsable
        }.count
        return certificates + profiles
    }

    /// Sends one picked file to the subsystem that owns its type.
    ///
    /// The routing itself lives on the environment, because the shell's floating
    /// quick-action menu accepts the same files; this screen only has to show the
    /// notices it gets back.
    @MainActor
    private func handleUniversalImport(_ url: URL) {
        universalNotice = environment.routeUniversalImport(url)
    }

    /// Certificate health and the three actions a Library owner reaches for.
    private var libraryQuickActions: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                Button {
                    environment.profileRequest = ProfileSheetRequest(target: .certificates)
                } label: {
                    Label {
                        Text(
                            LocalizedStringKey(
                                certificatesNeedingReview == 0
                                    ? "Certificates healthy"
                                    : "\(certificatesNeedingReview) need review"))
                    } icon: {
                        Image(
                            systemName: certificatesNeedingReview == 0
                                ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                    }
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(
                        (certificatesNeedingReview == 0 ? Theme.success : Theme.warning).opacity(0.15),
                        in: Capsule()
                    )
                    .foregroundStyle(
                        certificatesNeedingReview == 0 ? Theme.success : Theme.warning)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens Certificates & Profiles")
                .accessibilityIdentifier("library.certificateHealth")

                quickAction("Refresh All", systemImage: "arrow.triangle.2.circlepath") {
                    Task {
                        await sourceStore.refreshCatalogFromCache()
                        libraryStore.checkForUpdates(catalog: sourceStore.catalog)
                    }
                }
                quickAction("JIT Tools", systemImage: "bolt.horizontal.circle") {
                    showJITTools = true
                }
                quickAction("LiveContainer", systemImage: "shippingbox") {
                    showContainers = true
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 4)
        }
    }

    private func quickAction(
        _ title: String, systemImage: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(LocalizedStringKey(title), systemImage: systemImage)
                .font(.footnote.weight(.medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Theme.cardBackground, in: Capsule())
                .foregroundStyle(Theme.accent)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("library.quick.\(title.lowercased().replacingOccurrences(of: " ", with: "-"))")
    }

    /// An empty Library is a starting point, not an error.
    private var libraryEmptyState: some View {
        StoreEditorialEmptyState(
            eyebrow: "Library",
            title: "Nothing here yet",
            message:
                "Import an IPA or TIPA from Files, or install something from a source. Every package is inspected before anything is signed.",
            systemImage: "tray.full.fill",
            actions: [
                .init(
                    id: "import", title: "Import IPA / TIPA", systemImage: "doc.badge.plus",
                    isProminent: true
                ) {
                    showQuickImport = true
                },
                .init(id: "add-source", title: "Add Source", systemImage: "square.stack.3d.up") {
                    environment.profileRequest = ProfileSheetRequest(target: .sources)
                },
                .init(id: "guided-setup", title: "Guided Setup", systemImage: "wand.and.stars") {
                    environment.guidedSetupRequested = true
                },
            ])
    }

    /// The Library's corner controls, as navigation-bar items: universal import
    /// on the left; downloads, the management menu and the account avatar on the
    /// right. The title itself belongs to the navigation bar now.
    @ToolbarContentBuilder
    private var libraryToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            StoreHeaderButton(
                systemImage: "square.and.arrow.down",
                accessibilityLabel: "Import a file",
                identifier: "library.universalImport"
            ) {
                showUniversalImporter = true
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button {
                showDownloads = true
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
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
            .accessibilityLabel(
                String(
                    format: NSLocalizedString("Downloads, %lld active", comment: ""),
                    downloadStore.activeCount)
            )
            .accessibilityIdentifier("library.downloads")
            libraryMenu
            StoreAvatarButton()
        }
    }

    private var libraryMenu: some View {
        Menu {
            Button {
                showLibraryManagement = true
            } label: {
                Label("Storage, lifecycle & operation history", systemImage: "externaldrive")
            }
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
                    startBatchValidation(selectedBatchEntries)
                } label: {
                    Label("Validate selected (\(selectedBatchIDs.count))", systemImage: "checkmark.shield")
                }
                .disabled(selectedBatchIDs.isEmpty || batchValidationTask != nil)
                Button {
                    guard selectedBatchPackageURLs.count >= 2 else { return }
                    packageComparisonURLs = Array(selectedBatchPackageURLs.prefix(16))
                } label: {
                    Label("Compare selected packages", systemImage: "arrow.left.arrow.right")
                }
                .disabled(selectedBatchPackageURLs.count < 2 || batchValidationTask != nil)
                Button {
                    batchShareURLs = selectedBatchPackageURLs
                    environment.libraryManagementStore.record(
                        .exportPackage,
                        outcome: .interrupted,
                        detail:
                            "Prepared the system share sheet for \(selectedBatchPackageURLs.count) retained package file(s). The share sheet does not report reliable destination completion; verify the exported files.",
                        retryEligible: true)
                    environment.libraryManagementStore.record(
                        .batchOperation,
                        outcome: .interrupted,
                        detail:
                            "Batch package export was handed to the system share sheet for \(selectedBatchPackageURLs.count) selected items; destination completion is unconfirmed.",
                        retryEligible: true)
                } label: {
                    Label("Export selected package files", systemImage: "square.and.arrow.up")
                }
                .disabled(selectedBatchPackageURLs.isEmpty)
                Button {
                    showBatchReplacementImporter = true
                } label: {
                    Label("Review replacements for selected apps…", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(
                    selectedBatchIDs.isEmpty || preparingBatchReplacement
                        || batchReplacementTask != nil || batchValidationTask != nil
                        || !pendingBatchReplacements.isEmpty)
                Button(role: .destructive) {
                    confirmBatchRemoval = true
                } label: {
                    Label("Remove selected from Library", systemImage: "trash")
                }
                .disabled(selectedBatchIDs.isEmpty || batchValidationTask != nil)
                if !retryableBatchIDs.isEmpty {
                    Button {
                        let entries = libraryStore.entries.filter { retryableBatchIDs.contains($0.bundleIdentifier) }
                        startBatchValidation(entries)
                    } label: {
                        Label("Retry failed validations (\(retryableBatchIDs.count))", systemImage: "arrow.clockwise")
                    }
                    .disabled(batchValidationTask != nil)
                }
                Button {
                    Task { await signSelectedApps() }
                } label: {
                    Label(
                        "Sign & export \(selectedBatchIDs.count)",
                        systemImage: "signature")
                }
                .disabled(
                    selectedBatchIDs.isEmpty || !signingStore.hasUsableIdentity
                        || !hasActionableSelectedBatchEntry || preparingBatchReplacement
                        || batchReplacementTask != nil)
                if !signingStore.hasUsableIdentity {
                    Text("Import a usable signing identity before queueing signing work.")
                } else if !selectedBatchIDs.isEmpty && !hasActionableSelectedBatchEntry {
                    Text("Select an app with a safe local IPA/TIPA and a valid covering profile.")
                }
            }
            if !libraryPackageURLsForConflictReview.isEmpty {
                Button {
                    packageComparisonURLs = Array(libraryPackageURLsForConflictReview.prefix(16))
                } label: {
                    Label("Review package conflicts (up to 16)", systemImage: "exclamationmark.triangle")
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
                    Text(LocalizedStringKey(sort.displayName)).tag(sort)
                }
            } label: {
                Label("Sort", systemImage: "arrow.up.arrow.down")
            }
        } label: {
            Image(systemName: "plus.circle")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(Theme.accent)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .accessibilityLabel("Library actions")
        .accessibilityIdentifier("library.actions")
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
                libraryEmptyState
            } else {
                VStack(spacing: 0) {
                    if !libraryStore.entries.isEmpty {
                        SearchBarView(
                            text: $searchText, placeholder: "Search Library by name, bundle ID, version, or signer",
                            accessibilityID: "library.search"
                        )
                        .padding(.horizontal)
                        .padding(.top, Theme.Spacing.xSmall)
                    }
                    filterBar
                    List {
                        if let persistenceError = libraryStore.persistenceError {
                            Label(persistenceError, systemImage: "exclamationmark.triangle.fill")
                                .font(.footnote)
                                .foregroundStyle(Theme.danger)
                                .cardStyle()
                        }
                        DurableExtractionSessionsSection(finishZIPImportsInLibrary: true)
                        if !libraryPackageURLsForConflictReview.isEmpty {
                            Section("Package conflict review") {
                                Text(
                                    "Inspect up to 16 retained IPA/TIPA packages for duplicate bundle identities, variants, hierarchy, dependency observations, provenance, and unavailable metadata."
                                )
                                .font(.caption).foregroundStyle(.secondary)
                                if localPackageEntries.count > 16 {
                                    Text(
                                        "Showing the first 16 of \(localPackageEntries.count) safe retained package records. Review later batches separately."
                                    )
                                    .font(.caption2).foregroundStyle(.secondary)
                                }
                                Button {
                                    packageComparisonURLs = libraryPackageURLsForConflictReview
                                } label: {
                                    Label(
                                        "Review conflicts (\(libraryPackageURLsForConflictReview.count) package(s))",
                                        systemImage: "exclamationmark.triangle")
                                }
                            }
                        }
                        if isSelectingBatch || batchValidationTask != nil
                            || !batchValidationResults.isEmpty || !batchRemovalResults.isEmpty
                            || !pendingBatchReplacements.isEmpty || preparingBatchReplacement
                            || batchReplacementTask != nil || !batchReplacementResults.isEmpty
                        {
                            batchOperationsSection
                        }
                        ForEach(environment.activeImports) { controller in
                            LibraryImportProgressRow(controller: controller)
                        }
                        if !libraryStore.updatesAvailable.isEmpty && selectedFilter == .all {
                            updatesBanner
                        }
                        if let explanation = selectedFilter.explanation {
                            Text(LocalizedStringKey(explanation))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .accessibilityIdentifier("library.filter.explanation")
                        }
                        if isListPending {
                            ProgressView(LocalizedStringKey(normalizedSearchText.isEmpty ? "Loading Library…" : "Searching Library…"))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, Theme.Spacing.section)
                                .accessibilityIdentifier("library.progress")
                        } else if sortedEntries.isEmpty && environment.activeImports.isEmpty {
                            ContentUnavailableView(
                                LocalizedStringKey(
                                    normalizedSearchText.isEmpty
                                        ? (selectedFilter.emptyTitle ?? "No matching apps") : "No matching apps"),
                                systemImage: normalizedSearchText.isEmpty
                                    ? (selectedFilter == .updates ? "arrow.down.circle" : "square.stack") : "magnifyingglass",
                                description: Text(
                                    LocalizedStringKey(
                                        normalizedSearchText.isEmpty
                                            ? "Choose another Library view or add an app to continue."
                                            : "Try a different name, bundle ID, version, or signer, or clear the search."))
                            )
                            .accessibilityIdentifier("library.empty")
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
                    .listRowInsets(
                        EdgeInsets(
                            top: Theme.Spacing.xSmall, leading: Theme.Layout.horizontalScreenInset, bottom: Theme.Spacing.xSmall,
                            trailing: Theme.Layout.horizontalScreenInset)
                    )
                    .contentMargins(.bottom, 76, for: .scrollContent)
                    .refreshable {
                        await sourceStore.refreshCatalogFromCache()
                        libraryStore.checkForUpdates(catalog: sourceStore.catalog)
                    }
                    .tracksStoreHeader($headerProgress, scrollSplit: $environment.rootScrollSplit)
                }
            }
        }
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Spacing.controlGap) {
                ForEach(LibraryListFilter.allCases) { filter in
                    Button {
                        storedFilter = filter.rawValue
                    } label: {
                        Label {
                            Text(LocalizedStringKey(filter.title))
                        } icon: {
                            Image(systemName: filter.systemImage)
                        }
                        .font(.subheadline.weight(selectedFilter == filter ? .semibold : .medium))
                        .padding(.horizontal, Theme.Spacing.medium)
                        .padding(.vertical, Theme.Spacing.small)
                        .background(
                            selectedFilter == filter ? Theme.tintSoft : Theme.cardBackground,
                            in: Capsule()
                        )
                        .foregroundStyle(selectedFilter == filter ? Theme.accent : Color.primary)
                        .frame(minHeight: Theme.Control.minimumHitTarget)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selectedFilter == filter ? .isSelected : [])
                    .accessibilityIdentifier("library.filter.\(filter.rawValue)")
                }
            }
            .padding(.horizontal, Theme.Layout.horizontalScreenInset)
            .padding(.vertical, Theme.Spacing.xSmall)
        }
    }

    @ViewBuilder
    private func entryRow(_ entry: LibraryEntry, presentsDetail: Bool) -> some View {
        if isSelectingBatch {
            Button {
                if selectedBatchIDs.contains(entry.bundleIdentifier) {
                    selectedBatchIDs.remove(entry.bundleIdentifier)
                } else if selectedBatchIDs.count < 64 {
                    selectedBatchIDs.insert(entry.bundleIdentifier)
                } else {
                    batchNotice = "Select up to 64 apps per batch operation."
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
                    LibraryRow(
                        entry: entry,
                        iconURL: LibraryIconResolver.url(for: entry, catalog: sourceStore.catalog),
                        note: appNotes[entry.bundleIdentifier] ?? "",
                        onEditNote: {
                            noteTarget = AppNoteTarget(
                                bundleIdentifier: entry.bundleIdentifier, appName: entry.name)
                        },
                        managementStore: environment.libraryManagementStore)
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("library.entry.\(entry.bundleIdentifier)")
            .accessibilityAddTraits(selectedBatchIDs.contains(entry.bundleIdentifier) ? .isSelected : [])
        } else {
            Button {
                selectedLibraryID = entry.bundleIdentifier
                showLibraryDetail = presentsDetail
            } label: {
                LibraryRow(
                    entry: entry,
                    iconURL: LibraryIconResolver.url(for: entry, catalog: sourceStore.catalog),
                    canComparePackage: safeLocalPackageURL(for: entry) != nil,
                    onComparePackage: { openPackageComparison(for: entry) },
                    note: appNotes[entry.bundleIdentifier] ?? "",
                    onEditNote: {
                        noteTarget = AppNoteTarget(
                            bundleIdentifier: entry.bundleIdentifier, appName: entry.name)
                    },
                    onOffload: {
                        if libraryStore.offloadPackage(bundleIdentifier: entry.bundleIdentifier) {
                            batchNotice = "\(entry.name) was offloaded. Its Library record and installed-device state were kept."
                        } else {
                            batchNotice = "The package could not be safely offloaded. Check active operations and Library diagnostics."
                        }
                    },
                    onRedownload: { redownloadOffloadedPackage(for: entry) },
                    managementStore: environment.libraryManagementStore)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("library.entry.\(entry.bundleIdentifier)")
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
            .contextMenu {
                Button {
                    selectedLibraryID = entry.bundleIdentifier
                    showLibraryDetail = presentsDetail
                } label: {
                    Label("App details", systemImage: "info.circle")
                }
                Button {
                    libraryStore.toggleFavorite(bundleIdentifier: entry.bundleIdentifier)
                } label: {
                    Label(
                        entry.isFavorite ? "Remove from Favorites" : "Add to Favorites",
                        systemImage: entry.isFavorite ? "star.slash" : "star")
                }
                Button {
                    libraryStore.togglePinned(bundleIdentifier: entry.bundleIdentifier)
                } label: {
                    Label(entry.isPinned ? "Unpin from top" : "Pin to top", systemImage: "pin")
                }
                if safeLocalPackageURL(for: entry) != nil {
                    Button {
                        openPackageComparison(for: entry)
                    } label: {
                        Label("Compare package", systemImage: "arrow.left.arrow.right")
                    }
                }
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
    private var batchOperationsSection: some View {
        Section("Batch package operations") {
            if isSelectingBatch {
                Text(
                    "Selected \(selectedBatchIDs.count) of up to 64 apps. Validation/removal/export are bounded to 64; comparison and replacement review use at most 16 safe local IPA/TIPA inputs per run."
                )
                .font(.caption).foregroundStyle(.secondary)
            }
            if let progress = batchValidationProgress {
                ProgressView(value: Double(progress.completed), total: Double(max(progress.total, 1))) {
                    Text("Validating \(progress.completed) of \(progress.total)")
                }
                Button("Cancel remaining validation", role: .destructive) {
                    batchValidationTask?.cancel()
                }
                .disabled(batchValidationTask == nil)
            }
            ForEach(batchValidationResults) { result in
                DisclosureGroup {
                    LabeledContent("Validator status", value: result.status.rawValue.capitalized)
                    if result.diagnostics.isEmpty {
                        Text("No package-level diagnostics were reported.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(Array(result.diagnostics.enumerated()), id: \.offset) { item in
                        Text(item.element).font(.caption).foregroundStyle(.secondary)
                    }
                } label: {
                    Label(
                        "\(result.id) · \(result.outcome.rawValue.capitalized) · \(result.findingCount) finding(s)",
                        systemImage: result.outcome == .succeeded ? "checkmark.circle" : "exclamationmark.circle"
                    )
                    .font(.footnote)
                    .foregroundStyle(result.outcome == .failed ? Theme.warning : .primary)
                }
            }
            if !batchCancelledIDs.isEmpty {
                Label(
                    "Cancelled before validation: \(batchCancelledIDs.joined(separator: ", "))",
                    systemImage: "pause.circle"
                )
                .font(.caption).foregroundStyle(.secondary)
                Button("Retry remaining cancelled items") {
                    let entries = libraryStore.entries.filter { batchCancelledIDs.contains($0.bundleIdentifier) }
                    batchCancelledIDs = []
                    startBatchValidation(entries)
                }
            }
            if preparingBatchReplacement {
                ProgressView("Inspecting replacement candidates before any Library mutation…")
                Button("Cancel replacement review", role: .cancel) {
                    batchReplacementPreparationTask?.cancel()
                }
                .disabled(batchReplacementPreparationTask == nil)
            }
            if let progress = batchReplacementProgress {
                ProgressView(value: Double(progress.completed), total: Double(max(progress.total, 1))) {
                    Text("Replacing \(progress.completed) of \(progress.total)")
                }
                Button("Cancel remaining replacements", role: .destructive) {
                    batchReplacementTask?.cancel()
                }
            }
            ForEach(pendingBatchReplacements) { preview in
                DisclosureGroup {
                    LabeledContent("Current version", value: preview.entry.versionString)
                    LabeledContent("Candidate version", value: preview.candidateReport.version)
                    LabeledContent("Current SHA-256", value: String(preview.existingSHA256.prefix(16)))
                    LabeledContent("Candidate SHA-256", value: String(preview.candidateSHA256.prefix(16)))
                    LabeledContent("Validator status", value: preview.validationStatus.rawValue.capitalized)
                    LabeledContent("Review state", value: preview.assessment.state.rawValue)
                    ForEach(Array(preview.validationDiagnostics.prefix(8).enumerated()), id: \.offset) { item in
                        Text(item.element).font(.caption2).foregroundStyle(.secondary)
                    }
                    if let comparison = preview.comparison {
                        LabeledContent("Package bytes", value: comparison.packageBytesIdentical ? "Identical" : "Different")
                        LabeledContent("Inspected executables", value: comparison.executableComparison.displayTitle)
                        ForEach(Array(comparison.metadataDifferences.prefix(16))) { difference in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(difference.field).font(.caption.weight(.semibold))
                                Text("Before · \(difference.left ?? "Unavailable")").font(.caption2)
                                Text("After · \(difference.right ?? "Unavailable")").font(.caption2)
                            }
                        }
                        ForEach(Array(comparison.componentDifferences.prefix(16))) { difference in
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(difference.change.rawValue.capitalized) · \(difference.category) · \(difference.path)")
                                    .font(.caption.weight(.semibold))
                                if let before = difference.leftSummary { Text("Before · \(before)").font(.caption2) }
                                if let after = difference.rightSummary { Text("After · \(after)").font(.caption2) }
                            }
                        }
                        if comparison.graphAnalysisIncomplete {
                            Label("Some before/after component evidence is unknown or bounded.", systemImage: "questionmark.circle")
                                .font(.caption).foregroundStyle(Theme.warning)
                        }
                    } else {
                        Label(
                            "Complete before/after comparison is unavailable; this candidate cannot be committed from this review.",
                            systemImage: "exclamationmark.triangle"
                        )
                        .font(.caption).foregroundStyle(Theme.warning)
                    }
                    ForEach(preview.assessment.findings) { finding in
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(finding.severity.rawValue.capitalized) · \(finding.certainty.rawValue) · \(finding.component)")
                                .font(.caption.weight(.semibold))
                            Text(finding.explanation).font(.caption)
                            Text(finding.recommendedAction).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    Text(
                        "The replacement changes the retained package bytes. Bundle identifiers, entitlements, profiles and signatures are never silently rewritten."
                    )
                    .font(.caption2).foregroundStyle(.secondary)
                } label: {
                    Label(
                        "Replacement preview · \(preview.entry.name) · \(preview.assessment.state.rawValue)",
                        systemImage: preview.assessment.state == .blocked ? "xmark.octagon" : "arrow.triangle.2.circlepath"
                    )
                    .font(.footnote)
                }
            }
            if pendingBatchReplacements.contains(where: { $0.canProceed }) {
                Button("Confirm replacement of eligible package(s)…", role: .destructive) {
                    confirmBatchReplacement = true
                }
            }
            if !pendingBatchReplacements.isEmpty {
                Button("Discard replacement review", role: .cancel) {
                    pendingBatchReplacements.removeAll()
                    releaseReplacementSecurityScopes()
                }
                .disabled(batchReplacementTask != nil || preparingBatchReplacement)
            }
            ForEach(Array(batchReplacementResults.enumerated()), id: \.offset) { item in
                Text(item.element).font(.caption).foregroundStyle(.secondary)
            }
            if !batchRemovalResults.isEmpty {
                ForEach(batchRemovalResults) { result in
                    Label(
                        "\(result.bundleIdentifier) · \(result.status.rawValue.capitalized)",
                        systemImage: result.status == .succeeded ? "checkmark.circle" : "exclamationmark.circle"
                    )
                    .font(.caption)
                    Text(result.detail).font(.caption2).foregroundStyle(.secondary)
                }
            }
            if isSelectingBatch, !retryableBatchIDs.isEmpty {
                Button("Retry failed validations (\(retryableBatchIDs.count))") {
                    let entries = libraryStore.entries.filter { retryableBatchIDs.contains($0.bundleIdentifier) }
                    startBatchValidation(entries)
                }
                .disabled(batchValidationTask != nil)
            }
        }
    }

    private func prepareBatchReplacements(from urls: [URL]) async {
        guard !preparingBatchReplacement, batchReplacementTask == nil else { return }
        preparingBatchReplacement = true
        pendingBatchReplacements = []
        batchReplacementResults = []
        var selected: [String: LibraryEntry] = [:]
        for entry in selectedBatchEntries where selected[entry.bundleIdentifier] == nil {
            selected[entry.bundleIdentifier] = entry
        }
        var matched = Set<String>()
        for sourceURL in urls.prefix(16) {
            guard !Task.isCancelled else {
                batchReplacementResults.append(
                    "Cancelled before reviewing remaining replacement candidates. No additional packages were inspected or changed.")
                break
            }
            guard ["ipa", "tipa"].contains(sourceURL.pathExtension.lowercased()), sourceURL.isFileURL else {
                batchReplacementResults.append("Skipped \(sourceURL.lastPathComponent): choose a regular IPA/TIPA.")
                continue
            }
            if sourceURL.startAccessingSecurityScopedResource() {
                replacementScopedURLs.insert(sourceURL)
            }
            guard
                let inputValues = try? sourceURL.resourceValues(
                    forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                inputValues.isRegularFile == true, inputValues.isSymbolicLink != true,
                let fileSize = inputValues.fileSize, fileSize >= 0, Int64(fileSize) <= 8_589_934_592
            else {
                batchReplacementResults.append(
                    "Skipped \(sourceURL.lastPathComponent): not a safe regular IPA/TIPA within the 8 GiB input limit.")
                continue
            }
            do {
                let candidateTask = Task.detached(priority: .utility) {
                    let report = try IPAInspectionService().inspect(sourceURL)
                    guard !Task.isCancelled else { throw CancellationError() }
                    let digest = try InstallPipeline.artifactSHA256(at: sourceURL).lowercased()
                    guard !Task.isCancelled else { throw CancellationError() }
                    let manifest = try? PackageAnalysisService.manifest(for: sourceURL, report: report)
                    guard !Task.isCancelled else { throw CancellationError() }
                    let validation = await IPAPackageIntegrityValidator().validateInBackground(sourceURL)
                    return (report, digest, manifest, validation)
                }
                let candidate = try await withTaskCancellationHandler {
                    try await candidateTask.value
                } onCancel: {
                    candidateTask.cancel()
                }
                guard !Task.isCancelled else {
                    batchReplacementResults.append(
                        "Cancelled after finishing the active candidate inspection. This candidate was not committed.")
                    break
                }
                guard let entry = selected[candidate.0.bundleIdentifier],
                    matched.insert(entry.bundleIdentifier).inserted,
                    let currentURL = safeLocalPackageURL(for: entry)
                else {
                    batchReplacementResults.append(
                        "Skipped \(sourceURL.lastPathComponent): package identity was not selected or was duplicated.")
                    continue
                }
                let currentTask = Task.detached(priority: .utility) {
                    let report = try IPAInspectionService().inspect(currentURL)
                    guard !Task.isCancelled else { throw CancellationError() }
                    let digest = try InstallPipeline.artifactSHA256(at: currentURL).lowercased()
                    guard !Task.isCancelled else { throw CancellationError() }
                    let manifest = try? PackageAnalysisService.manifest(for: currentURL, report: report)
                    return (report, digest, manifest)
                }
                let current = try await withTaskCancellationHandler {
                    try await currentTask.value
                } onCancel: {
                    currentTask.cancel()
                }
                if current.1.caseInsensitiveCompare(candidate.1) == .orderedSame {
                    batchReplacementResults.append(
                        "Skipped \(entry.bundleIdentifier): candidate bytes are already the retained package; no replacement was needed.")
                    continue
                }
                let currentEvidence = PackageConflictAnalyzer.PackageEvidence(
                    entry: entry, report: current.0, manifest: current.2,
                    verifiedFileSHA256: current.1, displayLabel: "Current · \(entry.name)")
                let candidateEvidence = PackageConflictAnalyzer.PackageEvidence(
                    report: candidate.0, manifest: candidate.2,
                    verifiedFileSHA256: candidate.1,
                    displayLabel: "Candidate · \(sourceURL.lastPathComponent)")
                let comparison = try? await PackageComparisonService.compareInBackground(
                    .init(
                        report: current.0, packageURL: currentURL,
                        sourceProvenance: entry.sourceProvenance, manifest: current.2),
                    .init(report: candidate.0, packageURL: sourceURL, manifest: candidate.2))
                guard !Task.isCancelled else {
                    batchReplacementResults.append("Cancelled after finishing the active package comparison. No replacement was committed.")
                    break
                }
                let assessment = PackageConflictAnalyzer.assessReplacement(
                    current: currentEvidence, candidate: candidateEvidence,
                    integrityStatus: candidate.3.status, comparison: comparison)
                pendingBatchReplacements.append(
                    BatchReplacementPreview(
                        entry: entry, sourceURL: sourceURL, candidateReport: candidate.0,
                        candidateSHA256: candidate.1, existingSHA256: current.1,
                        validationStatus: candidate.3.status,
                        validationDiagnostics: candidate.3.findings.map { "\($0.severity.rawValue): \($0.message) · \($0.remediation)" },
                        assessment: assessment, comparison: comparison))
            } catch {
                batchReplacementResults.append("Failed to inspect \(sourceURL.lastPathComponent): \(error.localizedDescription)")
            }
        }
        if !Task.isCancelled {
            for entry in selectedBatchEntries where !matched.contains(entry.bundleIdentifier) {
                batchReplacementResults.append(
                    "Skipped \(entry.bundleIdentifier): no unique selected replacement package matched this app.")
            }
        }
        if urls.count > 16 {
            batchReplacementResults.append("Only the first 16 replacement candidates were reviewed. Remaining files were not changed.")
        }
        preparingBatchReplacement = false
        if !pendingBatchReplacements.contains(where: \.canProceed) {
            releaseReplacementSecurityScopes()
        }
        if pendingBatchReplacements.isEmpty {
            batchNotice = "No replacement candidate passed identity and inspection review. Existing Library packages were unchanged."
        }
    }

    private func commitBatchReplacements() async {
        guard batchReplacementTask == nil else { return }
        let eligible = pendingBatchReplacements.filter(\.canProceed)
        guard !eligible.isEmpty else { return }
        batchReplacementResults.removeAll()
        batchReplacementProgress = (0, eligible.count)
        batchReplacementTask = Task { @MainActor in
            var completed = 0
            for preview in eligible {
                guard !Task.isCancelled else {
                    batchReplacementResults.append(
                        "Cancelled before replacing \(preview.entry.bundleIdentifier). This and later items remain unchanged.")
                    continue
                }
                if !replacementScopedURLs.contains(preview.sourceURL),
                    preview.sourceURL.startAccessingSecurityScopedResource()
                {
                    replacementScopedURLs.insert(preview.sourceURL)
                }
                let error = await environment.replaceLibraryPackage(
                    bundleIdentifier: preview.entry.bundleIdentifier,
                    from: preview.sourceURL,
                    expectedPackageSHA256: preview.candidateSHA256,
                    expectedExistingSHA256: preview.existingSHA256)
                if let error {
                    batchReplacementResults.append("Failed · \(preview.entry.bundleIdentifier): \(error)")
                } else {
                    batchReplacementResults.append(
                        "Succeeded · \(preview.entry.bundleIdentifier) replaced after revalidation; lineage remains recorded.")
                    pendingBatchReplacements.removeAll { $0.id == preview.id }
                }
                completed += 1
                batchReplacementProgress = (completed, eligible.count)
            }
            batchReplacementProgress = nil
            batchReplacementTask = nil
            if Task.isCancelled || !pendingBatchReplacements.contains(where: \.canProceed) {
                releaseReplacementSecurityScopes()
            }
            let succeededCount = batchReplacementResults.filter { $0.hasPrefix("Succeeded ·") }.count
            let failedCount = batchReplacementResults.filter { $0.hasPrefix("Failed ·") }.count
            environment.libraryManagementStore.record(
                .batchOperation,
                outcome: Task.isCancelled ? .cancelled : (failedCount == 0 ? .succeeded : .failed),
                detail:
                    "Batch replacement finished: \(succeededCount) succeeded, \(failedCount) failed, \(eligible.count - succeededCount - failedCount) cancelled or not applied.",
                retryEligible: failedCount > 0 || Task.isCancelled)
            if !batchReplacementResults.isEmpty {
                batchNotice =
                    "Batch replacement finished item by item. Completed items remain committed; failed or cancelled items keep their existing package and can be reviewed again."
            }
        }
    }

    private func releaseReplacementSecurityScopes() {
        replacementScopedURLs.forEach { $0.stopAccessingSecurityScopedResource() }
        replacementScopedURLs.removeAll()
    }

    private func startBatchValidation(_ entries: [LibraryEntry]) {
        guard batchValidationTask == nil else { return }
        let selected = Array(entries.prefix(64))
        let unavailable = selected.filter { safeLocalPackageURL(for: $0) == nil }.map {
            PackageBatchValidationService.ItemResult.skipped(
                $0.bundleIdentifier, reason: "No safe local retained IPA/TIPA is available.")
        }
        let items = selected.compactMap { entry -> PackageBatchValidationService.Item? in
            guard let url = safeLocalPackageURL(for: entry) else { return nil }
            return PackageBatchValidationService.Item(id: entry.bundleIdentifier, url: url)
        }
        guard !items.isEmpty else {
            batchValidationResults = unavailable
            batchNotice = "No selected package has a safe local IPA/TIPA to validate."
            return
        }
        batchValidationResults = unavailable
        batchCancelledIDs = []
        batchValidationProgress = (0, items.count)
        batchValidationTask = Task { @MainActor in
            let result = await PackageBatchValidationService.validate(items) { item, completed, total in
                if let index = batchValidationResults.firstIndex(where: { $0.id == item.id }) {
                    batchValidationResults[index] = item
                } else {
                    batchValidationResults.append(item)
                }
                batchValidationProgress = (completed, total)
            }
            for item in result.items where !batchValidationResults.contains(where: { $0.id == item.id }) {
                batchValidationResults.append(item)
            }
            for item in result.items where item.id != "batch-limit" {
                let operationOutcome: LibraryManagementStore.Outcome =
                    switch item.outcome {
                    case .succeeded: .succeeded
                    case .failed: .failed
                    case .skipped: .skipped
                    }
                environment.libraryManagementStore.record(
                    .validatePackage,
                    outcome: operationOutcome, packageIdentifier: item.id,
                    packageSHA256: item.packageSHA256,
                    detail: "Batch validation status \(item.status.rawValue). "
                        + item.diagnostics.prefix(4).joined(separator: " · "),
                    retryEligible: operationOutcome == .failed)
            }
            if result.cancelled {
                for identifier in result.remainingItemIDs {
                    environment.libraryManagementStore.record(
                        .validatePackage,
                        outcome: .cancelled, packageIdentifier: identifier,
                        detail: "Batch validation was cancelled before this item completed.", retryEligible: true)
                }
            }
            environment.libraryManagementStore.record(
                .batchOperation,
                outcome: result.cancelled ? .cancelled : (result.failed.isEmpty ? .succeeded : .failed),
                detail:
                    "Validated \(result.items.count) selected package result(s); \(result.failed.count) failed, \(result.skipped.count) skipped, \(result.remainingItemCount) remain.",
                retryEligible: result.cancelled || !result.failed.isEmpty)
            await environment.libraryManagementStore.refresh(entries: libraryStore.entries)
            batchCancelledIDs = result.cancelled ? result.remainingItemIDs : []
            batchValidationProgress = nil
            batchValidationTask = nil
            if result.cancelled {
                batchNotice =
                    "Validation cancelled. \(result.items.count) completed; \(result.remainingItemCount) remain available for retry. Completed package results were preserved."
            }
        }
    }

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
                entitlementOverrides: options.installEntitlementOverrides,
                workspaceDirectory: workspace,
                deviceUDID: InstallTargetResolver.deviceUDID(environment: environment),
                edits: options.installEdits,
                injections: options.injections(forBundleIdentifier: entry.bundleIdentifier),
                injectionOptions: options.injectionOptions,
                appGroups: options.installAppGroups,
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
        packageComparisonURLs = [packageURL]
    }

    private func refreshAll() async {
        await sourceStore.refreshCatalogFromCache()
        libraryStore.checkForUpdates(catalog: sourceStore.catalog)
        let report =
            "Checked \(libraryStore.entries.count) apps. " + "\(libraryStore.updatesAvailable.count) updates, "
            + "\(libraryStore.needsRefresh.count) need a profile refresh."
        refreshReport = report
    }

    /// Drops notes whose app is no longer in the library.
    ///
    /// Guarded on a non-empty library: an empty `entries` during launch means the
    /// library has not loaded yet, not that every app was removed, and pruning on
    /// that reading would delete every note the user has written.
    private func pruneNotesIfLibraryLoaded() {
        let identifiers = Set(libraryStore.entries.map(\.bundleIdentifier))
        guard !identifiers.isEmpty, let appNoteStore else { return }
        Task { @MainActor in
            do {
                _ = try await appNoteStore.prune(keeping: identifiers)
            } catch {
                noteNotice = error.localizedDescription
            }
            appNotes = await appNoteStore.allNotes()
        }
    }

    /// Writes a note and re-reads the index, so the row indicator reflects what
    /// the store actually kept rather than what the editor held.
    private func saveNote(_ text: String, for target: AppNoteTarget) {
        guard let appNoteStore else { return }
        Task { @MainActor in
            do {
                try await appNoteStore.setNote(text, for: target.bundleIdentifier)
            } catch {
                noteNotice = error.localizedDescription
            }
            appNotes = await appNoteStore.allNotes()
        }
    }
}

/// Row for one library entry.
struct LibraryRow: View {
    let entry: LibraryEntry
    var iconURL: URL? = nil
    var canComparePackage = false
    var onComparePackage: () -> Void = {}
    var onOffload: () -> Void = {}
    var onRedownload: () -> Void = {}
    /// The private note saved for this app, empty when there is none.
    var note: String = ""
    var onEditNote: () -> Void = {}
    @EnvironmentObject private var libraryStore: LibraryStore
    @ObservedObject var managementStore: LibraryManagementStore

    private var lifecycleItem: LibraryManagementStore.LifecycleItem? {
        managementStore.snapshot?.lifecycle.first {
            $0.bundleIdentifier == entry.bundleIdentifier
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            AppIconView(url: iconURL, size: 46)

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
                            .accessibilityLabel("Favorite")
                    }
                    if entry.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.caption2)
                            .foregroundStyle(Theme.accent)
                            .accessibilityLabel("Pinned")
                    }
                    if !note.isEmpty {
                        Image(systemName: "note.text")
                            .font(.caption2)
                            .foregroundStyle(Theme.accent)
                            .accessibilityLabel("Has a private note")
                    }
                }
                Text(
                    String(
                        format: NSLocalizedString(
                            entry.isOffloaded ? "%@ · Offloaded package %@" : "%@ · Package %@",
                            comment: ""),
                        entry.bundleIdentifier, entry.versionString)
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                if let installedVersion = entry.installedVersionString,
                    entry.packageURL != nil, installedVersion != entry.versionString
                {
                    Text(String(format: NSLocalizedString("Installed version %@", comment: ""), installedVersion))
                        .font(.caption2)
                        .foregroundStyle(Theme.success)
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    StatusPill(
                        text: entry.isOffloaded ? "offloaded" : entry.status.rawValue,
                        color: entry.isOffloaded ? Theme.warning : statusColor)
                    let presenceAnswer = libraryStore.presenceAnswer(
                        for: entry.bundleIdentifier)
                    DevicePresencePill(
                        presence: presenceAnswer.presence,
                        freshness: presenceAnswer.freshness)
                    ExpiryPill(expiry: entry.profileExpiry)
                }
                if let lifecycleItem {
                    HStack(spacing: 4) {
                        ForEach(Array(lifecycleItem.flags.prefix(3)), id: \.rawValue) { flag in
                            StatusPill(text: lifecycleLabel(flag), color: lifecycleColor(flag))
                        }
                    }
                }
                if entry.hasRecordedFailure {
                    Label("An operation failed", systemImage: "exclamationmark.circle")
                        .font(.caption2)
                        .foregroundStyle(Theme.danger)
                        .lineLimit(1)
                        .accessibilityIdentifier("library.entry.\(entry.bundleIdentifier).error")
                }
            }

            Spacer()

            if entry.needsRefresh && !entry.isOffloaded {
                Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                    .foregroundStyle(Theme.warning)
            }
        }
        .cardStyle()
        .contextMenu {
            Button(action: onEditNote) {
                Label(note.isEmpty ? "Add a Note…" : "Edit Note…", systemImage: "note.text")
            }
            if canComparePackage {
                Button(action: onComparePackage) {
                    Label("Compare with Library packages", systemImage: "arrow.left.arrow.right")
                }
            }
            if entry.isOffloaded {
                Button(action: onRedownload) {
                    Label("Re-download exact source package", systemImage: "arrow.down.circle")
                }
            } else if entry.packageURL != nil {
                Button(action: onOffload) {
                    Label("Offload local package", systemImage: "externaldrive.badge.minus")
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

    private func lifecycleLabel(_ flag: LibraryManagementStore.LifecycleFlag) -> String {
        switch flag {
        case .retained: "retained"
        case .validated: "validated"
        case .invalid: "invalid"
        case .modifiedOrRepacked: "modified"
        case .replacementCandidate: "candidate"
        case .supersededArchived: "has history"
        case .missingUnavailable: "unavailable"
        case .offloaded: "offloaded"
        case .duplicateContent: "duplicate"
        case .updateAvailable: "update"
        }
    }

    private func lifecycleColor(_ flag: LibraryManagementStore.LifecycleFlag) -> Color {
        switch flag {
        case .invalid, .modifiedOrRepacked, .missingUnavailable: Theme.warning
        case .offloaded, .duplicateContent, .replacementCandidate, .updateAvailable: Theme.accent
        case .retained, .validated, .supersededArchived: Theme.success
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
    @State private var profileRefreshMessage: String?
    @State private var isRefreshingProfiles = false
    @State private var appDataActionMessage: String?
    @State private var isAppDataActionRunning = false
    @State private var appDataAccess: AppDataAccess = .documents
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
            catalog: sourceStore.catalog
        ).candidates.filter { candidate in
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
        guard libraryStore.beginPackageUse(bundleIdentifier: entry.bundleIdentifier) else {
            updateActionMessage = "This package is already being used by another Library operation or is no longer retained."
            return
        }
        let request = InstallRequest(
            source: .local(resolved),
            channel: channel,
            entitlementOverrides: packageOptionsStore.installEntitlementOverrides,
            workspaceDirectory: workspace,
            deviceUDID: InstallTargetResolver.storedDeviceUDID(),
            edits: packageOptionsStore.installEdits,
            injections: packageOptionsStore.injections(forBundleIdentifier: entry.bundleIdentifier),
            injectionOptions: packageOptionsStore.injectionOptions,
            appGroups: packageOptionsStore.installAppGroups,
            expectedBundleIdentifier: entry.bundleIdentifier,
            expectedVersion: entry.versionString,
            displayNameOverride: entry.name)
        Task {
            defer { libraryStore.endPackageUse(bundleIdentifier: entry.bundleIdentifier) }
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
            catalog: sourceStore.catalog
        )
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

    /// Resolves the exact publisher/version/link retained as provenance.
    /// A different or newer publication is never substituted for an offloaded build.
    private func exactOffloadedPublication(
        for entry: LibraryEntry
    ) -> SourceCatalog.Publication? {
        guard entry.isOffloaded, let provenance = entry.sourceProvenance else { return nil }
        let matches = sourceStore.catalog.publications(
            bundleIdentifier: entry.bundleIdentifier,
            versionString: provenance.version
        )
        .filter { $0.source.id == provenance.feedID && $0.linkID == provenance.linkID }
        return matches.count == 1 ? matches.first : nil
    }

    private func redownloadOffloadedPackage(_ entry: LibraryEntry) {
        guard let provenance = entry.sourceProvenance,
            let publication = exactOffloadedPublication(for: entry)
        else {
            updateActionMessage =
                "The exact original source publication is unavailable. Refresh the original source or re-import the IPA; KagiStore will not substitute another publisher or version."
            return
        }
        Task {
            let refusal = await downloadStore.enqueueDownload(
                url: publication.link.url,
                title: "Restore · \(entry.name) · \(provenance.version)",
                expectedChecksum: publication.link.checksum,
                expectedSize: publication.link.size,
                releaseChannel: publication.version.channel,
                libraryOrigin: .source(publication.source.id),
                librarySourceProvenance: provenance,
                expectedBundleIdentifier: entry.bundleIdentifier,
                expectedVersion: provenance.version)
            updateActionMessage =
                refusal?.detail
                ?? "Re-downloading the exact original source package for \(entry.name)."
        }
    }

    private func startUpdate(_ candidate: UpdateDiscovery.Candidate) {
        guard let entry, let refreshed = refreshedUpdateCandidate(candidate),
            let link = refreshed.link,
            let provenance = updateProvenance(for: refreshed),
            let publication = refreshed.publication
        else {
            updateActionMessage =
                "This source candidate changed or is no longer newer than the known package/device version. Refresh sources, review the available versions, and choose again."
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
            updateActionMessage =
                "The selected source candidate changed, is no longer newer, or signing prerequisites are unavailable. Refresh and review the release, then verify signing inputs in Profile."
            return
        }
        let request = InstallRequest(
            source: .remote(link.url),
            channel: channel,
            entitlementOverrides: packageOptionsStore.installEntitlementOverrides,
            workspaceDirectory: AppEnvironment.workspaceDirectory,
            deviceUDID: InstallTargetResolver.storedDeviceUDID(),
            edits: packageOptionsStore.installEdits,
            injections: packageOptionsStore.injections(forBundleIdentifier: entry.bundleIdentifier),
            injectionOptions: packageOptionsStore.injectionOptions,
            appGroups: packageOptionsStore.installAppGroups,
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
                let title: String =
                    switch result.status {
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
                    LabeledContent(
                        "Architectures (static)",
                        value: report.architectures.isEmpty ? "Unavailable" : report.architectures.joined(separator: ", "))
                    LabeledContent("Declared minimum OS", value: report.minimumOSVersion ?? "Unavailable")
                    LabeledContent(
                        "Main executable",
                        value: report.executableSignatureSlotDetected == true
                            ? "Signature slot detected; authenticity not established" : "Not verified")
                    if let profile = report.embeddedProfile {
                        LabeledContent(
                            "Embedded profile", value: profile.signatureVerified ? "Signature parsed and verified" : "Unverified signature")
                        LabeledContent("Profile covers app ID", value: profile.coversMainBundle ? "Declared match" : "No declared match")
                    } else {
                        LabeledContent("Embedded profile", value: "Unavailable or absent")
                    }
                    ForEach(report.extensionInventory, id: \.bundleIdentifier) { ext in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ext.bundleIdentifier).font(.caption.weight(.medium))
                            Text(
                                "\(ext.architectures?.joined(separator: ", ") ?? "Architecture unavailable") · minimum OS \(ext.minimumOSVersion ?? "unavailable")"
                            )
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
            if let entry, !entry.embeddedProfileExpiries.isEmpty {
                ForEach(
                    entry.embeddedProfileExpiries.sorted {
                        $0.bundleIdentifier.localizedStandardCompare($1.bundleIdentifier)
                            == .orderedAscending
                    }
                ) { profile in
                    LabeledContent(
                        profile.bundleIdentifier,
                        value: profile.expiresAt.formatted(date: .abbreviated, time: .omitted))
                }
            }
            if let entry, entry.status == .installed {
                Button {
                    guard !isRefreshingProfiles else { return }
                    isRefreshingProfiles = true
                    profileRefreshMessage = nil
                    Task { @MainActor in
                        profileRefreshMessage = await environment.refreshProfilesOnly(
                            bundleIdentifier: entry.bundleIdentifier)
                        isRefreshingProfiles = false
                    }
                } label: {
                    if isRefreshingProfiles {
                        Label("Refreshing app and extension profiles…", systemImage: "arrow.triangle.2.circlepath")
                    } else {
                        Label("Refresh profiles without re-signing", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(isRefreshingProfiles || !signingStore.hasUsableIdentity)
                .accessibilityIdentifier("library.profileOnlyRefresh")
            }
            if let profileRefreshMessage {
                Text(profileRefreshMessage)
                    .font(.footnote)
                    .foregroundStyle(profileRefreshMessage.contains("completed") ? Theme.success : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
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
                libraryDetailContent(for: entry)
            } else {
                EmptyStateView(
                    icon: "questionmark.circle",
                    title: "Not found",
                    message: "This entry is no longer in the library.")
            }
        }
    }

    private func libraryDetailContent(for entry: LibraryEntry) -> AnyView {
        let list = AnyView(
            List {
                overviewSection(for: entry)
                deviceHistorySection(for: entry)
                if let latestSigningHistory { latestSigningSection(latestSigningHistory) }
                organizationSection(for: entry)
                signingSection(for: entry)
                lastErrorSection(for: entry)
                if let packageURL = entry.packageURL {
                    packageIntegritySection(packageURL)
                }
                packageLineageSection(for: entry)
                installedBuildProvenanceSection(for: entry)
                if let inspection {
                    inspectionSection(inspection)
                }
                compatibilityPassportSection(for: entry)
                provisioningCoverageSection
                refreshReadinessSection
                appDataLifecycleSection(for: entry)
                packageActionsSection(for: entry)
                availableUpdatesSection(for: entry)
                removeLibrarySection()
            })
        let loading = AnyView(
            list.task(id: entry.packageURL) {
                inspection = nil
                compatibilityPassportReport = nil
                packageIntegrity = nil
                await loadInspection()
            })
        let replaceDialog = AnyView(
            loading.confirmationDialog(
                "Replace the retained package for \(entry.name)?",
                isPresented: $confirmPackageReplacement,
                titleVisibility: .visible
            ) {
                Button("Choose replacement IPA/TIPA", role: .destructive) {
                    showingReplacementImporter = true
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(
                    "The selected package must match \(entry.bundleIdentifier). The old archive is preserved unless validation and index persistence both succeed."
                )
            })
        let replacementImporter = AnyView(
            replaceDialog.fileImporter(
                isPresented: $showingReplacementImporter,
                allowedContentTypes: [.data], allowsMultipleSelection: false
            ) { result in
                guard case .success(let urls) = result, let url = urls.first else { return }
                Task {
                    replacementMessage =
                        await environment.replaceLibraryPackage(
                            bundleIdentifier: bundleIdentifier, from: url)
                        ?? "Replacement completed after validation and index commit. The previous package archive and provenance remain available in Library lineage."
                }
            })
        let replacementAlert = AnyView(
            replacementImporter.alert(
                "Package replacement",
                isPresented: Binding(
                    get: { replacementMessage != nil },
                    set: { if !$0 { replacementMessage = nil } })
            ) {
                Button("OK", role: .cancel) { replacementMessage = nil }
            } message: {
                Text(replacementMessage ?? "")
            })
        let inspectorSheet = AnyView(
            replacementAlert.sheet(isPresented: $showIPAInspector) {
                NavigationStack {
                    IPAInspectionView(packageURL: entry.packageURL)
                }
                .kagiEnvironment()
            })
        let editorSheet = AnyView(
            inspectorSheet.sheet(isPresented: $showPackageEditor) {
                Group {
                    if let packageURL = entry.packageURL {
                        PackageEditWorkflowView(
                            sourceURL: packageURL,
                            libraryBundleIdentifier: entry.bundleIdentifier
                        )
                        .environmentObject(downloadStore)
                        .environmentObject(libraryStore)
                        .environmentObject(packageOptionsStore)
                    }
                }
                .kagiEnvironment()
            })
        let optionsSheet = AnyView(
            editorSheet.sheet(isPresented: $showPackageOptions) {
                PackageOptionsSheet()
                    .kagiEnvironment()
            })
        let updateAlert = AnyView(
            optionsSheet.alert(
                "Update candidate changed",
                isPresented: Binding(
                    get: { updateActionMessage != nil },
                    set: { if !$0 { updateActionMessage = nil } })
            ) {
                Button("OK", role: .cancel) { updateActionMessage = nil }
            } message: {
                Text(updateActionMessage ?? "")
            })
        let expiryObserver = AnyView(
            updateAlert.onChange(of: scenePhase) { _, phase in
                guard phase == .active,
                    settingsStore.configuration.expiryRecheckOnActive
                else { return }
                recomputeReadiness()
            })
        let removeDialog = AnyView(
            expiryObserver.confirmationDialog(
                "Remove \(entry.name)?",
                isPresented: $confirmDelete, titleVisibility: .visible
            ) {
                Button("Remove Library record", role: .destructive) {
                    libraryStore.remove(bundleIdentifier: bundleIdentifier)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(
                    "The Library index record will be removed transactionally. The retained archive and all package-lineage files are preserved for recovery; use Library → Storage, lifecycle & operation history to review unreferenced archives before any confirmed deletion."
                )
            })
        return removeDialog
    }

    @ViewBuilder
    private func overviewSection(for entry: LibraryEntry) -> some View {
        let presence = libraryStore.presenceAnswer(for: entry.bundleIdentifier)
        Section(entry.name) {
            LabeledContent("Name", value: entry.name)
            LabeledContent("Bundle ID", value: entry.bundleIdentifier)
            LabeledContent("Package version", value: entry.versionString)
            LabeledContent(
                "Local package",
                value: entry.isOffloaded ? "Offloaded" : (entry.packageURL == nil ? "Not retained" : "Retained"))
            if let installedVersion = entry.installedVersionString {
                LabeledContent("Installed version", value: installedVersion)
            }
            LabeledContent("Status", value: entry.status.rawValue)
            LabeledContent("On device", value: presence.title)
            LabeledContent("Presence is", value: presence.isCurrent ? "Current" : "Last known")
            Text(presence.detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let device = libraryStore.devicePresence.deviceUDID,
                let listedAt = libraryStore.devicePresence.lastSuccessfulAt
            {
                Text("Last listing \(Theme.shortDate(listedAt)) on \(device).")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else if let history = libraryStore.deviceListingHistory {
                // After a restart only the record survives: date, device and count.
                Text(history.summary)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func deviceHistorySection(for entry: LibraryEntry) -> some View {
        let installations = libraryStore.deviceInstallations(for: entry.bundleIdentifier)
        if !installations.isEmpty {
            Section("Device history") {
                ForEach(installations) { installation in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(installation.deviceUDID)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                                .textSelection(.enabled)
                            Spacer(minLength: 8)
                            Label(
                                installation.isPresent
                                    ? "Present"
                                    : "Absent from last complete listing",
                                systemImage: installation.isPresent
                                    ? "checkmark.circle.fill"
                                    : "minus.circle"
                            )
                            .font(.caption)
                            .foregroundStyle(
                                installation.isPresent ? Theme.success : Theme.warning)
                        }
                        if let version = installation.versionString {
                            LabeledContent("Observed version", value: version)
                        }
                        if let build = installation.buildVersion {
                            LabeledContent("Observed build", value: build)
                        }
                        Text("First seen \(Theme.shortDate(installation.firstSeenAt))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text("Last seen \(Theme.shortDate(installation.lastSeenAt))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 3)
                }
                Text(
                    "Each device is tracked separately. An app is marked absent only after a complete listing from that same device; a partial or unavailable listing never clears its history."
                )
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func lastErrorSection(for entry: LibraryEntry) -> some View {
        if let error = entry.lastError {
            Section("Last error") {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(Theme.danger)
            }
        }
    }

    @ViewBuilder
    private func compatibilityPassportSection(for entry: LibraryEntry) -> some View {
        if let compatibilityPassportReport {
            CompatibilityPassportSection(
                report: compatibilityPassportReport,
                packageURL: entry.packageURL,
                publisher: sourceStore.catalog.entry(bundleIdentifier: entry.bundleIdentifier)?.app.developerName)
        }
    }

    private func removeLibrarySection() -> some View {
        Section {
            Button("Remove from library", role: .destructive) {
                confirmDelete = true
            }
        }
    }

    private func latestSigningSection(_ history: SigningHistoryRecord) -> some View {
        Section("Latest signing & delivery") {
            LabeledContent(
                "Signing",
                value: history.outcome.rawValue.capitalized)
            LabeledContent(
                "Delivery",
                value: history.deliveryStatus?.displayName ?? "No receipt")
            LabeledContent("Recorded", value: history.signedAt.formatted(date: .abbreviated, time: .shortened))
            if let provenance = history.sourceProvenance {
                LabeledContent(
                    "Source publication",
                    value: "\(provenance.feedID.host ?? "feed") · \(provenance.appRecordID) · \(provenance.version)")
            }
            Text(deliveryExplanation(history.deliveryStatus))
                .font(.footnote)
                .foregroundStyle(.secondary)
            if let failure = history.failureReason {
                Text(failure)
                    .font(.footnote)
                    .foregroundStyle(Theme.warning)
            }
            if let recovery = history.recoverySuggestion {
                Text(recovery)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func organizationSection(for entry: LibraryEntry) -> some View {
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

    }

    private var fullAppDataAccessAllowed: Bool {
        signingStore.matchingProfiles(covering: bundleIdentifier).contains {
            $0.signatureVerified && $0.isValid()
                && ($0.entitlements["get-task-allow"] as? Bool) == true
        }
    }

    @ViewBuilder
    private func appDataLifecycleSection(for entry: LibraryEntry) -> some View {
        let archive = environment.appDataArchiveStore.archive(
            for: entry.bundleIdentifier)
        Section("App data offload") {
            if let archive {
                LabeledContent("Archive", value: archive.state.rawValue.capitalized)
                LabeledContent("Saved data", value: archive.sizeText)
                LabeledContent("Files", value: "\(archive.includedPaths.count)")
                Text("SHA-256 · \(archive.archiveSHA256 ?? "unavailable")")
                    .font(.caption2.monospaced())
                    .textSelection(.enabled)
                if archive.state == .offloaded || archive.state == .failed {
                    if archive.state == .failed {
                        Button {
                            guard !isAppDataActionRunning else { return }
                            isAppDataActionRunning = true
                            appDataActionMessage = nil
                            Task { @MainActor in
                                appDataActionMessage = await environment.offloadAppData(
                                    bundleIdentifier: entry.bundleIdentifier,
                                    access: archive.access ?? .documents)
                                isAppDataActionRunning = false
                            }
                        } label: {
                            Label("Recreate backup and offload", systemImage: "arrow.clockwise")
                        }
                        .disabled(isAppDataActionRunning)
                    }
                    Button {
                        guard !isAppDataActionRunning else { return }
                        isAppDataActionRunning = true
                        appDataActionMessage = nil
                        Task { @MainActor in
                            appDataActionMessage = await environment.restoreAppData(
                                bundleIdentifier: entry.bundleIdentifier)
                            isAppDataActionRunning = false
                        }
                    } label: {
                        Label(
                            isAppDataActionRunning ? "Restoring app data…" : "Restore app data",
                            systemImage: "arrow.uturn.backward")
                    }
                    .disabled(isAppDataActionRunning)
                } else {
                    Text("The archive is in an active lifecycle operation.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                Picker("Backup scope", selection: $appDataAccess) {
                    Text("Documents").tag(AppDataAccess.documents)
                    if fullAppDataAccessAllowed {
                        Text("Documents + Library").tag(AppDataAccess.full)
                    }
                }
                .pickerStyle(.segmented)
                Text(
                    appDataAccess == .full
                        ? "Archives Documents and Library, excluding caches and launch snapshots."
                        : "Archives Documents only. Reinstall the app before restoring its data."
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
                Button {
                    guard !isAppDataActionRunning else { return }
                    isAppDataActionRunning = true
                    appDataActionMessage = nil
                    Task { @MainActor in
                        appDataActionMessage = await environment.offloadAppData(
                            bundleIdentifier: entry.bundleIdentifier,
                            access: fullAppDataAccessAllowed ? appDataAccess : .documents)
                        isAppDataActionRunning = false
                    }
                } label: {
                    Label(
                        isAppDataActionRunning ? "Archiving and offloading…" : "Archive data and offload app",
                        systemImage: "externaldrive.badge.arrow.down")
                }
                .disabled(isAppDataActionRunning || entry.status != .installed)
            }
            if let appDataActionMessage {
                Text(appDataActionMessage)
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let storeError = environment.appDataArchiveStore.errorMessage {
                Text(storeError)
                    .font(.footnote)
                    .foregroundStyle(Theme.danger)
            }
            Text(
                "Force quit the app before offloading or restoring to avoid concurrent writes. App data is accessed only for the selected bundle through the authenticated device tunnel; restore requires the same app to be installed first."
            )
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func signingSection(for entry: LibraryEntry) -> some View {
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

    }

    @ViewBuilder
    private func installedBuildProvenanceSection(for entry: LibraryEntry) -> some View {
        if let build = entry.installedBuildProvenance {
            Section("Verified installed build") {
                LabeledContent("Version", value: build.versionString)
                LabeledContent("CFBundleVersion", value: build.buildVersion)
                if let device = build.deviceUDID {
                    LabeledContent("Device", value: device)
                        .textSelection(.enabled)
                }
                if let identity = build.signedWith {
                    LabeledContent("Signing identity", value: identity)
                }
                Text("Installed \(build.installedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text("Artifact SHA-256 · \(build.packageSHA256)")
                    .font(.caption2.monospaced())
                    .textSelection(.enabled)
                Text(
                    "This record is written only after a complete listing confirms the exact bundle, marketing version and build number on the authenticated device."
                )
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func packageLineageSection(for entry: LibraryEntry) -> some View {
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
                            Text(
                                "Feed \(source.feedID.absoluteString) · app \(source.appRecordID) · version \(source.version) · link \(source.linkID)"
                            )
                            .font(.caption2).textSelection(.enabled)
                        }
                    }.padding(.vertical, 3)
                }
                Text(
                    "History is limited to the latest 100 recorded events. Provenance identifies publication metadata; it is not proof of publisher identity or package authenticity."
                )
                .font(.caption).foregroundStyle(.secondary)
            }
        }

    }

    @ViewBuilder
    private func packageActionsSection(for entry: LibraryEntry) -> some View {
        if entry.isOffloaded {
            Section("Package offloaded") {
                Text(
                    "The local IPA was removed to free storage. Library metadata, source provenance and the last device-reported installation state were preserved."
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
                if exactOffloadedPublication(for: entry) != nil {
                    Button {
                        redownloadOffloadedPackage(entry)
                    } label: {
                        Label("Re-download exact original version", systemImage: "arrow.down.circle")
                    }
                } else {
                    Text(
                        "The exact original source publication is not available in the current catalog. Refresh that source or re-import the original IPA."
                    )
                    .font(.caption)
                    .foregroundStyle(Theme.warning)
                }
            }
        } else if entry.packageURL != nil {
            Section("Package actions") {
                if let packageURL = entry.packageURL {
                    NavigationLink {
                        SigningPreparationSummaryView(
                            packageURL: packageURL,
                            expectedBundleIdentifier: entry.bundleIdentifier,
                            sourceOrigin: entry.origin,
                            sourceProvenance: entry.sourceProvenance
                        )
                        .kagiEnvironment()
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
                    ["ipa", "tipa"].contains(packageURL.pathExtension.lowercased())
                {
                    Button(role: .destructive) {
                        confirmPackageReplacement = true
                    } label: {
                        Label("Replace retained package…", systemImage: "arrow.triangle.2.circlepath")
                    }
                    Text(
                        "Replacement requires explicit confirmation, matching bundle identity, full package validation, and a successful Library-index save. The previous retained archive is kept until that transaction succeeds."
                    )
                    .font(.caption).foregroundStyle(.secondary)
                    Button {
                        showPackageEditor = true
                    } label: {
                        Label("Edit package copy", systemImage: "pencil.and.list.clipboard")
                    }
                    Text(
                        "Edits are made in an isolated copy. The Library archive and its inspection results remain unchanged; each export is revalidated before signing handoff."
                    )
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
                Button {
                    startLibraryPackageDelivery(entry, channel: .tunnel)
                } label: {
                    Label("Sign & Install on Paired Device", systemImage: "iphone.and.arrow.down")
                }
                .disabled(!hasSigningInputs || InstallTargetResolver.storedDeviceUDID() == nil)
                Text("Neither export nor OTA handoff confirms device installation.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if let signingPrerequisiteText {
                    Text(signingPrerequisiteText)
                        .font(.footnote)
                        .foregroundStyle(Theme.warning)
                }
                Button(role: .destructive) {
                    updateActionMessage =
                        libraryStore.offloadPackage(bundleIdentifier: entry.bundleIdentifier)
                        ? "The local IPA was offloaded. The Library record and installed-device state were preserved."
                        : "The package could not be safely offloaded. No package bytes were intentionally removed."
                } label: {
                    Label("Offload local package", systemImage: "externaldrive.badge.minus")
                }
                Text(
                    "Offloading removes only the retained IPA from managed storage. It does not uninstall the app from the paired device or remove its data."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func availableUpdatesSection(for entry: LibraryEntry) -> some View {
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
                                value:
                                    "\(candidate.source.name) · \(candidate.source.id.host ?? "publisher feed") · \(candidate.recordLabel)")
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
                                    Button {
                                        startUpdateDelivery(candidate, channel: .tunnel)
                                    } label: {
                                        Label("Sign & Install on Paired Device", systemImage: "iphone.and.arrow.down")
                                    }
                                    .disabled(InstallTargetResolver.storedDeviceUDID() == nil)
                                    Text(
                                        "Export creates a signed file; OTA opens an iOS handoff. Neither action confirms installation or replaces the retained Library package."
                                    )
                                    .font(.caption2).foregroundStyle(.secondary)
                                } else if let signingPrerequisiteText {
                                    Text(signingPrerequisiteText)
                                        .font(.footnote).foregroundStyle(Theme.warning)
                                }
                            } else {
                                Text("This release has no HTTPS device package link.")
                                    .font(.footnote).foregroundStyle(Theme.warning)
                            }
                            Text(
                                "Transfer goes to Downloads. The inspected IPA must match this bundle and version before Library publication; no retained package is replaced automatically."
                            )
                            .font(.caption2).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
    }

}
