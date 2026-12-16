// Copyright (c) KagiStore. All rights reserved.

import CoreSigner
import CoreSpotlight
import Foundation
import KagiFoundation
import KagiStoreMachO
import KagiStoreNetwork
import Observation
import Signing
import Storage
import SwiftData
import UIKit
import WidgetKit

struct SigningActivity: Identifiable, Equatable, Sendable {
    /// Which step of the install flow the work is in, shown by the floating progress capsule.
    enum Phase: Equatable, Sendable {
        case signing
        case installing
    }

    let id: UUID
    let name: String
    let startedAt: Date
    let phase: Phase

    init(id: UUID = UUID(), name: String, startedAt: Date, phase: Phase = .signing) {
        self.id = id
        self.name = name
        self.startedAt = startedAt
        self.phase = phase
    }
}

/// Owns application-scoped dependencies and coordinates automation entry points.
@MainActor @Observable
public final class AppContainer {
    static let certificateHealthStorageKey = CertificateHealthSummary.storageKey
    nonisolated static let maximumIncomingCredentialFileSize = Int64(URLSchemeRouter.maximumCertificateFileSize)

    let persistence: PersistenceController
    let vault: KeychainVault
    let logger: KagiLogger
    let diagnostics: DiagnosticLogger
    public let tabs: TabRouter
    let downloads: DownloadManager
    let configuration: AppConfiguration
    let ocspChecker: OCSPRevocationChecker
    let udidMatcher: UDIDMatcher
    let preSignValidator: PreSignValidator
    let ipaSlimmer: IPASlimmer
    let certificateSigner: CertificateSigningService
    let coreCodeSigner: CoreCodeSigner
    let appleIDSigner: AppleIDSigningService
    let tweakService: TweakLibraryService
    let tweakInspector: TweakDependencyInspector
    let ipaTweakExtractor: IPATweakExtractor
    let transferHubServer: TransferHubServer
    let pairingFileStore: PairingFileStore
    let loopbackTunnelServer: LoopbackTunnelServer
    @ObservationIgnored private(set) var loopbackTunnelLifecycle: LoopbackTunnelLifecycle?
    @ObservationIgnored private(set) lazy var installationCoordinator = InstallationCoordinator(
        pairingFileStore: pairingFileStore
    )
    let jitEnabler: JITEnablerService
    let gpxRouteSimulation: GPXRouteSimulationController
    let urlSchemeRouter: URLSchemeRouter
    var pendingCertificateHandoffURL: URL?
    var pendingCertificateHandoffPassword: String?
    let clipboardWatcher: ClipboardWatcher
    @ObservationIgnored private(set) lazy var autoRefreshScheduler: AutoRefreshScheduler = AutoRefreshScheduler(
        identifier: "\(configuration.bundleIdentifier).refresh",
        refreshOperation: { [weak self] in
            guard let self else { return }
            _ = try await self.performAutomaticRefresh()
        }
    )
    private(set) var automationMessage: String?
    private(set) var activeSigningOperations = 0
    private(set) var signingTasks: [SigningActivity] = []
    /// Serializes background signing and renewal jobs across import, refresh, and self-healing entry points.
    let backgroundSigningQueue = MainActorSerialGate()

    var activeWorkCount: Int { downloads.activeCount + activeSigningOperations }

    @discardableResult
    func beginSigningActivity(name: String, phase: SigningActivity.Phase = .signing) -> UUID {
        let activity = SigningActivity(name: name, startedAt: .now, phase: phase)
        signingTasks.insert(activity, at: 0)
        activeSigningOperations += 1
        return activity.id
    }

    func endSigningActivity(_ id: UUID) {
        signingTasks.removeAll { $0.id == id }
        activeSigningOperations = max(0, signingTasks.count)
        if activeSigningOperations == 0 {
            pruneSupersededSignedArchives(in: persistence.container.mainContext)
        }
        Task { await scheduleExpiryReminders() }
    }

