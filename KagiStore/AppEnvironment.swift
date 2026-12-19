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
    // Services
    let configurationStore: ConfigurationStore
    let credentialVault: CredentialVault
    let sourceClient: SourceClient
    let downloadManager: DownloadManager
    let inspector: IPAInspector
    let log: StoreLog

    // Stores
    let sourceStore: SourceStore
    let libraryStore: LibraryStore
    let downloadStore: DownloadStore
    let signingStore: SigningStore
    let settingsStore: SettingsStore
    let packageOptionsStore: PackageOptionsStore

    /// The one environment the app and Shortcuts share.
    static let shared = AppEnvironment()

    /// Navigation path pushed by deep links, consumed by the root view.
    @Published var pendingRoute: AppRoute?

    /// The pipeline the download store runs installs through; set once the
    /// environment finishes wiring its stores together.
    private(set) static var activePipeline: InstallPipeline?

    private var bootstrapped = false

    init() {
        let log = StoreLog.shared
        self.log = log
        self.configurationStore = FileConfigurationStore()
        self.credentialVault = KeychainVault()
        self.sourceClient = SourceClient(log: log)
        self.downloadManager = DownloadManager(log: log)
        self.inspector = IPAInspector()

        let configuration = (try? configurationStore.load()) ?? .default

        self.settingsStore = SettingsStore(configuration: configuration,
                                           configurationStore: configurationStore)
        self.sourceStore = SourceStore(client: sourceClient, log: log)
        self.libraryStore = LibraryStore(inspector: inspector, log: log)
        self.downloadStore = DownloadStore(manager: downloadManager, log: log)
        self.signingStore = SigningStore(vault: credentialVault, log: log)
        self.packageOptionsStore = PackageOptionsStore()

        // The install pipeline closes over the stores created above.
        Self.activePipeline = makeInstallPipeline()
    }

    /// First-run work: load persisted stores and warm the catalog.
    func bootstrap() async {
        guard !bootstrapped else { return }
        bootstrapped = true

        sourceStore.load()
        libraryStore.load()
        signingStore.load()
        await sourceStore.refreshAll()
    }

    /// Dispatches `kagistore://` links: pure routes navigate, the rest are
    /// applied to their store and then land on a sensible screen.
    func handleDeepLink(_ url: URL) {
        guard let action = DeepLinkRouter.action(from: url) else {
            log.debug("deeplink", "Unrecognized URL: \(url.absoluteString)")
            return
        }
        log.info("deeplink", "Received \(url.host ?? "link")")
        switch action {
        case .openApp(let identifier):
            pendingRoute = .appDetail(bundleIdentifier: identifier)
        case .route(let route):
            pendingRoute = route
        case .installRemote, .addSource, .refresh, .certificate:
            pendingRoute = .discover
            Task { await AppNavigation.apply(action, environment: self) }
        }
    }

    /// Builds the install pipeline with this environment's wiring.
    func makeInstallPipeline() -> InstallPipeline {
        let signing = signingStore
        let downloads = downloadManager
        return InstallPipeline(
            download: { url, destination in
                let request = DownloadRequest(url: url, destination: destination)
                let id = await downloads.enqueue(request)
                while true {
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
            },
            deliver: { url, channel in
                try await EnvironmentDelivery.deliver(
                    url: url, channel: channel,
                    workspace: AppEnvironment.workspaceDirectory)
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
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                            in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("KagiStore", isDirectory: true)
    }
}

/// Delivery helper that closes over the environment's directories.
enum EnvironmentDelivery {
    static func deliver(url: URL, channel: InstallRequest.Channel,
                        workspace: URL) async throws {
        switch channel {
        case .export:
            let exports = workspace.appendingPathComponent("Exports", isDirectory: true)
            try FileManager.default.createDirectory(at: exports,
                                                    withIntermediateDirectories: true)
            let destination = exports.appendingPathComponent(url.lastPathComponent)
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.copyItem(at: url, to: destination)
        case .tunnel:
            throw InstallFailure.channelUnavailable(
                "Pair a device in Tools → Pairing to install over the tunnel.")
        case .ota:
            // The OTA handoff needs a public manifest URL; the app prepares
            // the manifest and hands the link to the system when one is
            // configured in Settings.
            throw InstallFailure.channelUnavailable(
                "Configure a manifest base URL in Settings → Install to use OTA.")
        }
    }
}
