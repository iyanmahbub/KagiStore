import Foundation
import SwiftUI
import UIKit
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
    /// A deep-linked app detail: the shell selects the Apps tab, which
    /// opens the detail sheet once it appears and clears this.
    @Published var pendingAppDetail: String?
    /// Set when a `sources` deep link lands; the Apps tab presents
    /// source management when it appears and clears this.
    @Published var pendingSourcesOpen = false
    /// Profile Hub sheet request — set by deep links and the Profile
    /// toolbar button, presented by the root shell.
    @Published var profileRequest: ProfileSheetRequest?
    /// A `.p12` staged by the share extension, waiting for its password.
    @Published var pendingP12URL: URL?
    /// File imports currently being staged or extracted, shown as progress
    /// cards in the Library.
    @Published var activeImports: [LibraryImportController] = []
    /// Most recent import outcome, surfaced by the Library screen.
    @Published var importStatus: String?
    /// The most recent OTA install link, offered as a copy/QR fallback.
    @Published var lastInstallLink: URL?

    /// The pipeline the download store runs installs through; set once the
    /// environment finishes wiring its stores together.
    private(set) static var activePipeline: InstallPipeline?

    private var bootstrapped = false

    /// Vault key for the optional GitHub personal access token.
    static let githubTokenKey = "github-token"

    init() {
        let log = StoreLog.shared
        self.log = log
        self.configurationStore = FileConfigurationStore()
        self.credentialVault = KeychainVault()
        self.sourceClient = SourceClient(log: log)
        if let token = try? self.credentialVault.readString(forKey: Self.githubTokenKey) {
            self.sourceClient.githubToken = token
        }
        self.downloadManager = DownloadManager(log: log)
        self.inspector = IPAInspector()

        let configuration = (try? configurationStore.load()) ?? .default

        self.settingsStore = SettingsStore(configuration: configuration,
                                           configurationStore: configurationStore)

        let enforceLimit = configuration.enforcesDownloadLimit
        Task { [downloadManager] in
            await downloadManager.setByteLimit(enforceLimit
                ? DownloadManager.defaultByteLimit
                : nil)
        }
        self.sourceStore = SourceStore(client: sourceClient, log: log)
        self.libraryStore = LibraryStore(inspector: inspector, log: log)
        self.downloadStore = DownloadStore(manager: downloadManager, log: log)
        self.signingStore = SigningStore(vault: credentialVault, log: log)
        self.packageOptionsStore = PackageOptionsStore()
        self.installServer = InstallServer()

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
        clipboardWatcher.migrateToOptInDefaultIfNeeded()
        if clipboardWatcher.isEnabled {
            clipboardWatcher.start()
        }
        await sourceStore.refreshAll()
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
                        self?.importStatus = "Could not import this file: "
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
            pendingRoute = .appDetail(bundleIdentifier: identifier)
            pendingAppDetail = identifier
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
                libraryStore.importStagedPackage(at: file.url)
                importStatus = "App imported to your Library."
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
            let isPackage = link.lastPathComponent.lowercased().hasSuffix(".ipa")
                || link.lastPathComponent.lowercased().hasSuffix(".tipa")
            pendingRoute = .store
            if isPackage {
                await AppNavigation.apply(.installRemote(link), environment: self)
            } else {
                await sourceStore.addSource(url: link)
            }
        }
    }

    /// Builds the install pipeline with this environment's wiring.
    func makeInstallPipeline() -> InstallPipeline {
        let signing = signingStore
        let downloads = downloadManager
        return InstallPipeline(
            configuration: SigningConfiguration(
                selection: settingsStore.configuration.signingMode),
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
                    workspace: AppEnvironment.workspaceDirectory,
                    server: self.installServer)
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
                        workspace: URL,
                        server: InstallServer? = nil) async throws {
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
            // No public host: the package and manifest are served from
            // this device over loopback TLS, and the system installer is
            // handed the matching itms-services link.
            let link = try await LocalInstallDelivery.deliver(url: url,
                                                             server: server)
            await MainActor.run {
                AppEnvironment.shared.lastInstallLink = link
            }
        }
    }
}

/// Runs the OTA handoff against the on-device install server.
enum LocalInstallDelivery {
    @discardableResult
    static func deliver(url: URL, server: InstallServer?) async throws -> URL {
        guard let server else {
            throw InstallFailure.channelUnavailable(
                "The local install server is not available.")
        }
        let packageData: Data
        do {
            packageData = try Data(contentsOf: url)
        } catch {
            throw InstallFailure.channelUnavailable(
                "The signed package could not be read for serving: \(error.localizedDescription)")
        }
        let info: AppBundleInfo
        do {
            info = try IPAInspector().inspect(packageData)
        } catch {
            throw InstallFailure.channelUnavailable(
                "The signed package could not be inspected: \(error.localizedDescription)")
        }

        let token = InstallServer.ServedPackage.newToken()
        guard let packageLink = InstallServer.packageURL(token: token),
              let manifestLink = InstallServer.manifestURL(token: token) else {
            throw InstallFailure.channelUnavailable(
                "The local install server could not build its URLs.")
        }
        let manifest = OTAManifest.make(bundleIdentifier: info.bundleIdentifier,
                                        title: info.displayName,
                                        versionString: info.versionString,
                                        packageURL: packageLink)
        let identity: LocalInstallCA.ServerIdentity
        do {
            identity = try LocalInstallCA.serverIdentity()
            try server.start(identity: identity.identity)
        } catch {
            throw InstallFailure.channelUnavailable(
                "The local install server could not start: \(error.localizedDescription)")
        }
        server.serve(InstallServer.ServedPackage(packageURL: url,
                                                 manifestData: manifest.plist(),
                                                 token: token))
        let link: URL
        do {
            link = try OTAManifest.installLink(manifestURL: manifestLink)
        } catch {
            throw InstallFailure.channelUnavailable(
                "The itms-services link could not be built.")
        }
        StoreLog.shared.info("install", "Serving \(info.displayName) on loopback")
        await MainActor.run {
            UIApplication.shared.open(link)
        }
        return link
    }
}
