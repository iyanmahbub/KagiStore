//
//  AppEnvironment.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import SwiftUI
import KagiStoreKit

/// Composition root: builds every service and store once, wires them
/// together, and owns the deep-link router.
///
/// Everything the app needs is created here so individual views never
/// construct services themselves — they observe the stores this object
/// holds and call into them.
@MainActor
final class AppEnvironment: ObservableObject {
    struct ArchivePreparationProgress: Identifiable, Equatable {
        let id: UUID
        let sourceName: String
        var copiedBytes: Int64
        var totalBytes: Int64

        var fractionCompleted: Double? {
            guard totalBytes > 0 else { return nil }
            return min(1, Double(copiedBytes) / Double(totalBytes))
        }
    }

    // Services
    let configurationStore: ConfigurationStore
    let credentialVault: CredentialVault
    let sourceClient: SourceClient
    let downloadManager: DownloadManager
    let inspector: IPAInspector
    let durableArchiveExtractionStore: DurableArchiveExtractionStore?
    let log: StoreLog

    // Stores
    let sourceStore: SourceStore
    let libraryStore: LibraryStore
    let libraryManagementStore: LibraryManagementStore
    let downloadStore: DownloadStore
    let signingStore: SigningStore
    /// The first-installation verdict, kept current from the stores above.
    let firstInstallationStore: FirstInstallationStore
    /// The import-to-signer handoff, for users who already have a signing app.
    let signerHandoffStore: SignerHandoffStore
    let signingHistoryStore: SigningHistoryStore
    let settingsStore: SettingsStore
    let pairingStore: PairingStore
    let packageOptionsStore: PackageOptionsStore
    let automaticSigningCoordinator: AutomaticSigningCoordinator
    /// Loopback listener used by the OTA channel for on-device installs.
    let installServer: InstallServer
    /// Opt-in clipboard watcher that offers direct IPA URLs found on the pasteboard.
    let clipboardWatcher = ClipboardWatcher()

    /// What this binary ships with: version metadata and the
    /// build-time flags read from `FeatureFlags.plist`. Loaded once
    /// at composition-root construction; runtime preferences stay in
    /// `SettingsStore`.
    let buildConfiguration: AppBuildConfiguration = AppBuildConfiguration.load()

    /// The one environment the app and Shortcuts share.
    static let shared = AppEnvironment()

    /// Navigation path pushed by deep links, consumed by the root view.
    @Published var pendingRoute: AppRoute?
    /// An app detail requested by a deep link or Search. The targeted tab
    /// opens it once its catalog is available and clears the request.
    @Published var pendingAppDetail: String?
    /// Feed identity selected with a Search hit; the app detail preselects it.
    @Published var pendingAppSourceURL: URL?
    /// Disambiguates Apps and Games when both UIKit-hosted tabs are retained.
    @Published var pendingAppDetailTab: RootTab?
    /// Opens the Library's existing queue/history sheet after a Search activity hit.
    @Published var pendingDownloadsOpen = false
    /// Stable download or signing-history UUID selected from Search.
    @Published var pendingDownloadActivityID: String?
    /// Bundle ID selected from Search; Library consumes this after its tab appears.
    @Published var pendingLibraryDetail: String?
    /// Set when a `sources` deep link lands; the Apps tab presents
    /// source management when it appears and clears this.
    @Published var pendingSourcesOpen = false
    /// Exact source row selected from Search, consumed by the Sources sheet.
    @Published var pendingSourceDetail: URL?
    /// Profile Hub sheet request — set by deep links and the Profile
    /// toolbar button, presented by the root shell.
    @Published var profileRequest: ProfileSheetRequest?
    /// A `.p12` staged by the share extension, waiting for its password.
    @Published var pendingP12URL: URL?
    /// File imports currently being staged or extracted, shown as progress
    /// cards in the Library.
    @Published var activeImports: [LibraryImportController] = []
    /// Durable extraction checkpoints surfaced in both the Library and IPA Inspector.
    @Published var durableExtractionSessions: [DurableArchiveExtractionStore.Session] = []
    @Published var archivePreparationProgress: [ArchivePreparationProgress] = []
    @Published var activeDurableExtractionIDs: Set<UUID> = []
    /// Most recent import outcome, surfaced by the Library screen.
    @Published var importStatus: String?
    /// The most recent OTA install link, offered as a copy/QR fallback.
    @Published var lastInstallLink: URL?

