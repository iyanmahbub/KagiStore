// Copyright (c) KagiStore. All rights reserved.

import CoreDomain
import CoreInfrastructure
import Foundation
import InstallerEngine
import Observation
import SigningEngine
import SwiftData
import TweakEngine
import TransferServer
import UIKit
import WidgetKit

/// Owns application-scoped dependencies and coordinates automation entry points.
@MainActor @Observable
final class AppContainer {
    static let certificateHealthStorageKey = "certificate-health-summary-v1"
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
        self.jitEnabler = JITEnablerService(transport: UnavailableJITCommandTransport())
        self.urlSchemeRouter = URLSchemeRouter(applicationScheme: configuration.urlScheme)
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

    var importedArchivesDirectory: URL {
        let directory = documentsDirectory.appendingPathComponent("ImportedIPAs", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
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
            let status = await ocspChecker.checkPKCS12(data: p12Data, password: password, mobileProvisionData: profile)
            try Task.checkCancellation()
            certificate.applyRevocationStatus(status)
        }

        try Task.checkCancellation()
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
            let profileExpiresSoon = app.expirationDate.map { $0.timeIntervalSince(now) <= AutoRefreshScheduler.renewalWindow } ?? false
            let appCertificateStatus = app.signedCertificateID.flatMap { id in
                certificates.first(where: { $0.id == id })?.revocationStatus
            }
            let certificateRevoked: Bool
            if case .some(.revoked) = appCertificateStatus {
                certificateRevoked = true
            } else {
                certificateRevoked = false
            }
            guard profileExpiresSoon || certificateRevoked,
                  let sourceArchive = app.originalArchiveURL ?? app.archiveURL,
                  FileManager.default.fileExists(atPath: sourceArchive.path) else { continue }

            let preservedTweaks = tweaks
                .filter { app.injectedTweakNames.contains($0.name) || app.injectedTweakNames.contains($0.fileURL.lastPathComponent) }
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
                let artifact: SignedArchiveArtifact
                var newCertificateID: UUID?
                if certificateRevoked, let replacementCertificate = healthyCertificates.first(where: { $0.id != app.signedCertificateID }),
                   let p12Data = try await vault.data(for: CertificateVaultKeys.p12(replacementCertificate.id)),
                   let passwordData = try await vault.data(for: CertificateVaultKeys.password(replacementCertificate.id)),
                   let profileData = try await vault.data(for: CertificateVaultKeys.provision(replacementCertificate.id)) {
                    let password = String(data: passwordData, encoding: .utf8) ?? ""
                    artifact = try await certificateSigner.signIPA(
                        archiveURL: sourceArchive,
                        p12Data: p12Data,
                        p12Password: password,
                        mobileProvisionData: profileData,
                        configuration: signingConfiguration,
                        hostOSVersion: UIDevice.current.systemVersion,
                        deviceUDID: UserDefaults.standard.string(forKey: "deviceUDID"),
                        revocationStatus: replacementCertificate.revocationStatus,
                        outputDirectory: signedArchivesDirectory
                    )
                    newCertificateID = replacementCertificate.id
                } else if let accountCredentials {
                    artifact = try await appleIDSigner.signIPAWithAppleID(
                        archiveURL: sourceArchive,
                        credentials: accountCredentials,
                        deviceUDID: UserDefaults.standard.string(forKey: "deviceUDID") ?? "",
                        deviceName: UIDevice.current.name,
                        configuration: signingConfiguration,
                        hostOSVersion: UIDevice.current.systemVersion,
                        outputDirectory: signedArchivesDirectory
                    )
                } else {
                    continue
                }
                generatedArchiveURL = artifact.signedIPAURL
                try Task.checkCancellation()
                let previousArchiveURL = app.archiveURL
                app.archiveURL = artifact.signedIPAURL
                generatedArchiveURL = nil
                if let previousArchiveURL,
                   previousArchiveURL != sourceArchive,
                   previousArchiveURL != artifact.signedIPAURL {
                    try? FileManager.default.removeItem(at: previousArchiveURL)
                }
                app.signedCertificateID = newCertificateID
                app.signingIdentityName = artifact.signingIdentityName
                app.signedViaAppleID = artifact.signedViaAppleID
                app.signedAt = now
                app.expirationDate = artifact.expirationDate
                refreshedCount += 1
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
            }
        }
        try Task.checkCancellation()
        try context.save()
        publishCertificateHealth(from: certificates)
        await logger.record(refreshedCount > 0 ? .signingCompleted : .sourceRefreshCompleted)
    }

    private func performAutomation(_ action: KagiAppIntentAction) async throws -> String {
        switch action {
        case .refreshAllApps:
            try await autoRefreshScheduler.refreshNow()
            return "Automatic refresh finished."
        case .installIPA(let url):
            guard url.scheme?.lowercased() == "https" else {
                throw KagiError.invalidInput("IPA downloads must use HTTPS.")
            }
            let name = url.deletingPathExtension().lastPathComponent
            _ = downloads.enqueue(name: name, from: url, fileName: url.lastPathComponent)
            return "The IPA download was added to the import queue."
        case .enableJIT(let bundleIdentifier):
            guard let pairing = try await pairingFileStore.latestRecord() else {
                throw KagiError.unavailable("Import a pairing file before requesting JIT.")
            }
            try await jitEnabler.enableJIT(bundleIdentifier: bundleIdentifier, pairingData: pairing.data)
            return "JIT was enabled for the selected app."
        case .checkCertificateHealth:
            let checked = try await checkCertificateHealth()
            return "Checked \(checked) certificate(s)."
        case .importPairingFile(let fileURL):
            let data = try await readIncomingData(
                from: fileURL,
                maximumSize: Int64(PairingFileValidator.maximumFileSize)
            )
            _ = try await pairingFileStore.importFile(data, suggestedName: fileURL.deletingPathExtension().lastPathComponent)
            return "Pairing file imported."
        }
    }

    private func perform(_ route: StoreURLRoute) async throws -> String {
        switch route {
        case .installIPA(let url):
            guard url.scheme?.lowercased() == "https" else {
                throw KagiError.invalidInput("IPA downloads must use HTTPS.")
            }
            _ = downloads.enqueue(name: url.deletingPathExtension().lastPathComponent, from: url, fileName: url.lastPathComponent)
            return "The IPA download was added to the import queue."
        case .addSource(let url):
            guard url.scheme?.lowercased() == "https" else {
                throw KagiError.invalidInput("Repository URLs must use HTTPS.")
            }
            let source = StoredRepoSource(name: url.host ?? url.lastPathComponent, url: url)
            persistence.container.mainContext.insert(source)
            try persistence.container.mainContext.save()
            return "Repository added."
        case .importPairingFile(let data):
            _ = try await pairingFileStore.importFile(data)
            return "Pairing file imported."
        case .importPairingFileFromURL(let url):
            let data = try await readIncomingData(
                from: url,
                maximumSize: Int64(PairingFileValidator.maximumFileSize)
            )
            _ = try await pairingFileStore.importFile(data)
            return "Pairing file imported."
        case .importCertificate(let data):
            return try await saveIncomingCertificate(data)
        case .importCertificateFromURL(let url):
            let data = try await readIncomingData(from: url, maximumSize: Self.maximumIncomingCredentialFileSize)
            return try await saveIncomingCertificate(data)
        case .enableJIT(let bundleIdentifier):
            return try await performAutomation(.enableJIT(bundleIdentifier))
        }
    }

    private nonisolated func readIncomingData(from url: URL, maximumSize: Int64) async throws -> Data {
        guard maximumSize > 0 else { throw KagiError.invalidInput("The file size limit is invalid.") }
        if url.isFileURL {
            let didStartAccess = url.startAccessingSecurityScopedResource()
            defer {
                if didStartAccess { url.stopAccessingSecurityScopedResource() }
            }
            do {
                return try BoundedFileReader.read(from: url, maximumSize: maximumSize)
            } catch BoundedFileReader.ReadError.emptyFile {
                throw KagiError.invalidInput("The selected credential file is empty.")
            } catch BoundedFileReader.ReadError.exceedsMaximumSize {
                throw KagiError.invalidInput("The selected credential file exceeds the allowed size limit.")
            }
        }
        guard url.scheme?.lowercased() == "https", url.host != nil else {
            throw KagiError.invalidInput("Credential downloads must use HTTPS.")
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        let redirectDelegate = HTTPSOnlyRedirectDelegate()
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.httpCookieStorage = nil
        sessionConfiguration.urlCache = nil
        let session = URLSession(
            configuration: sessionConfiguration,
            delegate: redirectDelegate,
            delegateQueue: nil
        )
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              (200..<300).contains(httpResponse.statusCode),
              httpResponse.url?.scheme?.lowercased() == "https",
              httpResponse.url?.host != nil else {
            throw KagiError.unavailable("The remote file could not be downloaded over HTTPS.")
        }
        let expectedContentLength = httpResponse.expectedContentLength
        guard expectedContentLength <= maximumSize || expectedContentLength < 0 else {
            throw KagiError.invalidInput("The remote credential file exceeds the allowed size limit.")
        }

        var data = Data()
        if expectedContentLength > 0, let expectedCapacity = Int(exactly: expectedContentLength) {
            data.reserveCapacity(expectedCapacity)
        }
        for try await byte in bytes {
            try Task.checkCancellation()
            guard Int64(data.count) < maximumSize else {
                throw KagiError.invalidInput("The remote credential file exceeds the allowed size limit.")
            }
            data.append(byte)
        }
        guard !data.isEmpty else { throw KagiError.invalidInput("The remote credential file is empty.") }
        return data
    }

    private func saveIncomingCertificate(_ data: Data) async throws -> String {
        guard !data.isEmpty else { throw KagiError.invalidInput("The certificate file is empty.") }
        guard Int64(data.count) <= Self.maximumIncomingCredentialFileSize else {
            throw KagiError.invalidInput("The certificate file exceeds the 32 MiB limit.")
        }
        let directory = documentsDirectory.appendingPathComponent("IncomingCertificates", isDirectory: true)
        let destination = directory.appendingPathComponent("Certificate-\(UUID().uuidString).p12")
        try await Task.detached(priority: .utility) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: destination, options: [.atomic, .completeFileProtection])
        }.value
        return "Certificate file saved for review in \(destination.lastPathComponent). Add a matching profile in Certificates."
    }

    private func publishCertificateHealth(from certificates: [StoredCertificate]) {
        let now = Date()
        let activeCertificate = certificates
            .filter { $0.revocationStatus.isUsableForSigning && ($0.expirationDate ?? .distantPast) > now }
            .sorted { ($0.expirationDate ?? .distantPast) > ($1.expirationDate ?? .distantPast) }
            .first
        let revokedCertificate = certificates.first { certificate in
            if case .revoked = certificate.revocationStatus { return true }
            return false
        }
        let recentlyCheckedCertificate = certificates.max {
            ($0.lastOCSPCheckAt ?? $0.importedAt) < ($1.lastOCSPCheckAt ?? $1.importedAt)
        }
        let selected = activeCertificate ?? revokedCertificate ?? recentlyCheckedCertificate
        let summary = CertificateHealthSummary(
            certificateName: selected?.name ?? "No active certificate",
            expirationDate: selected?.expirationDate,
            revocationStatus: selected?.revocationStatus ?? .unknown,
            updatedAt: now
        )
        guard let defaults = configuration.appGroupIdentifier.flatMap({ UserDefaults(suiteName: $0) }),
              let data = try? JSONEncoder().encode(summary) else { return }
        defaults.set(data, forKey: Self.certificateHealthStorageKey)
        WidgetCenter.shared.reloadTimelines(ofKind: "CertificateHealthWidget")
    }

    private var documentsDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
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
