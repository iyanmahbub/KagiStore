//
//  AppEnvironment.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Combine
import Foundation
import SwiftUI
import WidgetKit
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
    let appDataArchiveStore: AppDataArchiveStore
    let downloadStore: DownloadStore
    let signingStore: SigningStore
    /// The first-installation verdict, kept current from the stores above.
    let firstInstallationStore: FirstInstallationStore
    /// Durable progress for the app's own first-launch initialization.
    let bootstrapProgressStore = BootstrapProgressStore()
    /// The import-to-signer handoff, for users who already have a signing app.
    let signerHandoffStore: SignerHandoffStore
    let signingHistoryStore: SigningHistoryStore
    let settingsStore: SettingsStore
    let pairingStore: PairingStore
    let packageOptionsStore: PackageOptionsStore
    let automaticSigningCoordinator: AutomaticSigningCoordinator
    /// Loopback listener used by the OTA channel for on-device installs.
    let installServer: InstallServer
    /// Authenticated HTTPS WebDAV listener, scoped to the remote inbox only.
    let webDAVServer: LocalWebDAVServer
    /// Persistent automation rules, retry checkpoints and execution history.
    let automationStore: AutomationStore
    lazy var automationCoordinator: AutomationCoordinator = {
        AutomationCoordinator(store: automationStore) { [weak self] action in
            guard let self else {
                return .failure("The application environment is unavailable.", retryable: false)
            }
            switch action {
            case .refreshSources:
                guard !self.sourceStore.isRefreshing else {
                    return .failure(
                        "A source refresh is already in progress; this queue item can retry after it finishes.",
                        retryable: true)
                }
                let enabled = self.sourceStore.records.filter(\.isEnabled)
                guard !enabled.isEmpty else {
                    return .success("No enabled sources were configured.")
                }
                await self.sourceStore.refreshAll()
                let failures = enabled.compactMap { record -> String? in
                    guard let message = self.sourceStore.lastRefreshErrors[record.feedURL.absoluteString]
                    else { return nil }
                    return "\(record.feedURL.host ?? "Source"): \(message)"
                }
                if failures.isEmpty {
                    return .success("Refreshed enabled sources; catalog contains \(self.sourceStore.catalog.appCount) apps.")
                }
                return .failure(
                    "Some sources failed: \(failures.joined(separator: " | "))",
                    retryable: true)
            case .refreshDueSources:
                guard !self.sourceStore.isRefreshing else {
                    return .failure(
                        "A source refresh is already in progress; due-source automation will retry.",
                        retryable: true)
                }
                let due = self.sourceStore.records.filter {
                    $0.isEnabled
                        && SourceRefreshSchedule.isDue(
                            policy: self.settingsStore.refreshPolicy,
                            lastChecked: $0.lastChecked)
                }
                guard !due.isEmpty else {
                    return .success("No enabled source is due for refresh.")
                }
                await self.sourceStore.refreshIfDue(policy: self.settingsStore.refreshPolicy)
                let failures = due.compactMap { record -> String? in
                    guard
                        let message = self.sourceStore.lastRefreshErrors[
                            record.feedURL.absoluteString]
                    else { return nil }
                    return "\(record.feedURL.host ?? "Source"): \(message)"
                }
                if failures.isEmpty {
                    return .success("Refreshed \(due.count) due source(s).")
                }
                return .failure(
                    "Some due sources failed: \(failures.joined(separator: " | "))",
                    retryable: true)
            case .refreshProfiles:
                let record = await BackgroundRefresh.refreshExpiring(
                    environment: self, now: Date())
                switch record.outcome {
                case .renewed:
                    return .success(record.detail ?? "Profile refresh completed.")
                case .requiresSignIn:
                    return .failure(
                        record.detail ?? "Apple account sign-in is required.",
                        retryable: false, requiresUserAction: true, requiresSignIn: true)
                case .failed:
                    return .failure(record.detail ?? "Profile refresh failed.", retryable: true)
                }
            case .refreshApps:
                return await self.refreshAppsAutomatically()
            }
        }
    }()
    /// Opt-in clipboard watcher that offers direct IPA URLs found on the pasteboard.
    let clipboardWatcher = ClipboardWatcher()
    /// Records launches and decides whether this one is a Safe Mode launch.
    let launchSafetyGuard = LaunchSafetyGuard()
    /// `true` when the last three launches did not survive five seconds. The
    /// shell reads this to skip the startup pipelines; it is never a silent
    /// downgrade, because the banner says so.
    @Published private(set) var isSafeMode = false
    @Published private(set) var safeModeReason: String?
    /// The one place that asks a device what it has installed. Both the Library
    /// and the installation queue consume the result of a single refresh.
    let deviceListingService: DeviceListingService
    /// The same authenticated link backs app listing, profile renewal and app-data transport.
    let deviceLink: PacketTunnelDeviceLink

    /// What this binary ships with: version metadata and the
    /// build-time flags read from `FeatureFlags.plist`. Loaded once
    /// at composition-root construction; runtime preferences stay in
    /// `SettingsStore`.
    let buildConfiguration: AppBuildConfiguration = AppBuildConfiguration.load()

    /// A `kagistore://` link that would change local state, waiting for a tap.
    ///
    /// A link is not a command. It arrives from a web page, a message, or a QR
    /// code, and it can name a package to install, a feed to add, a signing
    /// certificate to import or a pairing record to trust — all of which change
    /// what this device will do next. So the link is parsed, described in the
    /// person's own terms, and held here until they confirm it. Pure navigation
    /// links (`kagistore://library`) still move immediately: looking at a screen
    /// is not a decision.
    struct InboundRequest: Identifiable, Equatable {
        let id: UUID
        let action: DeepLinkRouter.Action
        /// What the link asks for, in one line.
        let title: String
        /// The address or identity involved, so the request can be judged.
        let detail: String
        /// The confirm button's own words: "Install", "Add source", and so on.
        let confirmTitle: String

        init(
            id: UUID = UUID(),
            action: DeepLinkRouter.Action,
            title: String,
            detail: String,
            confirmTitle: String
        ) {
            self.id = id
            self.action = action
            self.title = title
            self.detail = detail
            self.confirmTitle = confirmTitle
        }
    }

    @Published var pendingInboundRequest: InboundRequest?

    /// Applies the request the person just confirmed.
    func confirmPendingInboundRequest() async {
        guard let request = pendingInboundRequest else { return }
        pendingInboundRequest = nil
        await AppNavigation.apply(request.action, environment: self)
    }

    /// Drops the request and says so: a link that was refused deserves an
    /// answer, not silence.
    func discardPendingInboundRequest() {
        guard let request = pendingInboundRequest else { return }
        pendingInboundRequest = nil
        importStatus = "Nothing was changed. The link asked to \(request.title.lowercased())."
        log.info("deeplink", "Declined an inbound request from a link.")
    }

    /// A `.kagivault` handed to the app by Files, AirDrop or a share sheet, as
    /// the bytes that arrived. It is ciphertext: nothing can be read from it
    /// without the passphrase, and Backup & Restore takes it from here.
    @Published var pendingVaultBytes: Data?

    /// Records this launch with the crash-loop guard, before anything else in
    /// the pipeline runs. Returns `true` when this launch is a Safe Mode launch.
    @discardableResult
    func recordLaunchForSafety() -> Bool {
        let tripped = launchSafetyGuard.recordLaunch()
        isSafeMode = launchSafetyGuard.isSafeMode
        safeModeReason = launchSafetyGuard.safeModeReason
        return tripped || isSafeMode
    }

    /// The app has been open past the guard's window: clear the record.
    func markLaunchHealthy() {
        launchSafetyGuard.markHealthy()
    }

    /// Leaves Safe Mode and clears the crash record, so the next launch is
    /// normal even if this one fails again.
    func leaveSafeMode() {
        launchSafetyGuard.clearSafeMode()
        isSafeMode = false
        safeModeReason = nil
    }

    /// The one environment the app and Shortcuts share.
    static let shared = AppEnvironment()

    /// Navigation path pushed by deep links, consumed by the root view.
    @Published var pendingRoute: AppRoute?
    /// An app detail requested by a deep link or Search. Bundle identity,
    /// optional source selection and target tab are published atomically.
    @Published var pendingAppDetailRequest: AppDetailNavigationRequest?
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
    /// How far the visible root list has scrolled (`0...1`).
    ///
    /// The shell's bottom controls read it: resting, the tab bar and the
    /// floating quick-action button are shown; past the split distance the
    /// controls step aside for two compact pills. It lives on the environment
    /// because the tab that scrolls and the shell that draws the rail are not
    /// the same view.
    @Published var rootScrollSplit: CGFloat = 0
    /// Set by an empty state's "Guided Setup" action, or by the shell on a
    /// first launch that has nothing in it yet. The root shell presents
    /// `OnboardingWizardView` and clears this when it closes.
    @Published var guidedSetupRequested = false
    /// A `.p12` staged by the share extension, waiting for its password.
    @Published var pendingP12URL: URL?
    /// Matching profile bytes kept transiently until the staged identity password is supplied.
    @Published var pendingProvisionData: Data?
    /// Optional password discovered from a deliberately named certificate ZIP sidecar.
    /// This value is transient UI handoff state only and is never persisted.
    @Published var pendingP12Password: String?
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

    private var expiryLifecycleCancellable: AnyCancellable?
    private var bootstrapped = false
    @Published private(set) var isReadyForAutomation = false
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
                InstallTargetStorage.applyPreferredDevice(record)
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
        self.appDataArchiveStore = AppDataArchiveStore(
            rootDirectory: Self.workspaceDirectory
                .appendingPathComponent("AppDataArchives", isDirectory: true))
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
        self.webDAVServer = LocalWebDAVServer()
        self.automationStore = AutomationStore(
            fileURL: Self.workspaceDirectory
                .appendingPathComponent("Automation", isDirectory: true)
                .appendingPathComponent("state-v1.json"))

        // The provider-backed link reads only authenticated session state. It
        // remains disconnected until Device Center completes peer verification
        // and the Packet Tunnel Provider reports a live RSD session.
        let deviceLink = PacketTunnelDeviceLink(vault: credentialVault)
        self.deviceLink = deviceLink
        self.deviceListingService = DeviceListingService(link: deviceLink)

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

        // Keep local reminders and the expiry widget derived from the same
        // persisted Library entries. A changed profile expiry automatically
        // replaces stale notification requests and refreshes the widget snapshot.
        expiryLifecycleCancellable = libraryStore.$entries
            .receive(on: DispatchQueue.main)
            .sink { [weak self] entries in
                Task { @MainActor [weak self] in
                    self?.publishExpiryLifecycle(entries)
                }
            }
    }

    static let webDAVPasswordKey = "webdav-server-password"
    static let webDAVEnabledKey = "webdav-server-enabled"
    static let webDAVUsernameKey = "webdav-server-username"

    var webDAVUsername: String {
        UserDefaults.standard.string(forKey: Self.webDAVUsernameKey) ?? "kagistore"
    }

    var webDAVAddress: URL? {
        LocalWebDAVServer.serverURL(address: LocalWebDAVServer.localIPv4Address())
    }

    /// Stores the password in Keychain before exposing the listener. HTTPS uses
    /// a host-specific certificate signed by the existing local install CA.
    @discardableResult
    func startWebDAVServer(username: String, password: String) throws -> URL {
        guard let address = LocalWebDAVServer.localIPv4Address(),
            let url = LocalWebDAVServer.serverURL(address: address)
        else { throw LocalWebDAVServer.ServerError.listenerUnavailable }
        try credentialVault.store(string: password, forKey: Self.webDAVPasswordKey)
        let identity = try LocalInstallCA.serverIdentity(forHost: address)
        let root = Self.workspaceDirectory
            .appendingPathComponent("RemoteInbox", isDirectory: true)
        try webDAVServer.start(
            identity: identity, username: username, password: password,
            rootDirectory: root
        ) { [weak self] uploadedURL in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.log.info(
                    "webdav",
                    "Received a remote file in the inbox: \(uploadedURL.lastPathComponent)")
                await self.routeStagedSelection(uploadedURL)
            }
        }
        UserDefaults.standard.set(username, forKey: Self.webDAVUsernameKey)
        UserDefaults.standard.set(true, forKey: Self.webDAVEnabledKey)
        return url
    }

    @discardableResult
    func startSavedWebDAVServer() throws -> URL {
        guard let address = LocalWebDAVServer.localIPv4Address(),
            let url = LocalWebDAVServer.serverURL(address: address)
        else { throw LocalWebDAVServer.ServerError.listenerUnavailable }
        let password = try credentialVault.readString(forKey: Self.webDAVPasswordKey)
        let identity = try LocalInstallCA.serverIdentity(forHost: address)
        let root = Self.workspaceDirectory
            .appendingPathComponent("RemoteInbox", isDirectory: true)
        try webDAVServer.start(
            identity: identity, username: webDAVUsername, password: password,
            rootDirectory: root
        ) { [weak self] uploadedURL in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.log.info(
                    "webdav",
                    "Received a remote file in the inbox: \(uploadedURL.lastPathComponent)")
                await self.routeStagedSelection(uploadedURL)
            }
        }
        UserDefaults.standard.set(true, forKey: Self.webDAVEnabledKey)
        return url
    }

    func stopWebDAVServer() {
        webDAVServer.stop()
        UserDefaults.standard.set(false, forKey: Self.webDAVEnabledKey)
    }

    func webDAVPasswordIsConfigured() -> Bool {
        credentialVault.contains(Self.webDAVPasswordKey)
    }

    func loadWebDAVPassword() -> String? {
        try? credentialVault.readString(forKey: Self.webDAVPasswordKey)
    }

    /// Full re-sign and reinstall is a separate opt-in automation action.
    /// It only operates on an already-installed app with a retained matching
    /// package and the exact paired device recorded in verified provenance.
    func refreshAppsAutomatically() async -> AutomationActionResult {
        let due = libraryStore.entries.filter {
            $0.status == .installed
                && ($0.needsRefresh || installedSigningIdentityNeedsRefresh($0))
        }
        guard !due.isEmpty else {
            return .success("No installed app currently requires a full re-sign.")
        }

        var completed = 0
        var failures: [(name: String, result: AutomationActionResult)] = []
        for entry in due {
            if Task.isCancelled {
                return .failure("Automatic app refresh was cancelled.", retryable: false)
            }
            guard let packageURL = entry.packageURL,
                let provenance = entry.installedBuildProvenance,
                let deviceUDID = provenance.deviceUDID,
                !deviceUDID.isEmpty,
                packageURL.isFileURL,
                let fileValues = try? packageURL.resourceValues(
                    forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                fileValues.isRegularFile == true,
                fileValues.isSymbolicLink != true,
                let fileSize = fileValues.fileSize, fileSize > 0
            else {
                failures.append(
                    (
                        entry.name,
                        .failure(
                            "No safe retained IPA and verified target-device provenance are available.",
                            retryable: false, requiresUserAction: true)
                    ))
                continue
            }
            guard
                pairingStoreForTargets.records.contains(where: {
                    $0.format == .remotePairing
                        && $0.identityKind == .deviceIdentifier
                        && $0.deviceUDID.caseInsensitiveCompare(deviceUDID) == .orderedSame
                })
            else {
                failures.append(
                    (
                        entry.name,
                        .failure(
                            "The paired device record for this installed build is missing. Reconnect the intended device in Device Center.",
                            retryable: false, requiresUserAction: true)
                    ))
                continue
            }

            let packageInfo: AppBundleInfo
            let sourceDigest: String
            do {
                packageInfo = try inspector.inspect(contentsOf: packageURL)
                sourceDigest = try InstallPipeline.artifactSHA256(at: packageURL)
            } catch {
                failures.append(
                    (
                        entry.name,
                        .failure(
                            "The retained IPA could not be inspected: \(error.localizedDescription)",
                            retryable: false, requiresUserAction: true)
                    ))
                continue
            }
            guard packageInfo.bundleIdentifier == entry.bundleIdentifier,
                packageInfo.versionString == provenance.versionString,
                packageInfo.buildVersion == provenance.buildVersion
            else {
                failures.append(
                    (
                        entry.name,
                        .failure(
                            "The retained IPA no longer matches the exact installed bundle, version and build. Import the correct package before retrying.",
                            retryable: false, requiresUserAction: true)
                    ))
                continue
            }

            let material: InstallPipeline.SigningMaterial
            do {
                // Resolve the exact per-app Apple account and identity before
                // queueing. Pin that identity and each extension profile so a
                // background run cannot silently switch accounts mid-job.
                material = try await signingStore.signingMaterial(
                    identityReference: nil, bundleHint: entry.bundleIdentifier)
            } catch {
                failures.append(
                    (
                        entry.name,
                        .failure(
                            "No current, non-revoked signing identity/profile set is ready: \(error.localizedDescription)",
                            retryable: false, requiresUserAction: true)
                    ))
                continue
            }
            guard let signingTeam = material.identity.teamIdentifier,
                !signingTeam.isEmpty,
                let certificateExpiry = material.identity.notAfter,
                certificateExpiry > Date(),
                let revocation = material.revocationStatus,
                revocation.isFreshVerifiedGood(for: material.identity.certificateDER)
            else {
                failures.append(
                    (
                        entry.name,
                        .failure(
                            "The selected signing identity is expired or lacks fresh verified-good revocation status.",
                            retryable: false, requiresUserAction: true)
                    ))
                continue
            }
            let eligibleProfiles = [material.profile] + material.extensionProfiles
            var profileAssignments = [entry.bundleIdentifier: material.profile.uuid]
            var profileAssignmentFailed = false
            for appExtension in packageInfo.extensions {
                guard
                    let profile =
                        eligibleProfiles
                        .filter({
                            $0.isValid()
                                && $0.covers(bundleIdentifier: appExtension.bundleIdentifier)
                                && $0.matches(teamIdentifier: signingTeam)
                                && $0.developerCertificates.contains(material.identity.certificateDER)
                                && $0.isEligible(forDeviceUDID: deviceUDID)
                        })
                        .max(by: { $0.expirationDate < $1.expirationDate })
                else {
                    profileAssignmentFailed = true
                    break
                }
                profileAssignments[appExtension.bundleIdentifier] = profile.uuid
            }
            guard !profileAssignmentFailed else {
                failures.append(
                    (
                        entry.name,
                        .failure(
                            "A current provisioning profile for one or more extensions is unavailable. Review the app's profile assignments before retrying.",
                            retryable: false, requiresUserAction: true)
                    ))
                continue
            }

            let request = InstallRequest(
                source: .local(packageURL),
                channel: .tunnel,
                identityReference: material.identity.stableReference,
                workspaceDirectory: Self.workspaceDirectory,
                deviceUDID: deviceUDID,
                expectedSize: Int64(fileSize),
                expectedBundleIdentifier: entry.bundleIdentifier,
                expectedVersion: packageInfo.versionString,
                displayNameOverride: entry.name + ".ipa",
                profileAssignments: profileAssignments,
                expectedSourceSHA256: sourceDigest)
            let installStartedAt = Date()
            let jobID = await downloadStore.startInstall(
                request,
                title: "Automatic refresh · \(entry.name)",
                sourceProvenance: entry.sourceProvenance)
            let outcome = await waitForAutomaticInstall(
                jobID: jobID,
                bundleIdentifier: entry.bundleIdentifier,
                deviceUDID: deviceUDID,
                startedAt: installStartedAt,
                expectedVersion: packageInfo.versionString,
                expectedBuildVersion: packageInfo.buildVersion,
                name: entry.name)
            guard outcome.succeeded else {
                failures.append((entry.name, outcome))
                continue
            }
            guard
                recordRenewedProfiles(
                    for: packageInfo, bundleIdentifier: entry.bundleIdentifier,
                    deviceUDID: deviceUDID, material: material)
            else {
                failures.append(
                    (
                        entry.name,
                        .failure(
                            "The device install was confirmed, but the renewed app/extension profile expiries could not be saved to Library. Review the signing profiles before another refresh.",
                            retryable: false, requiresUserAction: true)
                    ))
                continue
            }
            completed += 1
        }

        guard failures.isEmpty else {
            let requiresAction = failures.contains { $0.result.requiresUserAction }
            let retryable = !requiresAction && failures.allSatisfy { $0.result.retryable }
            let details = failures.map { "\($0.name): \($0.result.detail)" }
                .joined(separator: " | ")
            return .failure(
                "Full refresh completed for \(completed) app(s); \(failures.count) need attention. \(String(details.prefix(1_500)))",
                retryable: retryable, requiresUserAction: requiresAction)
        }
        return .success("Full re-sign and authenticated reinstall completed for \(completed) app(s).")
    }

    /// Certificate expiry, stale OCSP evidence or revocation can require a
    /// full re-sign even while the embedded provisioning profile is healthy.
    private func installedSigningIdentityNeedsRefresh(_ entry: LibraryEntry) -> Bool {
        guard let reference = entry.installedBuildProvenance?.signedWith,
            !reference.isEmpty,
            let identity = signingStore.identities.first(where: {
                $0.label == reference || $0.stableReference == reference
            })
        else { return false }
        guard let notAfter = identity.notAfter, notAfter > Date(),
            let status = signingStore.revocationStatus(for: identity),
            status.isFreshVerifiedGood(for: identity.certificateDER)
        else { return true }
        return false
    }

    private func waitForAutomaticInstall(
        jobID: UUID, bundleIdentifier: String, deviceUDID: String,
        startedAt: Date, expectedVersion: String, expectedBuildVersion: String,
        name: String, timeout: TimeInterval = 30 * 60
    ) async -> AutomationActionResult {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if Task.isCancelled {
                downloadStore.cancel(id: jobID)
                return .failure("Automatic install was cancelled.", retryable: false)
            }
            guard let item = downloadStore.items.first(where: { $0.id == jobID }) else {
                do { try await Task.sleep(nanoseconds: 250_000_000) } catch {
                    return .failure("Automatic install was cancelled.", retryable: false)
                }
                continue
            }
            switch item.state {
            case .finished:
                guard
                    item.completionNotice?.hasPrefix(
                        "InstallationProxy confirmed installation") == true
                else {
                    return .failure(
                        "The signing queue finished without a device-authoritative installation receipt.",
                        retryable: false, requiresUserAction: true)
                }
                guard
                    libraryStore.entries.contains(where: { entry in
                        guard entry.bundleIdentifier == bundleIdentifier,
                            let installed = entry.installedBuildProvenance,
                            let installedDevice = installed.deviceUDID
                        else { return false }
                        return installedDevice.caseInsensitiveCompare(deviceUDID) == .orderedSame
                            && installed.versionString == expectedVersion
                            && installed.buildVersion == expectedBuildVersion
                            && installed.installedAt >= startedAt
                    })
                else {
                    return .failure(
                        "The device install receipt was returned, but Library could not persist matching installed-build provenance.",
                        retryable: false, requiresUserAction: true)
                }
                return .success("Re-signed and reinstalled \(name) on the paired device.")
            case .failed(let message):
                let disposition = item.installDiagnostic?.retryDisposition
                return .failure(
                    message,
                    retryable: disposition == .manualRetry,
                    requiresUserAction: disposition != .manualRetry)
            case .cancelled:
                return .failure(
                    "The install was cancelled before completion.",
                    retryable: false, requiresUserAction: true)
            case .queued, .running, .paused, .verifying:
                do { try await Task.sleep(nanoseconds: 250_000_000) } catch {
                    downloadStore.cancel(id: jobID)
                    return .failure("Automatic install was cancelled.", retryable: false)
                }
            }
        }
        downloadStore.cancel(id: jobID)
        return .failure(
            "The install exceeded its 30-minute automation window. Verify the paired device before retrying.",
            retryable: false, requiresUserAction: true)
    }

    /// Persists the minimum expiry across the exact main-app and extension
    /// profiles used by the currently selected, non-revoked signing identity.
    private func recordRenewedProfiles(
        for info: AppBundleInfo, bundleIdentifier: String, deviceUDID: String,
        material: InstallPipeline.SigningMaterial
    ) -> Bool {
        guard let notAfter = material.identity.notAfter, notAfter > Date(),
            let teamIdentifier = material.identity.teamIdentifier, !teamIdentifier.isEmpty,
            let revocation = material.revocationStatus,
            revocation.isFreshVerifiedGood(for: material.identity.certificateDER)
        else { return false }

        let identifiers = Array(
            Set(
                [bundleIdentifier] + info.extensions.map(\.bundleIdentifier))
        ).sorted()
        guard !identifiers.isEmpty, identifiers.count <= 32 else { return false }
        let candidates = [material.profile] + material.extensionProfiles
        var records: [LibraryEntry.ProfileExpiryRecord] = []
        for identifier in identifiers {
            guard
                let profile =
                    candidates
                    .filter({
                        $0.signatureVerified && $0.isValid()
                            && $0.covers(bundleIdentifier: identifier)
                            && $0.matches(teamIdentifier: teamIdentifier)
                            && $0.developerCertificates.contains(material.identity.certificateDER)
                            && $0.isEligible(forDeviceUDID: deviceUDID)
                    })
                    .max(by: { $0.expirationDate < $1.expirationDate })
            else { return false }
            records.append(
                LibraryEntry.ProfileExpiryRecord(
                    bundleIdentifier: identifier, expiresAt: profile.expirationDate))
        }
        return libraryStore.recordProfileRefresh(
            bundleIdentifier: bundleIdentifier, profileExpiries: records)
    }

    private func publishExpiryLifecycle(_ entries: [LibraryEntry]) {
        let now = Date()
        let expiryEntries = entries.compactMap { entry -> ExpirySnapshot.Entry? in
            guard let expiry = entry.profileExpiry, entry.hasRecordedSigningIdentity else {
                return nil
            }
            return ExpirySnapshot.Entry(
                bundleIdentifier: entry.bundleIdentifier,
                name: entry.name,
                expiresAt: expiry)
        }
        let snapshot = ExpirySnapshot(
            entries: expiryEntries,
            writtenAt: now,
            appCount: entries.count)

        if let group = BrandingConfiguration.applicationGroupIdentifier,
            let container = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: group)
        {
            do {
                try ExpirySnapshotFile.write(
                    snapshot,
                    to: container.appendingPathComponent(ExpirySnapshotFile.name))
                WidgetCenter.shared.reloadTimelines(ofKind: "AppExpiry")
            } catch {
                log.error("expiry", "The widget expiry snapshot could not be written atomically.")
            }
        }

        Task { @MainActor in
            _ = await ExpiryNotificationScheduler.shared.reschedule(
                entries: expiryEntries, now: now)
        }
    }

    /// Archives the selected app's allowed data, verifies the ZIP, persists its
    /// digest and manifest, and only then asks InstallationProxy to uninstall it.
    func offloadAppData(
        bundleIdentifier: String,
        access: AppDataAccess
    ) async -> String {
        guard
            let entry = libraryStore.entries.first(where: {
                $0.bundleIdentifier == bundleIdentifier
            })
        else { return "The selected app is no longer in Library." }
        if access == .full,
            !signingStore.matchingProfiles(covering: bundleIdentifier).contains(where: {
                $0.signatureVerified && $0.isValid()
                    && ($0.entitlements["get-task-allow"] as? Bool) == true
            })
        {
            return
                "Documents and Library access requires a verified development profile with get-task-allow. Choose Documents-only backup instead."
        }
        guard case .ready = await deviceLink.state else {
            return "Connect the authenticated target device before offloading app data."
        }
        guard case .listed(let listing) = await deviceLink.installedApps(),
            listing.provenance.completeness == .complete,
            listing.apps.contains(where: { $0.bundleIdentifier == bundleIdentifier })
        else {
            return "A complete authenticated device listing must confirm the app is installed before its data can be archived."
        }
        if appDataArchiveStore.archive(for: bundleIdentifier)?.state == .offloaded {
            return "This app is already offloaded. Restore its data after reinstalling the app."
        }

        let sharedArchive: URL
        do {
            sharedArchive = try await deviceLink.archiveAppData(
                bundleIdentifier: bundleIdentifier, access: access)
        } catch {
            return "The device could not archive this app's container: \(error.localizedDescription)"
        }
        defer { try? FileManager.default.removeItem(at: sharedArchive) }

        let validated: (access: AppDataAccess, paths: [String])
        let digest: String
        do {
            validated = try RemoteServiceDiscoveryHouseArrestClient.validateArchive(
                bundleIdentifier: bundleIdentifier, archiveURL: sharedArchive)
            guard validated.access == access else {
                return "The device archive access level did not match the requested backup policy."
            }
            digest = try InstallPipeline.artifactSHA256(at: sharedArchive)
        } catch {
            return "The app-data archive failed manifest or digest preparation: \(error.localizedDescription)"
        }

        let root = Self.workspaceDirectory
            .appendingPathComponent("AppDataArchives", isDirectory: true)
        do {
            try FileManager.default.createDirectory(
                at: root, withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            let name =
                UUID().uuidString + "-"
                + AppDataBackupRules.fileName(
                    appName: entry.name, date: Date())
            let destination = root.appendingPathComponent(name)
            try FileManager.default.copyItem(at: sharedArchive, to: destination)
            let values = try destination.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                let bytes = values.fileSize, bytes > 0,
                try InstallPipeline.artifactSHA256(at: destination) == digest
            else {
                try? FileManager.default.removeItem(at: destination)
                return "The copied archive did not match the verified device archive."
            }
            let archive = AppDataArchive(
                bundleIdentifier: bundleIdentifier,
                appName: entry.name,
                archivePath: destination.path,
                createdAt: Date(),
                bytes: bytes,
                state: .backingUp,
                access: access,
                includedPaths: validated.paths,
                archiveSHA256: digest)
            guard appDataArchiveStore.record(archive) else {
                try? FileManager.default.removeItem(at: destination)
                return appDataArchiveStore.errorMessage
                    ?? "The archive metadata could not be saved; the app was not removed."
            }
            do {
                try await deviceLink.uninstallApplication(bundleIdentifier: bundleIdentifier)
            } catch {
                _ = appDataArchiveStore.setState(.failed, for: bundleIdentifier)
                return "The data archive is safe, but app removal failed. The app remains installed: \(error.localizedDescription)"
            }
            guard appDataArchiveStore.setState(.offloaded, for: bundleIdentifier) else {
                return
                    "The app was removed and the archive remains on disk, but the offload state could not be persisted. Reopen Library and verify the archive record."
            }
            _ = await refreshDevicePresence()
            return AppDataArchiveManager.offloadSummary(
                appDataArchiveStore.archive(for: bundleIdentifier)!)
        } catch {
            return "The app-data archive could not be retained safely; the app was not removed: \(error.localizedDescription)"
        }
    }

    /// Restores data only after a complete device listing proves that the
    /// matching app has been reinstalled. The verified archive is retained.
    func restoreAppData(bundleIdentifier: String) async -> String {
        guard let record = appDataArchiveStore.archive(for: bundleIdentifier) else {
            return "No app-data archive is recorded for this app."
        }
        guard record.state == .offloaded || record.state == .failed else {
            return "This app-data archive is not ready to restore."
        }
        guard case .ready = await deviceLink.state else {
            return "Connect the authenticated target device before restoring app data."
        }
        guard case .listed(let listing) = await deviceLink.installedApps(),
            listing.provenance.completeness == .complete,
            listing.apps.contains(where: { $0.bundleIdentifier == bundleIdentifier })
        else {
            return "Reinstall the app first. A complete device listing must confirm the matching bundle ID before restoring its data."
        }
        let archiveURL: URL
        do {
            archiveURL = try appDataArchiveStore.verifiedArchiveURL(
                for: bundleIdentifier)
        } catch {
            return "The saved archive failed SHA-256 or manifest verification: \(error.localizedDescription)"
        }
        guard appDataArchiveStore.setState(.reactivating, for: bundleIdentifier) else {
            return appDataArchiveStore.errorMessage
                ?? "The restore state could not be saved. No device data was changed."
        }
        do {
            try await deviceLink.restoreAppData(
                from: archiveURL, bundleIdentifier: bundleIdentifier)
            guard appDataArchiveStore.setState(.restored, for: bundleIdentifier) else {
                return "The device restored the app data, but the Library archive state could not be saved."
            }
            return "App data restored for \(record.appName). The verified archive was retained."
        } catch {
            _ = appDataArchiveStore.setState(.failed, for: bundleIdentifier)
            return "App-data restore failed; the verified archive remains available: \(error.localizedDescription)"
        }
    }

    /// Renews every embedded app/extension profile as one guarded transaction.
    /// The new Apple-issued grants must preserve App ID, entitlements, certificate
    /// continuity and target-device eligibility before any Misagent operation begins.
    func refreshProfilesOnly(bundleIdentifier: String) async -> String {
        guard
            let entry = libraryStore.entries.first(where: {
                $0.bundleIdentifier == bundleIdentifier
            }), let packageURL = entry.packageURL,
            packageURL.isFileURL,
            let packageValues = try? packageURL.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
            packageValues.isRegularFile == true, packageValues.isSymbolicLink != true
        else { return "A safe retained IPA is required for profile-only refresh." }

        let state = await deviceLink.state
        guard case .ready(let deviceUDID) = state else {
            return "Connect the target device through authenticated RemotePairing before refreshing profiles."
        }
        guard let session = signingStore.nativeAppleSession,
            let team = signingStore.nativeAppleTeamIdentifier(for: session)
        else {
            return "A verified native Apple Developer Portal session and selected Developer Program team are required."
        }
        await signingStore.checkRevocation()
        guard let identity = signingStore.preferredIdentity,
            let revocation = signingStore.revocationStatus(for: identity),
            revocation.isFreshVerifiedGood(for: identity.certificateDER)
        else {
            return
                "Profile-only refresh requires a fresh, cryptographically verified OCSP good response for the signing certificate. Recheck certificate status or use a full re-sign with a healthy identity."
        }
        if let certificateExpiry = identity.notAfter, certificateExpiry <= Date() {
            return
                "The signing certificate has expired. A provisioning profile cannot renew an expired certificate; issue or import a new certificate and perform a full re-sign."
        }

        let embedded: [(bundleIdentifier: String, displayName: String, profile: ProvisioningProfile)]
        do {
            let reader = try FileBackedZipArchiveReader(contentsOf: packageURL)
            let profileEntries = reader.entries.filter {
                !$0.isDirectory && !$0.isSymbolicLink
                    && $0.name.hasSuffix("/embedded.mobileprovision")
                    && $0.name.hasPrefix("Payload/")
                    && ($0.name.contains(".app/") || $0.name.contains(".appex/"))
            }
            guard !profileEntries.isEmpty, profileEntries.count <= 32,
                profileEntries.allSatisfy({
                    $0.uncompressedSize > 0
                        && $0.uncompressedSize <= Int64(ProvisioningProfile.maximumImportSize)
                })
            else {
                return "The retained IPA has no bounded embedded profile set to renew."
            }
            let staging = FileManager.default.temporaryDirectory
                .appendingPathComponent("KagiStore-ProfileRefresh-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: staging) }
            try reader.extract(
                prefix: "Payload/", to: staging,
                limits: ArchiveExtractionLimits(
                    maximumEntryCount: 100_000,
                    maximumEntryBytes: 2 * 1_024 * 1_024 * 1_024,
                    maximumTotalBytes: 2 * 1_024 * 1_024 * 1_024,
                    minimumFreeBytes: 64 * 1_024 * 1_024))
            var results: [(String, String, ProvisioningProfile)] = []
            var seen = Set<String>()
            for profileEntry in profileEntries {
                let relativeProfilePath = String(profileEntry.name.dropFirst("Payload/".count))
                let profileURL = staging.appendingPathComponent(relativeProfilePath)
                let root = profileURL.deletingLastPathComponent()
                let infoURL = root.appendingPathComponent("Info.plist")
                let infoValues = try infoURL.resourceValues(
                    forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                let profileValues = try profileURL.resourceValues(
                    forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard infoValues.isRegularFile == true, infoValues.isSymbolicLink != true,
                    let infoSize = infoValues.fileSize, infoSize > 0, infoSize <= 4 * 1_024 * 1_024,
                    profileValues.isRegularFile == true, profileValues.isSymbolicLink != true,
                    let profileSize = profileValues.fileSize,
                    profileSize > 0, profileSize <= ProvisioningProfile.maximumImportSize,
                    let infoData = try? Data(contentsOf: infoURL),
                    let info = try? PropertyListSerialization.propertyList(
                        from: infoData, options: [], format: nil) as? [String: Any],
                    let rawBundleID = info["CFBundleIdentifier"] as? String,
                    BundleIdentifierPolicy.isValid(rawBundleID),
                    seen.insert(rawBundleID).inserted
                else { return "An embedded app or extension has invalid or duplicate bundle metadata." }
                let profileData = try Data(contentsOf: profileURL)
                let profile = try ProvisioningProfile.parse(profileData)
                // The existing profile may be expired; its signed grant
                // must remain verifiable, but expiry is the reason for renewal.
                // The signing certificate itself must still be in date.
                guard profile.signatureVerified,
                    profile.applicationIdentifier != nil,
                    !profile.developerCertificates.isEmpty,
                    profile.covers(bundleIdentifier: rawBundleID),
                    profile.matches(teamIdentifier: team),
                    profile.developerCertificates.contains(identity.certificateDER),
                    profile.isEligible(forDeviceUDID: deviceUDID)
                else {
                    return "The current profile for \(rawBundleID) is not verified for the selected team, identity and device."
                }
                let displayName =
                    (info["CFBundleDisplayName"] as? String)
                    ?? (info["CFBundleName"] as? String)
                    ?? rawBundleID
                results.append((rawBundleID, String(displayName.prefix(160)), profile))
            }
            guard results.contains(where: { $0.bundleIdentifier == bundleIdentifier }) else {
                return "The retained IPA does not contain the main app's embedded profile."
            }
            embedded = results
        } catch {
            return "The retained IPA's embedded profiles could not be inspected safely: \(error.localizedDescription)"
        }

        let deviceProfiles: [RemotePairingProvisioningProfileSummary]
        do {
            deviceProfiles = try await deviceLink.provisioningProfiles()
        } catch {
            return "The authenticated device profile inventory could not be read: \(error.localizedDescription)"
        }
        let deviceProfileIDs = Set(
            deviceProfiles.filter(\.signatureVerified).map {
                $0.uuid.lowercased()
            })
        guard
            embedded.allSatisfy({
                deviceProfileIDs.contains($0.profile.uuid.lowercased())
            })
        else {
            return
                "The installed device profile inventory does not contain every embedded app/extension profile. Profile-only renewal was refused."
        }

        var replacements:
            [(
                bundleIdentifier: String,
                old: ProvisioningProfile,
                new: ProvisioningProfile
            )] = []
        for item in embedded {
            guard
                let renewed = await signingStore.requestProfileForRefresh(
                    bundleIdentifier: item.bundleIdentifier,
                    displayName: item.displayName,
                    teamIdentifier: team,
                    deviceUDID: deviceUDID)
            else {
                return signingStore.lastError
                    ?? "Apple did not issue a replacement profile for \(item.bundleIdentifier)."
            }
            if let reason = ProfileOnlyRefreshCompatibility.incompatibility(
                current: item.profile, renewed: renewed,
                deviceUDID: deviceUDID, now: Date())
            {
                return "Profile-only refresh was refused for \(item.bundleIdentifier): \(reason)"
            }
            replacements.append(
                (
                    bundleIdentifier: item.bundleIdentifier,
                    old: item.profile,
                    new: renewed
                ))
        }

        var attemptedPairs: [(old: ProvisioningProfile, new: ProvisioningProfile)] = []
        do {
            for pair in replacements {
                attemptedPairs.append((pair.old, pair.new))
                try await deviceLink.installProvisioningProfile(pair.new.rawData)
            }
            let deviceAfterRefresh = try await deviceLink.provisioningProfiles()
            let accepted = Dictionary(
                deviceAfterRefresh.map { ($0.uuid.lowercased(), $0) },
                uniquingKeysWith: { _, latest in latest })
            guard
                replacements.allSatisfy({ pair in
                    guard let summary = accepted[pair.new.uuid.lowercased()] else { return false }
                    return summary.signatureVerified
                        && summary.expirationDate == pair.new.expirationDate
                })
            else {
                throw StoreError.profileUnavailable(
                    "Misagent did not confirm every renewed profile in the device profile inventory.")
            }
        } catch {
            for pair in attemptedPairs.reversed() {
                if pair.old.uuid.caseInsensitiveCompare(pair.new.uuid) == .orderedSame {
                    try? await deviceLink.installProvisioningProfile(pair.old.rawData)
                } else {
                    try? await deviceLink.removeProvisioningProfile(identifier: pair.new.uuid)
                }
            }
            return
                "The device did not accept every renewed profile. Rollback of already-installed profile changes was attempted; reconnect and verify the device profile list before retrying. \(error.localizedDescription)"
        }

        // Persist every verified profile locally before retiring any old device
        // grant. If local persistence is partial, both old and new device profiles
        // remain available so signing can recover without losing the prior grant.
        let localPersistenceResults = replacements.map {
            signingStore.persistVerifiedRenewedProfile($0.new)
        }
        guard localPersistenceResults.allSatisfy({ $0 }) else {
            return
                "The device accepted the renewed profiles, but one or more local profile records could not be persisted. The previous device profiles were retained; review Profile → Certificates and retry before signing."
        }

        let profileExpiries = replacements.map {
            LibraryEntry.ProfileExpiryRecord(
                bundleIdentifier: $0.bundleIdentifier,
                expiresAt: $0.new.expirationDate)
        }
        guard
            libraryStore.recordProfileRefresh(
                bundleIdentifier: bundleIdentifier, profileExpiries: profileExpiries)
        else {
            return
                "The device and local signing store accepted the renewed profiles, but Library expiry persistence failed. Previous device profiles were retained; reopen Library and reconcile profile state before retrying."
        }

        // Retire old UUIDs only after device verification, local persistence and
        // Library persistence have all succeeded. Cleanup is best-effort: an old
        // profile left behind is safer than deleting the last usable grant.
        var cleanupFailures = 0
        for pair in replacements where pair.old.uuid.caseInsensitiveCompare(pair.new.uuid) != .orderedSame {
            do {
                try await deviceLink.removeProvisioningProfile(identifier: pair.old.uuid)
            } catch {
                cleanupFailures += 1
            }
        }
        if cleanupFailures > 0 {
            return
                "Profile-only refresh completed for \(replacements.count) app/extension profile(s). \(cleanupFailures) obsolete profile(s) could not be removed and remain installed; the renewed grants are active. The installed app package was not re-signed."
        }
        return
            "Profile-only refresh completed for \(replacements.count) app/extension profile(s). The installed app package was not re-signed."
    }

    /// Takes one device listing and hands the *same* result to the Library and
    /// the installation queue.
    ///
    /// One fetch, one page, two consumers: neither store queries the device on
    /// its own, so they cannot reconcile different snapshots. Without an active
    /// authenticated provider session the outcome remains unavailable and no
    /// operation is marked installed.
    @discardableResult
    func refreshDevicePresence(now: Date = Date()) async -> DeviceListingApply {
        // The device the app already treats as its target, so a page from any
        // other device is refused rather than applied.
        let expectation = DeviceListingExpectation(
            deviceUDID: InstallTargetResolver.deviceUDID(
                pairingRecords: pairingStore.records))
        let refresh = await deviceListingService.refresh(
            expectation: expectation, now: now)
        let diagnostics = await deviceListingService.linkDiagnostics()
        libraryStore.applyDevicePresence(
            refresh.outcome,
            snapshot: refresh.snapshot,
            diagnostics: diagnostics,
            now: now)
        if case .applied = refresh.outcome {
            appDataArchiveStore.reconcile(with: refresh.listing)
        }
        await downloadStore.applyDeviceListing(
            refresh.listing, expectation: expectation, now: now)
        return refresh.outcome
    }

    /// First-run work: load persisted stores and warm the catalog.
    func bootstrap() async {
        guard !bootstrapped else { return }
        bootstrapped = true

        // The package is already installed when this process runs. Start at the
        // initialization checkpoint, or resume the last unfinished step.
        var bootstrapCheckpoint: BootstrapState? = nil
        do {
            let current = try bootstrapProgressStore.startIfNeeded(initialState: .initialize)
            bootstrapCheckpoint =
                current == .install
                ? try bootstrapProgressStore.advance(to: .initialize)
                : current
        } catch {
            log.notice("bootstrap", "The saved bootstrap checkpoint could not be restored.")
        }

        // Point the diagnostic ring at its file before anything logs, so the lines
        // that explain a failed launch survive the next one.
        await AppDiagnosticLogger.shared.configure(
            storageURL: Self.workspaceDirectory
                .appendingPathComponent("Diagnostics", isDirectory: true)
                .appendingPathComponent("diagnostic-log.jsonl"))

        // Restore persisted data and the last accepted source manifests before
        // optional credential lookup, cleanup, or network work. The refreshed
        // catalog replaces this snapshot later; a partial failure never clears it.
        await sourceStore.load()
        libraryManagementStore.load()
        libraryStore.load()
        appDataArchiveStore.load()
        do {
            try automationCoordinator.load()
            try? BackgroundRefresh.schedule()
        } catch {
            log.error("automation", "Saved automation rules could not be restored; automation remains disabled.")
        }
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
        recoverPendingCertificateHandoff()
        cleanupStaleIncomingCertificateArtifacts()
        await pairingStore.reload()
        clipboardWatcher.migrateToAutoDetectKeyIfNeeded()
        if bootstrapCheckpoint == .initialize {
            do {
                try bootstrapProgressStore.advance(to: .validate)
            } catch {
                log.notice("bootstrap", "First-launch initialization finished, but its validation checkpoint could not be saved.")
            }
        }
        if clipboardWatcher.isEnabled {
            clipboardWatcher.start()
        }
        if UserDefaults.standard.bool(forKey: Self.webDAVEnabledKey) {
            do {
                _ = try startSavedWebDAVServer()
            } catch {
                log.notice("webdav", "Saved WebDAV service could not start; open Automation Center to review its settings.")
            }
        }
        isReadyForAutomation = true
        // Run persisted work only after the install queue, signing store and
        // paired-device records are restored. This prevents a recovered full
        // refresh job from being admitted before its delivery services exist.
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.automationCoordinator.run(trigger: .profileExpiry)
            if self.sourceStore.hasDueSources(policy: self.settingsStore.refreshPolicy) {
                _ = await self.automationCoordinator.run(trigger: .sourceRefreshDue)
            }
            _ = await self.automationCoordinator.run(trigger: .scheduled)
            _ = await self.automationCoordinator.run(trigger: .appLaunch)
        }
    }

    /// Registers a detail request before publishing its identifier so retained
    /// tabs can determine ownership without racing for the same bundle ID.
    /// Whether a queued profile renewal has an identity to sign with.
    ///
    /// A background task may not open a sheet, so it has to know *before* it
    /// reports a renewal whether one is possible: with no imported identity the
    /// honest answer is "sign-in needed", not a success.
    var certificatesAreUsableForRefresh: Bool {
        !signingStore.identities.isEmpty && !signingStore.profiles.isEmpty
    }

    func requestAppDetail(bundleIdentifier: String, sourceURL: URL? = nil, tab: RootTab) {
        guard tab == .apps || tab == .games else { return }
        pendingAppDetailRequest = AppDetailNavigationRequest(
            bundleIdentifier: bundleIdentifier,
            sourceURL: sourceURL,
            tab: tab)
        // Keep the root destination paired with the request at its source.
        pendingRoute = tab == .games ? .games : .apps
    }

    /// Called only after the target tab has located the requested catalog entry.
    /// The request is consumed as one value, and only by its designated tab.
    func consumeAppDetail(for tab: RootTab, category: AppCategory) -> AppDetailNavigationRequest? {
        guard let request = pendingAppDetailRequest,
            AppDetailNavigation.accepts(tab, target: request.tab, category: category)
        else { return nil }
        pendingAppDetailRequest = nil
        return request
    }

    /// Dispatches `kagistore://` links: pure routes navigate, the rest are
    /// applied to their store and then land on a sensible screen.
    func handleDeepLink(_ url: URL) {
        guard let action = DeepLinkRouter.action(from: url) else {
            if url.isFileURL {
                // A vault opened into the app from Files or AirDrop goes to
                // Backup & Restore, which is the only screen that can ask for
                // the passphrase. It never goes through the package importer.
                if url.pathExtension.lowercased() == KagiVaultArchive.fileExtension {
                    let hasScope = url.startAccessingSecurityScopedResource()
                    defer { if hasScope { url.stopAccessingSecurityScopedResource() } }
                    if let data = try? Data(contentsOf: url, options: .mappedIfSafe),
                        KagiVaultArchive.isVault(data)
                    {
                        pendingVaultBytes = data
                        pendingRoute = .settings
                    } else {
                        importStatus = "That file is not a KagiStore vault."
                    }
                    return
                }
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
        case .route(let route):
            pendingRoute = route
        case .installRemote, .addSource, .certificate, .pairingRecord:
            // Described first, applied only on confirmation.
            pendingInboundRequest = inboundRequest(for: action)
            pendingRoute = inboundDestination(for: action)
        case .refresh:
            pendingRoute = .store
            Task { await AppNavigation.apply(action, environment: self) }
        case .importStaged(let tickets, let link):
            Task { await claimStagedImports(tickets: tickets, link: link) }
        }
    }

    /// Wording for a confirmation prompt, built from the link's own payload.
    ///
    /// Nothing is summarised beyond what the link actually carries: a host, a
    /// byte count and a bundle name are facts the person can act on, and a
    /// promise like "trusted source" would not be one.
    private func inboundRequest(for action: DeepLinkRouter.Action) -> InboundRequest {
        switch action {
        case .installRemote(let url):
            let name = url.lastPathComponent.isEmpty ? url.host ?? "a package" : url.lastPathComponent
            return InboundRequest(
                action: action,
                title: "Install a package from a link?",
                detail: "\(name) from \(url.host ?? "an unknown host")",
                confirmTitle: "Install")
        case .addSource(let url):
            return InboundRequest(
                action: action,
                title: "Add a source from a link?",
                detail: url.host ?? url.absoluteString,
                confirmTitle: "Add source")
        case .certificate(let data, _):
            return InboundRequest(
                action: action,
                title: "Import a signing certificate from a link?",
                detail: "\(ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)) .p12",
                confirmTitle: "Import")
        case .pairingRecord(let data):
            return InboundRequest(
                action: action,
                title: "Trust a pairing record from a link?",
                detail: "\(ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)) pairing record",
                confirmTitle: "Import")
        case .openApp, .route, .refresh, .importStaged:
            return InboundRequest(
                action: action,
                title: "Open this link?",
                detail: "",
                confirmTitle: "Open")
        }
    }

    /// The screen that shows the result of a confirmed request.
    private func inboundDestination(for action: DeepLinkRouter.Action) -> AppRoute {
        switch action {
        case .installRemote: return .store
        case .addSource: return .sources
        case .certificate: return .certificates
        case .pairingRecord: return .pairing
        case .openApp, .route, .refresh, .importStaged: return .library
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
        archivePreparationProgress.append(
            .init(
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
            deliver: { url, request, operationID, progress in
                try await EnvironmentDelivery.deliver(
                    url: url, request: request, operationID: operationID,
                    workspace: workspace,
                    inspector: inspector,
                    server: installServer,
                    progress: progress)
            },
            preflightDelivery: { [weak self] request in
                guard request.channel == .tunnel else { return }
                guard let self else {
                    throw InstallFailure.channelUnavailable(
                        "The installation environment is no longer available.")
                }
                try await self.prepareDirectDeviceInstall(request)
            },
            material: { request in
                // The expected bundle identifier is revalidated against the
                // inspected package before signing. Use it as a hint so the
                // user's per-app Apple account preference is honored.
                try await signing.signingMaterial(
                    identityReference: request.identityReference,
                    bundleHint: request.expectedBundleIdentifier)
            },
            log: StoreLog.shared
        )
    }

    /// Authenticates the selected RemotePairing target before signing begins.
    /// Discovery metadata is used only as a locator; Pair-Verify remains the
    /// identity proof performed by the provider.
    private func prepareDirectDeviceInstall(_ request: InstallRequest) async throws {
        guard let requestedUDID = request.deviceUDID, !requestedUDID.isEmpty,
            let record = pairingStore.records.first(where: {
                $0.deviceUDID.caseInsensitiveCompare(requestedUDID) == .orderedSame
                    && $0.format == .remotePairing
                    && $0.identityKind == .deviceIdentifier
            })
        else {
            throw InstallFailure.channelUnavailable(
                "Choose a saved RemotePairing record with a verified device identifier in Device Center before using direct installation.")
        }

        let trustStore = RemotePairingPeerTrustStore(vault: credentialVault)
        let trustPin: RemotePairingPeerTrustPin
        do {
            trustPin = try trustStore.load(deviceUDID: record.deviceUDID)
        } catch {
            throw InstallFailure.channelUnavailable(
                "Confirm and save this device's full Ed25519 peer fingerprint in Device Center before installing.")
        }

        let controller = RemotePairingPacketTunnelController()
        let activeUDID = try? await controller.activeDeviceUDID()
        let activeStatus = try? await controller.providerStatus()
        if activeUDID?.caseInsensitiveCompare(record.deviceUDID) == .some(.orderedSame),
            activeStatus == "connected"
        {
            return
        }
        if activeUDID != nil {
            do {
                try await controller.stop()
            } catch {
                throw InstallFailure.channelUnavailable(
                    "The previous device tunnel could not be safely stopped: \(error.localizedDescription)")
            }
        }

        let discovered: [DiscoveredDevice]
        do {
            discovered = try await DeviceDiscoveryService().discover(timeout: 8)
        } catch {
            throw InstallFailure.channelUnavailable(
                "Nearby RemotePairing discovery failed. Keep the device awake on the same local network and allow Local Network access.")
        }
        let candidates = discovered.filter {
            $0.serviceType == DeviceDiscoveryService.remotePairingServiceType
                && $0.serviceName.caseInsensitiveCompare(record.deviceName) == .orderedSame
        }
        guard candidates.count == 1, let device = candidates.first else {
            throw InstallFailure.channelUnavailable(
                candidates.isEmpty
                    ? "The saved device is not advertising RemotePairing nearby. Open its pairing services and retry."
                    : "More than one nearby device has this saved name. Open Device Center and connect to the intended device explicitly.")
        }
        do {
            try await controller.start(
                device: device,
                pairingRecord: record,
                trustPin: trustPin,
                vault: credentialVault)
        } catch {
            throw InstallFailure.channelUnavailable(
                "The authenticated device tunnel could not be started: \(error.localizedDescription)")
        }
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