    private var bootstrapped = false
    private var durableExtractionControls: [UUID: ArchiveExtractionControl] = [:]
    private var durableExtractionTasks: [UUID: Task<DurableArchiveExtractionStore.Result, Error>] = [:]

    /// Vault key for the optional GitHub personal access token.
    static let githubTokenKey = "github-token"

    init() {
        let log = StoreLog.shared
        self.log = log
        self.configurationStore = FileConfigurationStore()
        self.credentialVault = KeychainVault()
        self.sourceClient = SourceClient(log: log)
        self.downloadManager = DownloadManager(
            log: log, allowedRoot: Self.workspaceDirectory)
        self.inspector = IPAInspector()
        self.durableArchiveExtractionStore = try? DurableArchiveExtractionStore(
            rootDirectory: Self.workspaceDirectory
                .appendingPathComponent("IPAExtractions", isDirectory: true))

        let configuration: StoreConfiguration
        let configurationLoadError: String?
        do {
            configuration = try configurationStore.load()
            configurationLoadError = nil
        } catch {
            configuration = .default
            configurationLoadError = "Saved settings could not be read; defaults are active for this session."
            log.error("settings", "Configuration could not be loaded.")
        }

        let signingPolicyStore = SigningPolicyStore(
            SigningPolicySnapshot(
                configuration: SigningConfiguration(
                    selection: configuration.signingMode,
                    allowFallback: configuration.allowSigningFallback,
                    verifyAfterSigning: true),
                presetID: configuration.activeSigningPresetID,
                presetName: configuration.signingPresets.first {
                    $0.id == configuration.activeSigningPresetID
                }?.name))
        self.settingsStore = SettingsStore(
            configuration: configuration,
            configurationStore: configurationStore,
            signingPolicyStore: signingPolicyStore,
            initialPersistenceError: configurationLoadError)
        self.pairingStore = PairingStore(
            vault: credentialVault,
            onSelectionChanged: { record in
                InstallTargetResolver.applyPreferredDevice(record)
            })

        let enforceLimit = configuration.enforcesDownloadLimit
        Task { [downloadManager] in
            await downloadManager.setByteLimit(
                enforceLimit
                    ? DownloadManager.defaultByteLimit
                    : nil)
        }
        self.sourceStore = SourceStore(client: sourceClient, log: log)
        let libraryStore = LibraryStore(inspector: inspector, log: log)
        let libraryManagementStore = LibraryManagementStore()
        libraryStore.configureOperationHistory(libraryManagementStore)
        self.libraryStore = libraryStore
        self.libraryManagementStore = libraryManagementStore
        let settingsStore = self.settingsStore
        self.downloadStore = DownloadStore(
            manager: downloadManager,
            log: log,
            novaDNSDynamicEnabled: { settingsStore.useNovaDNSDynamic })
        self.signingStore = SigningStore(vault: credentialVault, log: log)
        self.firstInstallationStore = FirstInstallationStore(
            signing: self.signingStore, pairing: self.pairingStore)
        self.signerHandoffStore = SignerHandoffStore()
        self.signingHistoryStore = SigningHistoryStore(
            fileURL: Self.workspaceDirectory
                .appendingPathComponent("signing-history.json"))
        self.packageOptionsStore = PackageOptionsStore()
        self.installServer = InstallServer()

        // The installation target follows the selected pairing record, with the
        // legacy identifier as the fallback for devices that predate records.
        let pairingStoreForTargets = pairingStore
        self.automaticSigningCoordinator = AutomaticSigningCoordinator(
            downloadStore: downloadStore,
            packageOptionsStore: packageOptionsStore,
            workspaceDirectory: Self.workspaceDirectory,
            isEnabled: { settingsStore.automaticallySignPackages },
            deviceUDID: {
                InstallTargetResolver.deviceUDID(
                    pairingRecords: pairingStoreForTargets.records)
            })

        // The one existing queue serializes installs. Its journal stores
        // stable IDs and stage checkpoints, not credential-bearing requests;
        // a prior active run is marked interrupted and never replayed blindly.
        let pipeline = makeInstallPipeline()
        let jobDirectory = Self.workspaceDirectory
            .appendingPathComponent("Jobs", isDirectory: true)
        let installQueue: InstallQueue
        do {
            let stateStore = try JobQueueStore(
                persistence: FileJobQueuePersistence(directory: jobDirectory))
            let checkpointStore = JobCheckpointStore(directory: jobDirectory)
            installQueue = InstallQueue(
                pipeline: pipeline,
                jobStore: stateStore,
                checkpointStore: checkpointStore)
        } catch {
            installQueue = InstallQueue(
                pipeline: pipeline,
                initializationError: "Saved install history is unavailable: \(error.localizedDescription)")
        }
        downloadStore.configureInstallQueue(installQueue)
        downloadStore.configureSigningHistory(signingHistoryStore)
        let automaticSigningCoordinator = self.automaticSigningCoordinator
        downloadStore.onCompletedDownload = { [weak automaticSigningCoordinator] url, title in
            automaticSigningCoordinator?.enqueueIfEnabled(url, title: title)
        }
    }

