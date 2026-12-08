// Copyright (c) KagiStore. All rights reserved.

import CoreSpotlight
import Foundation
import KagiStoreDomain
import MachO
import Network
import Observation
import Signing
import Storage
import SwiftData
import UIKit
import WidgetKit

/// Owns application-scoped dependencies and coordinates automation entry points.
@MainActor @Observable
final class AppContainer {
    static let certificateHealthStorageKey = CertificateHealthSummary.storageKey
    nonisolated static let maximumIncomingCredentialFileSize = Int64(URLSchemeRouter.maximumCertificateFileSize)

    let persistence: PersistenceController
    let vault: KeychainVault
    let logger: KagiLogger
    let tabs: TabRouter
    let downloads: DownloadManager
    let configuration: AppConfiguration
    let ocspChecker: OCSPRevocationChecker
    let udidMatcher: UDIDMatcher
    let preSignValidator: PreSignValidator
    let ipaSlimmer: IPASlimmer
    let certificateSigner: CertificateSigningService
    let appleIDSigner: AppleIDSigningService
    let tweakService: TweakLibraryService
    let tweakInspector: TweakDependencyInspector
    let ipaTweakExtractor: IPATweakExtractor
    let transferHubServer: TransferHubServer
    let pairingFileStore: PairingFileStore
    let jitEnabler: JITEnablerService
    let urlSchemeRouter: URLSchemeRouter
    let clipboardWatcher: ClipboardWatcher
    @ObservationIgnored private(set) lazy var autoRefreshScheduler: AutoRefreshScheduler = AutoRefreshScheduler(
        identifier: "\(configuration.bundleIdentifier).refresh",
        refreshOperation: { [weak self] in
            guard let self else { return }
            try await self.performAutomaticRefresh()
        }
    )
    private(set) var automationMessage: String? = nil