    // Dependency construction stays grouped to make the container's startup wiring explicit.
    // swiftlint:disable:next function_body_length
    public init(
        persistence: PersistenceController,
        vault: KeychainVault = KeychainVault(),
        tabs: TabRouter = TabRouter(),
        configuration: AppConfiguration = AppConfiguration()
    ) {
        UserDefaults.standard.register(defaults: [
            SettingsStorageKeys.signedArchiveRetentionPolicy: SignedArchiveRetentionPolicy.defaultPolicy.rawValue
        ])
        self.persistence = persistence
        self.vault = vault
        self.tabs = tabs
        self.configuration = configuration
        let activityLogger = KagiLogger(subsystem: Bundle.main.bundleIdentifier ?? "app.diagnostics")
        self.logger = activityLogger
        self.diagnostics = .shared
        let maxConcurrentDownloads = UserDefaults.standard.object(forKey: "downloads.maxConcurrent") as? Int ?? 2
        let downloadManager = DownloadManager(maximumConcurrentDownloads: maxConcurrentDownloads)
        self.downloads = downloadManager
        downloadManager.activityHandler = { event in
            Task {
                switch event {
                case .started:
                    await activityLogger.record(.downloadStarted)
                case .completed:
                    AppHaptics.completion()
                    await activityLogger.record(.downloadCompleted)
                case .failed:
                    AppHaptics.error()
                    await activityLogger.record(.downloadFailed)
                }
            }
        }
        self.ocspChecker = OCSPRevocationChecker()
        self.udidMatcher = UDIDMatcher()
        self.preSignValidator = PreSignValidator()
        self.ipaSlimmer = IPASlimmer()
        self.tweakInspector = TweakDependencyInspector()
        self.tweakService = TweakLibraryService(inspector: self.tweakInspector)
        self.ipaTweakExtractor = IPATweakExtractor(inspector: self.tweakInspector)
        self.certificateSigner = CertificateSigningService(
            preSignValidator: self.preSignValidator,
            ipaSlimmer: self.ipaSlimmer,
            tweakService: self.tweakService
        )
        self.coreCodeSigner = CoreCodeSigner()
        self.appleIDSigner = AppleIDSigningService(certificateSigner: self.certificateSigner)

        let fileManager = FileManager.default
        let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? documents
        let importsDirectory = documents.appendingPathComponent("Library/IPAs", isDirectory: true)
        let tweaksDirectory = documents.appendingPathComponent("TweakVault", isDirectory: true)
        let pairingDirectory = support
            .appendingPathComponent("KagiStore", isDirectory: true)
            .appendingPathComponent("PairingFiles", isDirectory: true)
        try? fileManager.createDirectory(at: importsDirectory, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: tweaksDirectory, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: pairingDirectory, withIntermediateDirectories: true)
        self.transferHubServer = TransferHubServer(
            rootDirectory: importsDirectory,
            tweakVaultDirectory: tweaksDirectory
        )
        self.pairingFileStore = PairingFileStore(directory: pairingDirectory)
        let tunnelIdentityStore = LoopbackTunnelIdentityStore(
            service: "\(configuration.bundleIdentifier).LoopbackTunnel"
        )
        let loopbackResponder = LoopbackTunnelServer(identityStore: tunnelIdentityStore)
        self.loopbackTunnelServer = loopbackResponder
        self.loopbackTunnelLifecycle = LoopbackTunnelLifecycle(responder: loopbackResponder)
        self.jitEnabler = JITEnablerService(transport: LockdownJITTransport())
        self.gpxRouteSimulation = GPXRouteSimulationController()
        self.urlSchemeRouter = URLSchemeRouter(applicationScheme: configuration.urlScheme)
        self.clipboardWatcher = ClipboardWatcher()
        _ = self.autoRefreshScheduler

        Task { [weak self] in
            await KagiAppIntentActionRegistry.shared.register { [weak self] action in
                guard let self else { throw KagiError.unavailable("KagiStore is no longer active.") }
                return try await self.performAutomation(action)
            }
        }
    }

    var anisetteRequestTimeout: TimeInterval {
        let storedValue = UserDefaults.standard.object(forKey: "anisetteRequestTimeoutSeconds") as? Int ?? 30
        return TimeInterval(min(max(storedValue, 10), 60))
    }