    /// First-run work: load persisted stores and warm the catalog.
    func bootstrap() async {
        guard !bootstrapped else { return }
        bootstrapped = true

        // Restore persisted data and the last accepted source manifests before
        // optional credential lookup, cleanup, or network work. The refreshed
        // catalog replaces this snapshot later; a partial failure never clears it.
        await sourceStore.load()
        libraryManagementStore.load()
        libraryStore.load()
        await libraryManagementStore.refresh(entries: libraryStore.entries)
        if let durableArchiveExtractionStore {
            try? durableArchiveExtractionStore.cleanupAbandonedData()
            refreshDurableExtractionSessions()
        }

        // Keychain access can block on a locked device. Keep it off the main
        // actor so a cold launch still reaches its first interactive frame.
        do {
            let vault = credentialVault
            let tokenKey = Self.githubTokenKey
            sourceClient.githubToken = try await Task.detached(priority: .utility) {
                try vault.readString(forKey: tokenKey)
            }.value
        } catch VaultError.notFound {
            // A missing optional GitHub token is the normal fresh-install case.
        } catch {
            log.notice("credentials", "Optional source authentication could not be restored.")
        }

        // Apply the user's refresh policy once the source cache and optional
        // credentials are restored. The cached catalog remains renderable and
        // is retained if the due refresh fails.
        Task {
            await sourceStore.refreshIfDue(policy: settingsStore.refreshPolicy)
        }

        // The cleaner is scoped to stale, app-prefixed temporary folders and
        // runs before any install jobs are admitted in this process.
        do {
            let report = try TemporaryArtifactCleaner.removeStaleArtifacts(
                olderThan: 24 * 60 * 60)
            if report.removedCount > 0 {
                log.info("cleanup", "Removed \(report.removedCount) stale temporary workspaces (\(report.removedBytes) bytes)")
            }
        } catch {
            log.notice("cleanup", "Stale temporary artifacts could not be fully cleaned.")
        }

        await downloadStore.prepareInstallQueue()
        await downloadStore.loadSigningHistory()
        let downloadsDirectory = Self.workspaceDirectory
            .appendingPathComponent("Downloads", isDirectory: true)
        await downloadManager.restorePersistentQueue(
            from: PersistentDownloadQueue(
                fileURL: downloadsDirectory.appendingPathComponent("queue-v1.json")))
        await downloadStore.restorePersistentDownloads()
        do {
            let downloads = Self.workspaceDirectory
                .appendingPathComponent("Downloads", isDirectory: true)
            let removed = try await downloadManager.cleanStalePartials(
                in: downloads, olderThan: 24 * 60 * 60)
            if removed > 0 {
                log.info("cleanup", "Removed \(removed) stale interrupted download partials")
            }
        } catch {
            log.notice("cleanup", "Stale download partials could not be fully cleaned.")
        }

        await signingStore.load()
        await pairingStore.reload()
        clipboardWatcher.migrateToOptInDefaultIfNeeded()
        if clipboardWatcher.isEnabled {
            clipboardWatcher.start()
        }
    }