    init(
        persistence: PersistenceController,
        vault: KeychainVault = KeychainVault(),
        tabs: TabRouter = TabRouter(),
        configuration: AppConfiguration = AppConfiguration()
    ) {
        self.persistence = persistence
        self.vault = vault
        self.tabs = tabs
        self.configuration = configuration
        self.downloads = DownloadManager()
        self.logger = KagiLogger(subsystem: Bundle.main.bundleIdentifier ?? "app.diagnostics")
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
        self.appleIDSigner = AppleIDSigningService(certificateSigner: self.certificateSigner)

        let fileManager = FileManager.default
        let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? documents
        let importsDirectory = documents.appendingPathComponent("ImportedIPAs", isDirectory: true)
        let pairingDirectory = support
            .appendingPathComponent("KagiStore", isDirectory: true)
            .appendingPathComponent("PairingFiles", isDirectory: true)
        try? fileManager.createDirectory(at: importsDirectory, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: pairingDirectory, withIntermediateDirectories: true)
        self.transferHubServer = TransferHubServer(rootDirectory: importsDirectory)
        self.pairingFileStore = PairingFileStore(directory: pairingDirectory)
        self.jitEnabler = JITEnablerService(transport: LockdownJITTransport())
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
        let directory = documentsDirectory.appendingPathComponent(VirtualSandboxLoader.containerFolderName, isDirectory: true)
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
        let directory = documentsDirectory.appendingPathComponent("ImportedIPAs", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// Guests installed in the virtual sandbox, surfaced by the Library's container tab.
    func virtualSandboxGuests() -> [VirtualSandboxLoader.GuestApp] {
        makeSandboxLoader().guests()
    }

    /// Shared loader configuration for the legacy/default profile.
    func makeSandboxLoader() -> VirtualSandboxLoader {
        VirtualSandboxLoader(rootDirectory: virtualSandboxDirectory)
    }

    /// Returns a sandbox whose guest index and files are isolated from other profiles.
    func makeSandboxLoader(for profile: VirtualContainerProfile) -> VirtualSandboxLoader {
        let directory = virtualContainerProfileStore.containerDirectory(for: profile)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return VirtualSandboxLoader(rootDirectory: directory)
    }

    /// Credentials stored for a container profile use a distinct Keychain service namespace.
    func keychainVault(for profile: VirtualContainerProfile) -> KeychainVault {
        KeychainVault(service: profile.keychainServiceName(applicationService: configuration.bundleIdentifier))
    }

    func clearAutomationMessage() {
        automationMessage = nil
    }

    func refreshCertificateHealthWidget() {
        guard let certificates = try? persistence.container.mainContext.fetch(FetchDescriptor<StoredCertificate>()) else {
            return
        }
        publishCertificateHealth(from: certificates)
    }

    /// Rebuilds Spotlight entries from the current Library without indexing credential material.
    func indexLibraryForSpotlight() async {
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
        tabs.searchPresented = true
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

    func performAutomaticRefresh() async throws {
        let context = persistence.container.mainContext
        let certificates = try context.fetch(FetchDescriptor<StoredCertificate>())
        let now = Date()

        try await refreshRevocationStatus(for: certificates, now: now)

        let apps = try context.fetch(FetchDescriptor<StoredLibraryApp>())
        let accounts = try context.fetch(FetchDescriptor<StoredAppleIDAccount>())
        let tweaks = try context.fetch(FetchDescriptor<StoredTweak>())
        let healthyCertificates = certificates
            .filter { $0.revocationStatus.isUsableForSigning && ($0.expirationDate ?? .distantFuture) > now }
            .sorted { ($0.expirationDate ?? .distantFuture) > ($1.expirationDate ?? .distantFuture) }
        let activeAccount = accounts.first { $0.expirationDate > now }
        let accountCredentials: AppleIDDeveloperCredentials?
        if let activeAccount,
           let data = try await vault.data(for: CertificateVaultKeys.appleIDCredentials(activeAccount.id)) {
            accountCredentials = try? JSONDecoder().decode(AppleIDDeveloperCredentials.self, from: data)
        } else {
            accountCredentials = nil
        }

        var refreshedCount = 0
        for app in apps where app.originKind == "signed" {
            try Task.checkCancellation()
            if try await renewIfNeeded(
                app: app,
                certificates: certificates,
                healthyCertificates: healthyCertificates,
                accountCredentials: accountCredentials,
                tweaks: tweaks,
                now: now
            ) {
                refreshedCount += 1
            }
        }
        try Task.checkCancellation()
        try context.save()
        publishCertificateHealth(from: certificates)
        await indexLibraryForSpotlight()
        await logger.record(refreshedCount > 0 ? .signingCompleted : .sourceRefreshCompleted)
    }

    /// Re-checks OCSP for every certificate whose cached status is older than the user's
    /// configured interval. Certificates without stored key material are skipped silently.
    private func refreshRevocationStatus(for certificates: [StoredCertificate], now: Date) async throws {
        let frequencyDays = max(1, UserDefaults.standard.integer(forKey: "ocspCheckFrequencyDays"))
        let checkInterval = TimeInterval(frequencyDays) * 86_400
        for certificate in certificates {
            try Task.checkCancellation()
            if let lastCheck = certificate.lastOCSPCheckAt,
               now.timeIntervalSince(lastCheck) < checkInterval {
                continue
            }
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
            try Task.checkCancellation()
            certificate.applyRevocationStatus(status)
        }
    }

    /// Re-signs one library app when its profile is inside the renewal window or its signing
    /// certificate was revoked. Returns `true` when a new archive replaced the old one.
    private func renewIfNeeded(
        app: StoredLibraryApp,
        certificates: [StoredCertificate],
        healthyCertificates: [StoredCertificate],
        accountCredentials: AppleIDDeveloperCredentials?,
        tweaks: [StoredTweak],
        now: Date
    ) async throws -> Bool {
        let profileExpiresSoon = app.expirationDate
            .map { $0.timeIntervalSince(now) <= AutoRefreshScheduler.renewalWindow } ?? false
        let appCertificateStatus = app.signedCertificateID.flatMap { id in
            certificates.first { $0.id == id }?.revocationStatus
        }
        let certificateRevoked: Bool
        if case .some(.revoked) = appCertificateStatus {
            certificateRevoked = true
        } else {
            certificateRevoked = false
        }
        guard profileExpiresSoon || certificateRevoked,
              let sourceArchive = app.originalArchiveURL ?? app.archiveURL,
              FileManager.default.fileExists(atPath: sourceArchive.path) else { return false }

        let preservedTweaks = tweaks
            .filter {
                app.injectedTweakNames.contains($0.name)
                    || app.injectedTweakNames.contains($0.fileURL.lastPathComponent)
            }
            .map { TweakItem(id: $0.id, name: $0.name, fileURL: $0.fileURL, isEnabled: true) }
        let signingConfiguration = SigningConfiguration(
            customBundleIdentifier: app.bundleIdentifier,
            customDisplayName: app.name,
            customVersion: app.version,
            customEntitlementsXML: app.customEntitlementsXML,
            slimmingOptions: IPASlimmingOptions(cloneSuffix: app.cloneSuffix),
            tweaks: preservedTweaks
        )

        var generatedArchiveURL: URL?
        do {
            let outcome = try await signReplacement(
                for: app,
                sourceArchive: sourceArchive,
                certificateRevoked: certificateRevoked,
                healthyCertificates: healthyCertificates,
                accountCredentials: accountCredentials,
                configuration: signingConfiguration
            )
            guard let outcome else { return false }
            generatedArchiveURL = outcome.artifact.signedIPAURL

            try Task.checkCancellation()
            let previousArchiveURL = app.archiveURL
            app.archiveURL = outcome.artifact.signedIPAURL
            generatedArchiveURL = nil
            if let previousArchiveURL,
               previousArchiveURL != sourceArchive,
               previousArchiveURL != outcome.artifact.signedIPAURL {
                try? FileManager.default.removeItem(at: previousArchiveURL)
            }
            app.signedCertificateID = outcome.certificateID
            app.signingIdentityName = outcome.artifact.signingIdentityName
            app.signedViaAppleID = outcome.artifact.signedViaAppleID
            app.signedAt = now
            app.expirationDate = outcome.artifact.expirationDate
            return true
        } catch is CancellationError {
            if let generatedArchiveURL {
                try? FileManager.default.removeItem(at: generatedArchiveURL)
            }
            throw CancellationError()
        } catch {
            if let generatedArchiveURL {
                try? FileManager.default.removeItem(at: generatedArchiveURL)
            }
            await logger.record(.signingFailed)
            return false
        }
    }

    /// Picks the replacement signing identity: a healthy certificate first, then a Free Apple ID.
    private func signReplacement(
        for app: StoredLibraryApp,
        sourceArchive: URL,
        certificateRevoked: Bool,
        healthyCertificates: [StoredCertificate],
        accountCredentials: AppleIDDeveloperCredentials?,
        configuration: SigningConfiguration
    ) async throws -> (artifact: SignedArchiveArtifact, certificateID: UUID?)? {
        if certificateRevoked,
           let replacement = healthyCertificates.first(where: { $0.id != app.signedCertificateID }),
           let p12Data = try await vault.data(for: CertificateVaultKeys.p12(replacement.id)),
           let passwordData = try await vault.data(for: CertificateVaultKeys.password(replacement.id)),
           let profileData = try await vault.data(for: CertificateVaultKeys.provision(replacement.id)) {
            let password = String(data: passwordData, encoding: .utf8) ?? ""
            let artifact = try await certificateSigner.signIPA(
                archiveURL: sourceArchive,
                p12Data: p12Data,
                p12Password: password,
                mobileProvisionData: profileData,
                configuration: configuration,
                hostOSVersion: UIDevice.current.systemVersion,
                deviceUDID: UserDefaults.standard.string(forKey: "deviceUDID"),
                revocationStatus: replacement.revocationStatus,
                outputDirectory: signedArchivesDirectory
            )
            return (artifact, replacement.id)
        }
        if let accountCredentials {
            let anisetteServerURL = accountCredentials.summary.anisetteServerURL
            let existingRecord = await AnisetteRecordVault.load(
                serverURL: anisetteServerURL,
                vault: vault
            )
            let result = try await appleIDSigner.signIPAWithAppleIDAndRecord(
                archiveURL: sourceArchive,
                credentials: accountCredentials,
                deviceUDID: UserDefaults.standard.string(forKey: "deviceUDID") ?? "",
                deviceName: UIDevice.current.name,
                configuration: configuration,
                hostOSVersion: UIDevice.current.systemVersion,
                existingAnisetteRecord: existingRecord,
                outputDirectory: signedArchivesDirectory
            )
            try await AnisetteRecordVault.save(
                result.anisetteRecord,
                serverURL: anisetteServerURL,
                vault: vault
            )
            return (result.artifact, nil)
        }
        return nil
    }

}

private final class HTTPSOnlyRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard request.url?.scheme?.lowercased() == "https", request.url?.host != nil else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}