    var jitScriptStoreDirectory: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? documentsDirectory
        return support.appendingPathComponent("KagiStore/JITScripts", isDirectory: true)
    }

    func makeJITScriptStore() throws -> JITScriptStore {
        try JITScriptStore(directory: jitScriptStoreDirectory)
    }

    var pairingFilesDirectory: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? documentsDirectory
        return support.appendingPathComponent("KagiStore", isDirectory: true)
            .appendingPathComponent("PairingFiles", isDirectory: true)
    }

    var tweakVaultDirectory: URL {
        let directory = documentsDirectory.appendingPathComponent("TweakVault", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    var signedArchivesDirectory: URL {
        let directory = documentsDirectory.appendingPathComponent("SignedIPAs", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    var virtualSandboxDirectory: URL {
        let directory = documentsDirectory.appendingPathComponent(
            AppContainerRuntime.containerFolderName,
            isDirectory: true
        )
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    var virtualContainerProfilesIndexURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? documentsDirectory
        let directory = support.appendingPathComponent("KagiStore", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("container-profiles.json")
    }

    var virtualContainerProfileStore: VirtualContainerProfileStore {
        VirtualContainerProfileStore(
            metadataURL: virtualContainerProfilesIndexURL,
            legacyRootDirectory: virtualSandboxDirectory
        )
    }

    var importedArchivesDirectory: URL {
        let directory = documentsDirectory.appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("IPAs", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// Guests installed in app-container workspaces, surfaced by the Library's container tab.
    func appContainerGuests() -> [AppContainerRuntime.GuestApp] {
        makeAppContainerRuntime().guests()
    }

    /// Shared runtime configuration for the legacy/default profile.
    func makeAppContainerRuntime() -> AppContainerRuntime {
        AppContainerRuntime(rootDirectory: virtualSandboxDirectory)
    }

    /// Returns a runtime whose guest index and files are isolated from other profiles.
    func makeAppContainerRuntime(for profile: VirtualContainerProfile) -> AppContainerRuntime {
        let directory = virtualContainerProfileStore.containerDirectory(for: profile)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return AppContainerRuntime(rootDirectory: directory)
    }

    /// Credentials stored for a container profile use a distinct Keychain service namespace.
    func keychainVault(for profile: VirtualContainerProfile) -> KeychainVault {
        KeychainVault(service: profile.keychainServiceName(applicationService: configuration.bundleIdentifier))
    }

    func clearAutomationMessage() {
        automationMessage = nil
    }

    func setAutomationMessage(_ message: String) {
        automationMessage = message
    }

    func refreshCertificateHealthWidget() {
        guard let certificates = try? persistence.container.mainContext.fetch(
            FetchDescriptor<StoredCertificate>()
        ) else {
            return
        }
        publishCertificateHealth(from: certificates)
    }

    /// Consumes a one-shot navigation request written by a Control Center control.
    func consumeControlCenterNavigationRequest() {
        guard let groupIdentifier = configuration.appGroupIdentifier,
              let defaults = UserDefaults(suiteName: groupIdentifier),
              let destination = defaults.string(forKey: "pendingControlCenterDestination") else {
            return
        }
        defaults.removeObject(forKey: "pendingControlCenterDestination")
        switch destination {
        case "search": tabs.openSearch()
        case "library": tabs.select(.library)
        case "importIPA": tabs.requestLibraryImport()
        case "downloadCopiedLink": tabs.requestDownloadCopiedLink()
        case "signLatestIPA": tabs.requestSignLatestIPA()
        case "certificateDaysRemaining": tabs.selectImportDestination(.certificates)
        default: break
        }
    }

    /// Rebuilds or clears the non-sensitive Library search index according to user preference.
    func indexLibraryForSpotlight() async {
        // UI tests use an in-memory Library and must not depend on the system Spotlight service.
        guard !ProcessInfo.processInfo.arguments.contains("--uitesting") else { return }
        let enabled = UserDefaults.standard.object(forKey: "spotlightIndexingEnabled") as? Bool ?? true
        guard enabled else {
            await LibrarySpotlightIndexer.clearAll()
            return
        }
        guard let apps = try? persistence.container.mainContext.fetch(FetchDescriptor<StoredLibraryApp>()) else {
            return
        }
        await LibrarySpotlightIndexer.index(apps)
    }

    /// Opens a Library search for an item selected from Spotlight.
    func handleSpotlightActivity(_ activity: NSUserActivity) {
        guard activity.activityType == CSSearchableItemActionType,
              let identifier = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
              identifier.hasPrefix("library-"),
              let appID = UUID(uuidString: String(identifier.dropFirst("library-".count))),
              let apps = try? persistence.container.mainContext.fetch(FetchDescriptor<StoredLibraryApp>()),
              let app = apps.first(where: { $0.id == appID }) else {
            return
        }
        tabs.searchQuery = app.name
        tabs.openSearch()
    }

    func handleIncomingURL(_ url: URL) async {
        let router = urlSchemeRouter
        let route = await Task.detached(priority: .userInitiated) {
            router.route(for: url)
        }.value
        guard let route else {
            automationMessage = "This link is not supported."
            return
        }
        do {
            automationMessage = try await perform(route)
        } catch {
            automationMessage = error.localizedDescription
        }
    }

    func checkCertificateHealth() async throws -> Int {
        let context = persistence.container.mainContext
        let certificates = try context.fetch(FetchDescriptor<StoredCertificate>())
        var checkedCount = 0
        for certificate in certificates {
            guard let p12Data = try await vault.data(for: CertificateVaultKeys.p12(certificate.id)),
                  let passwordData = try await vault.data(for: CertificateVaultKeys.password(certificate.id)) else {
                continue
            }
            let password = String(data: passwordData, encoding: .utf8) ?? ""
            let profile = try await vault.data(for: CertificateVaultKeys.provision(certificate.id))
            let status = await ocspChecker.checkPKCS12(
                data: p12Data,
                password: password,
                mobileProvisionData: profile
            )
            certificate.applyRevocationStatus(status)
            checkedCount += 1
        }
        try context.save()
        publishCertificateHealth(from: certificates)
        return checkedCount
    }

}