    /// Registers a detail request before publishing its identifier so retained
    /// tabs can determine ownership without racing for the same bundle ID.
    func requestAppDetail(bundleIdentifier: String, sourceURL: URL? = nil, tab: RootTab) {
        pendingAppDetailTab = tab
        pendingAppSourceURL = sourceURL
        pendingAppDetail = bundleIdentifier
    }

    /// Called only after the target tab has located the requested catalog entry.
    func consumeAppDetail(for tab: RootTab, category: AppCategory) -> (bundleIdentifier: String, sourceURL: URL?)? {
        guard let identifier = pendingAppDetail,
            AppDetailNavigation.accepts(tab, target: pendingAppDetailTab, category: category) else { return nil }
        let sourceURL = pendingAppSourceURL
        pendingAppDetail = nil
        pendingAppSourceURL = nil
        pendingAppDetailTab = nil
        return (identifier, sourceURL)
    }

    /// Dispatches `kagistore://` links: pure routes navigate, the rest are
    /// applied to their store and then land on a sensible screen.
    func handleDeepLink(_ url: URL) {
        guard let action = DeepLinkRouter.action(from: url) else {
            if url.isFileURL {
                // A package or archive opened into the app from Files.
                pendingRoute = .library
                Task { [weak self] in
                    do {
                        try await self?.importArchiveRoute(url)
                    } catch {
                        self?.importStatus =
                            "Could not import this file: "
                            + error.localizedDescription
                    }
                }
                return
            }
            log.debug("deeplink", "Unrecognized URL: \(url.absoluteString)")
            return
        }
        log.info("deeplink", "Received \(url.host ?? "link")")
        switch action {
        case .openApp(let identifier):
            requestAppDetail(bundleIdentifier: identifier, tab: .apps)
            pendingRoute = .appDetail(bundleIdentifier: identifier)
        case .route(let route):
            pendingRoute = route
        case .installRemote, .addSource, .refresh, .certificate:
            pendingRoute = .store
            Task { await AppNavigation.apply(action, environment: self) }
        case .importStaged(let tickets, let link):
            Task { await claimStagedImports(tickets: tickets, link: link) }
        }
    }

    /// Claims share-extension payloads and routes each one into the
    /// import path that already handles its type.
    func claimStagedImports(tickets: [String], link: URL?) async {
        for ticket in tickets {
            guard let file = try? ShareStaging.claim(ticket: ticket) else {
                log.notice("share", "No staged file for ticket \(ticket.prefix(8))")
                continue
            }
            let ext = file.url.pathExtension.lowercased()
            switch ext {
            case "ipa", "tipa":
                pendingRoute = .library
                if await importStagedPackageAndMaybeSign(at: file.url) != nil {
                    importStatus = "App imported to your Library."
                } else {
                    importStatus = libraryStore.importError ?? "The package could not be added to the Library."
                }
            case "mobileprovision", "provisionprofile", "mobileprovisionprofile":
                signingStore.importProfile(contentsOf: file.url)
                pendingRoute = .certificates
            case "p12", "pfx":
                pendingP12URL = file.url
                pendingRoute = .certificates
            default:
                // Archives are classified (payload, certificate bundle, or
                // plain file); anything else is offered to the import path,
                // which reports a clear error when it is not a package.
                await routeStagedSelection(file.url)
            }
        }
        if let link {
            let isPackage =
                link.lastPathComponent.lowercased().hasSuffix(".ipa")
                || link.lastPathComponent.lowercased().hasSuffix(".tipa")
            pendingRoute = .store
            if isPackage {
                await AppNavigation.apply(.installRemote(link), environment: self)
            } else {
                await sourceStore.addSource(url: link)
            }
        }
    }

    func refreshDurableExtractionSessions() {
        guard let durableArchiveExtractionStore else {
            durableExtractionSessions = []
            return
        }
        do {
            durableExtractionSessions = try durableArchiveExtractionStore.sessions()
        } catch {
            log.notice("ipa-extraction", "Saved extraction sessions could not be loaded.")
        }
    }

    func runDurableArchiveExtraction(
        from sourceURL: URL,
        prefix: String = ""
    ) async throws -> DurableArchiveExtractionStore.Result {
        guard let durableArchiveExtractionStore else {
            throw DurableArchiveExtractionStore.ExtractionError.unsafeStore
        }
        let control = ArchiveExtractionControl()
        let store = durableArchiveExtractionStore
        let preparationID = UUID()
        archivePreparationProgress.append(.init(
            id: preparationID,
            sourceName: sourceURL.lastPathComponent,
            copiedBytes: 0,
            totalBytes: 0))
        let reportCopyProgress: @Sendable (Int64, Int64) -> Void = { copied, total in
            Task { @MainActor in
                self.updateArchivePreparationProgress(
                    preparationID, copiedBytes: copied, totalBytes: total)
            }
        }
        let prepared: DurableArchiveExtractionStore.Session
        do {
            prepared = try await Task.detached(priority: .userInitiated) {
                try store.prepare(
                    from: sourceURL,
                    prefix: prefix,
                    control: control,
                    onCopyProgress: reportCopyProgress)
            }.value
            removeArchivePreparationProgress(preparationID)
        } catch {
            removeArchivePreparationProgress(preparationID)
            throw error
        }
        recordDurableExtractionSession(prepared)
        return try await runDurableArchiveExtraction(prepared.id, control: control)
    }

    func resumeDurableArchiveExtraction(
        _ id: UUID
    ) async throws -> DurableArchiveExtractionStore.Result {
        guard let durableArchiveExtractionStore else {
            throw DurableArchiveExtractionStore.ExtractionError.unsafeStore
        }
        if let task = durableExtractionTasks[id], let control = durableExtractionControls[id] {
            control.resume()
            durableArchiveExtractionStore.resume(id)
            return try await task.value
        }
        let control = ArchiveExtractionControl()
        return try await runDurableArchiveExtraction(id, control: control)
    }

    private func runDurableArchiveExtraction(
        _ id: UUID,
        control: ArchiveExtractionControl
    ) async throws -> DurableArchiveExtractionStore.Result {
        guard let durableArchiveExtractionStore else {
            throw DurableArchiveExtractionStore.ExtractionError.unsafeStore
        }
        let store = durableArchiveExtractionStore
        durableExtractionControls[id] = control
        activeDurableExtractionIDs.insert(id)
        let reportProgress: @Sendable (DurableArchiveExtractionStore.Session) -> Void = { update in
            Task { @MainActor in
                self.recordDurableExtractionSession(update)
            }
        }
        let task = Task.detached(priority: .userInitiated) {
            try store.run(id, control: control, onProgress: reportProgress)
        }
        durableExtractionTasks[id] = task
        defer {
            durableExtractionTasks.removeValue(forKey: id)
            durableExtractionControls.removeValue(forKey: id)
            activeDurableExtractionIDs.remove(id)
            refreshDurableExtractionSessions()
        }
        do {
            let result = try await task.value
            recordDurableExtractionSession(result.session)
            return result
        } catch {
            refreshDurableExtractionSessions()
            throw error
        }
    }

    func pauseDurableArchiveExtraction(_ id: UUID) {
        durableArchiveExtractionStore?.pause(id)
        refreshDurableExtractionSessions()
    }

    func cancelDurableArchiveExtraction(_ id: UUID) {
        durableArchiveExtractionStore?.cancelAndDiscard(id)
        refreshDurableExtractionSessions()
    }

    func discardDurableArchiveExtraction(_ id: UUID) {
        guard let durableArchiveExtractionStore else { return }
        do {
            try durableArchiveExtractionStore.discard(id)
            durableExtractionSessions.removeAll { $0.id == id }
        } catch {
            durableArchiveExtractionStore.cancelAndDiscard(id)
            refreshDurableExtractionSessions()
        }
    }

    func completedDurableArchiveOutput(_ id: UUID) throws -> URL {
        guard let durableArchiveExtractionStore else {
            throw DurableArchiveExtractionStore.ExtractionError.unsafeStore
        }
        return try durableArchiveExtractionStore.completedOutput(for: id)
    }

    func durableSourceArchive(_ id: UUID) throws -> URL {
        guard let durableArchiveExtractionStore else {
            throw DurableArchiveExtractionStore.ExtractionError.unsafeStore
        }
        return try durableArchiveExtractionStore.sourceArchive(for: id)
    }

    private func updateArchivePreparationProgress(
        _ id: UUID,
        copiedBytes: Int64,
        totalBytes: Int64
    ) {
        guard let index = archivePreparationProgress.firstIndex(where: { $0.id == id }) else {
            return
        }
        archivePreparationProgress[index].copiedBytes = copiedBytes
        archivePreparationProgress[index].totalBytes = totalBytes
    }

    private func removeArchivePreparationProgress(_ id: UUID) {
        archivePreparationProgress.removeAll { $0.id == id }
    }

    private func recordDurableExtractionSession(
        _ session: DurableArchiveExtractionStore.Session
    ) {
        if let index = durableExtractionSessions.firstIndex(where: { $0.id == session.id }) {
            durableExtractionSessions[index] = session
        } else {
            durableExtractionSessions.insert(session, at: 0)
        }
    }

    /// Builds the install pipeline with this environment's wiring.
    func makeInstallPipeline() -> InstallPipeline {
        let signing = signingStore
        let downloads = downloadManager
        let inspector = self.inspector
        let installServer = self.installServer
        let workspace = Self.workspaceDirectory
        return InstallPipeline(
            configuration: SigningConfiguration(
                selection: settingsStore.configuration.signingMode,
                allowFallback: settingsStore.configuration.allowSigningFallback),
            signingPolicyStore: settingsStore.signingPolicyStore,
            download: { installRequest, destination in
                guard case .remote(let url) = installRequest.source else {
                    throw InstallFailure.invalidPackage(
                        "Local packages cannot enter the remote downloader.")
                }
                let request = DownloadRequest(
                    url: url, destination: destination,
                    expectedChecksum: installRequest.expectedChecksum,
                    expectedSize: installRequest.expectedSize)
                try Task.checkCancellation()
                let id = await downloads.enqueue(request)
                try await withTaskCancellationHandler {
                    while true {
                        try Task.checkCancellation()
                        guard let state = await downloads.state(of: id) else {
                            throw InstallFailure.downloadFailed("queue lost the request")
                        }
                        switch state {
                        case .finished:
                            return
                        case .failed(let message):
                            throw InstallFailure.downloadFailed(message)
                        case .cancelled:
                            throw InstallFailure.cancelled
                        default:
                            try await Task.sleep(nanoseconds: 100_000_000)
                        }
                    }
                } onCancel: {
                    Task { await downloads.cancel(id) }
                }
            },
            deliver: { url, channel in
                try await EnvironmentDelivery.deliver(
                    url: url, channel: channel,
                    workspace: workspace,
                    inspector: inspector,
                    server: installServer)
            },
            preflightDelivery: { request in
                guard request.channel == .tunnel else { return }
                let availability = DeviceRuntimeCapabilities.current
                    .directDeviceInstallAvailability(
                        transportConfigured: false)
                throw InstallFailure.channelUnavailable(
                    availability.message
                        + " The package was not signed or sent to the device.")
            },
            material: { request in
                try await signing.signingMaterial(
                    identityReference: request.identityReference,
                    bundleHint: nil)
            },
            log: StoreLog.shared
        )
    }

    /// Where downloads, imports, and signed packages live.
    static var workspaceDirectory: URL {
        let base =
            FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("KagiStore", isDirectory: true)
    }
}
