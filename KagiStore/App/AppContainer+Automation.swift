// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreNetwork
import Signing
import Storage
import SwiftData
import UIKit
import WidgetKit

/// Automation entry points, URL-route execution, and local import handling.
///
/// Separated from the dependency graph in `AppContainer.swift` so the stored properties
/// stay readable and this behavior can be reviewed on its own.
extension AppContainer {
    func performAutomation(_ action: KagiAppIntentAction) async throws -> String {
        switch action {
        case .refreshAllApps:
            let counts = try await performAutomaticRefresh()
            UserDefaults.standard.set(
                Date().timeIntervalSince1970,
                forKey: AutoRefreshScheduler.lastRefreshPreferenceKey
            )
            autoRefreshScheduler.schedule()
            return ShortcutActionCoordinator().refreshSummary(
                renewed: counts.renewed,
                skipped: counts.skipped,
                failed: counts.failed
            )
        case .refreshSpecificApp(let bundleIdentifier):
            let refreshed = try await refreshSpecificApp(bundleIdentifier: bundleIdentifier)
            return refreshed ? "The selected app was refreshed." : "The selected app does not need refreshing."
        case .checkLoopbackStatus:
            let status = await loopbackTunnelServer.status()
            return status.message
        case .getPairingStatus:
            let urls = try await pairingFileStore.records()
            for url in urls {
                if let record = try? await pairingFileStore.readRecord(from: url) {
                    let format = record.format == .lockdown ? "Lockdown" : "Remote Pairing"
                    return "A valid \(format) pairing record is saved."
                }
            }
            return urls.isEmpty
                ? "No pairing record is saved. Import one from Certificates."
                : "Saved pairing records failed validation. Re-import a trusted record."
        case .openJITHandoff(let bundleIdentifier):
            try await requestJIT(for: bundleIdentifier, launch: true)
            return "JIT handoff opened for the selected app."
        case .getSideloadedApps:
            let apps = try persistence.container.mainContext.fetch(FetchDescriptor<StoredLibraryApp>())
                .filter { $0.originKind == "signed" }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            guard !apps.isEmpty else { return "No signed apps are in the Library." }
            let coordinator = ShortcutActionCoordinator()
            return apps.map { app in
                "\(app.name): " + coordinator.appStatus(
                    bundleIdentifier: app.bundleIdentifier,
                    expirationDate: app.expirationDate,
                    isDeactivated: app.deactivatedDataArchiveURL != nil,
                    now: .now
                )
            }.joined(separator: "\n")
        case .startGPXRouteSimulation(let url):
            guard url.isFileURL, url.pathExtension.lowercased() == "gpx" else {
                throw KagiError.invalidInput("Choose a local GPX route file.")
            }
            let data = try await readIncomingData(from: url, maximumSize: 10 * 1_024 * 1_024)
            try gpxRouteSimulation.start(data: data)
            return "GPX route simulation started."
        case .stopGPXRouteSimulation:
            gpxRouteSimulation.stop()
            return "GPX route simulation stopped."
        case .checkRepositoryUpdates:
            return try await refreshRepositorySourcesForAutomation()
        case .renewExpiringProfiles:
            return try await renewExpiringProfilesForAutomation()
        case .installIPA(let url):
            guard url.scheme?.lowercased() == "https" else {
                throw KagiError.invalidInput("IPA downloads must use HTTPS.")
            }
            let name = url.deletingPathExtension().lastPathComponent
            _ = downloads.enqueue(name: name, from: url, fileName: url.lastPathComponent)
            return "The IPA download was added to the import queue."
        case .enableJIT(let bundleIdentifier):
            try await requestJIT(for: bundleIdentifier, launch: false)
            return "JIT was enabled for the selected app."
        case .launchAppWithJIT(let bundleIdentifier):
            try await requestJIT(for: bundleIdentifier, launch: true)
            return "JIT was enabled and the app launch request was sent."
        case .listCertificateHealth:
            return try await listCertificateHealthForAutomation()
        case .importPairingFile(let fileURL):
            let data = try await readIncomingData(
                from: fileURL,
                maximumSize: Int64(PairingFileValidator.maximumFileSize)
            )
            _ = try await pairingFileStore.importFile(
                data,
                suggestedName: fileURL.deletingPathExtension().lastPathComponent
            )
            tabs.selectImportDestination(.certificates)
            return "Pairing file imported."
        }
    }

    func launchAppWithJIT(bundleIdentifier: String) async throws {
        try await requestJIT(for: bundleIdentifier, launch: true)
    }

    private func requestJIT(for bundleIdentifier: String, launch: Bool) async throws {
        guard let pairing = try await pairingFileStore.latestRecord() else {
            throw KagiError.unavailable("Import a pairing file before requesting JIT.")
        }
        try await jitEnabler.enableJIT(bundleIdentifier: bundleIdentifier, pairingData: pairing.data)
        guard launch else { return }
        let scriptStore = try makeJITScriptStore()
        let script = try await scriptStore.assignedScript(for: bundleIdentifier)?.source
        let url = try jitEnabler.launchURL(bundleIdentifier: bundleIdentifier, scriptSource: script)
        guard await UIApplication.shared.open(url) else {
            throw KagiError.unavailable("JIT was enabled, but the app launch request could not be opened.")
        }
    }

    func perform(_ route: StoreURLRoute) async throws -> String {
        switch route {
        case .installIPA, .addSource, .importPairingFile, .importPairingFileFromURL,
             .importArchiveFromURL, .importTweakFromURL, .enableJIT, .renewApp, .renewExpiringProfiles:
            return try await performDeviceRoute(route)
        case .importCertificate, .importCertificateHandoff, .importCertificateFromURL,
             .importCertificateBundleFromURL, .importProvision, .importProvisionFromURL, .captureUDID:
            return try await performCredentialRoute(route)
        }
    }

    private func performDeviceRoute(_ route: StoreURLRoute) async throws -> String {
        switch route {
        case .installIPA(let url):
            return try await performInstallRoute(url)
        case .addSource(let url):
            return try await addSourceRoute(url)
        case .importPairingFile(let data):
            _ = try await pairingFileStore.importFile(data)
            tabs.selectImportDestination(.certificates)
            return "Pairing file imported."
        case .importPairingFileFromURL(let url):
            return try await importPairingFileRoute(url)
        case .importArchiveFromURL(let url):
            return try await importArchiveRoute(url)
        case .importTweakFromURL(let url):
            return try await importTweakRoute(url)
        case .enableJIT(let bundleIdentifier):
            return try await performAutomation(.enableJIT(bundleIdentifier))
        case .renewApp(let bundleIdentifier):
            let renewed = try await refreshSpecificApp(bundleIdentifier: bundleIdentifier)
            return renewed ? "The selected app was renewed." : "The selected app does not need renewal."
        case .renewExpiringProfiles:
            return try await renewExpiringProfilesForAutomation()
        default:
            throw KagiError.invalidInput("The route is not a device operation.")
        }
    }

    private func performCredentialRoute(_ route: StoreURLRoute) async throws -> String {
        switch route {
        case .importCertificate(let data):
            return try await saveIncomingCertificate(data)
        case .importCertificateHandoff(let data, let password):
            return try await saveIncomingCertificate(data, password: password)
        case .importCertificateFromURL(let url):
            let data = try await readIncomingData(from: url, maximumSize: Self.maximumIncomingCredentialFileSize)
            return try await saveIncomingCertificate(data)
        case .importCertificateBundleFromURL(let url):
            let staged: URL
            if url.isFileURL {
                staged = try SecurityScopedFileCopier.copy(
                    from: url,
                    to: try SecurityScopedFileCopier.applicationSupportDirectory(),
                    maximumSize: 512 * 1_024 * 1_024
                )
            } else {
                let data = try await readIncomingData(from: url, maximumSize: 512 * 1_024 * 1_024)
                let directory = try SecurityScopedFileCopier.applicationSupportDirectory()
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                staged = directory.appendingPathComponent("KagiCertificateBundle-\(UUID().uuidString).bscert")
                try data.write(to: staged, options: [.atomic, .completeFileProtection])
            }
            tabs.requestCertificateBundleImport(staged)
            return "Certificate bundle opened in Certificates for pairing and validation."
        case .importProvision(let data):
            return try await saveIncomingProvision(data)
        case .importProvisionFromURL(let url):
            let data = try await readIncomingData(from: url, maximumSize: Self.maximumIncomingCredentialFileSize)
            return try await saveIncomingProvision(data)
        case .captureUDID(let udid):
            return try await captureDeviceUDID(udid)
        default:
            throw KagiError.invalidInput("The route is not a credential operation.")
        }
    }

    private func performInstallRoute(_ url: URL) async throws -> String {
        if url.isFileURL { return try await importLocalIPA(at: url) }
        guard url.scheme?.lowercased() == "https" else {
            throw KagiError.invalidInput("IPA downloads must use HTTPS.")
        }
        _ = downloads.enqueue(
            name: url.deletingPathExtension().lastPathComponent,
            from: url,
            fileName: url.lastPathComponent
        )
        return "The IPA download was added to the import queue."
    }

    private func addSourceRoute(_ url: URL) async throws -> String {
        guard url.scheme?.lowercased() == "https" else {
            throw KagiError.invalidInput("Repository URLs must use HTTPS.")
        }
        let source = StoredRepoSource(name: url.host ?? url.lastPathComponent, url: url)
        persistence.container.mainContext.insert(source)
        try persistence.container.mainContext.save()
        return "Repository added."
    }

    private func importPairingFileRoute(_ url: URL) async throws -> String {
        let data = try await readIncomingData(
            from: url,
            maximumSize: Int64(PairingFileValidator.maximumFileSize)
        )
        _ = try await pairingFileStore.importFile(data)
        tabs.selectImportDestination(.certificates)
        return "Pairing file imported."
    }

    private func captureDeviceUDID(_ udid: String) async throws -> String {
        guard UDIDMatcher.isSupportedUDID(udid) else {
            throw KagiError.invalidInput("The UDID callback did not contain a valid device identifier.")
        }
        try await vault.save(Data(udid.utf8), for: CertificateVaultKeys.deviceUDID)
        UserDefaults.standard.set(udid, forKey: "deviceUDID")
        return "Device UDID verified and saved securely."
    }

    @MainActor
    func populateDeviceUDIDFromPairingRecordIfMissing() async -> String? {
        if let current = UserDefaults.standard.string(forKey: "deviceUDID"),
           let normalized = UDIDMatcher.normalizeUDID(current), UDIDMatcher.isSupportedUDID(normalized) {
            return normalized
        }
        guard let urls = try? await pairingFileStore.records() else { return nil }
        let newestFirst = urls.sorted {
            let lhs = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                ?? .distantPast
            let rhs = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                ?? .distantPast
            return lhs > rhs
        }
        for url in newestFirst {
            guard let record = try? await pairingFileStore.readRecord(from: url),
                  let candidate = record.deviceIdentifier,
                  let normalized = UDIDMatcher.normalizeUDID(candidate),
                  UDIDMatcher.isSupportedUDID(normalized) else { continue }
            do {
                try await vault.save(Data(normalized.utf8), for: CertificateVaultKeys.deviceUDID)
                UserDefaults.standard.set(normalized, forKey: "deviceUDID")
                return normalized
            } catch {
                return nil
            }
        }
        return nil
    }

    /// Copies an IPA handed over by the Share extension into the library's import folder.
    func importLocalIPA(at url: URL) async throws -> String {
        guard ["ipa", "tipa"].contains(url.pathExtension.lowercased()) else {
            throw KagiError.invalidInput("Share an .ipa or .tipa file to import it.")
        }
        let directory = importedArchivesDirectory
        let staged: URL
        do {
            staged = try await ChunkedFileImportSession(source: url, directory: directory).run()
        } catch SecurityScopedFileCopier.CopyError.notRegularFile {
            staged = try SecurityScopedFileCopier.copy(from: url, to: directory)
        }
        let destination = uniqueImportDestination(named: staged.lastPathComponent)
        do {
            try FileManager.default.moveItem(at: staged, to: destination)
        } catch {
            try? FileManager.default.removeItem(at: staged)
            throw KagiError.storage(
                "The shared IPA could not be moved into the Library inbox: \(error.localizedDescription)"
            )
        }
        tabs.selectImportDestination(.library)
        return "Imported \(destination.lastPathComponent) into the library import folder."
    }

    nonisolated func readIncomingData(from url: URL, maximumSize: Int64) async throws -> Data {
        guard maximumSize > 0 else { throw KagiError.invalidInput("The file size limit is invalid.") }
        if url.isFileURL {
            return try readLocalCredentialData(from: url, maximumSize: maximumSize)
        }
        try validateRemoteCredentialURL(url)
        return try await downloadRemoteCredentialData(from: url, maximumSize: maximumSize)
    }

    private nonisolated func readLocalCredentialData(from url: URL, maximumSize: Int64) throws -> Data {
        let staged = try SecurityScopedFileCopier.copy(
            from: url,
            to: try SecurityScopedFileCopier.applicationSupportDirectory(),
            maximumSize: maximumSize
        )
        defer { try? FileManager.default.removeItem(at: staged) }
        do {
            return try BoundedFileReader.read(from: staged, maximumSize: maximumSize)
        } catch BoundedFileReader.ReadError.emptyFile {
            throw KagiError.invalidInput("The selected credential file is empty.")
        } catch BoundedFileReader.ReadError.exceedsMaximumSize {
            throw KagiError.invalidInput("The selected credential file exceeds the allowed size limit.")
        }
    }

    private nonisolated func validateRemoteCredentialURL(_ url: URL) throws {
        guard url.scheme?.lowercased() == "https", url.host != nil else {
            throw KagiError.invalidInput("Credential downloads must use HTTPS.")
        }
    }

    private nonisolated func downloadRemoteCredentialData(from url: URL, maximumSize: Int64) async throws -> Data {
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
        let expectedContentLength = try expectedCredentialContentLength(
            from: response,
            maximumSize: maximumSize
        )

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

    private nonisolated func expectedCredentialContentLength(
        from response: URLResponse,
        maximumSize: Int64
    ) throws -> Int64 {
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
        return expectedContentLength
    }

    private func refreshRepositorySourcesForAutomation() async throws -> String {
        let context = persistence.container.mainContext
        let sources = try context.fetch(FetchDescriptor<StoredRepoSource>())
        guard !sources.isEmpty else { return "No repositories are configured to refresh." }
        let cachedApps = try context.fetch(FetchDescriptor<StoredDiscoverApp>())
        let cachedNews = try context.fetch(FetchDescriptor<StoredRepoNews>())
        var feedKeys: [UUID: Data] = [:]
        for source in sources {
            if let key = try? await vault.data(for: SourceFeedKeychainKey.key(for: source.id)) {
                feedKeys[source.id] = key
            }
        }
        let libraryApps = try context.fetch(FetchDescriptor<StoredLibraryApp>())
        let githubTokens = await SourceGitHubTokenResolver.tokens(
            sources: sources,
            installedApps: libraryApps,
            vault: vault
        )
        let outcome = await SourceRefreshCoordinator().refresh(
            sources: sources,
            cachedApps: cachedApps,
            cachedNews: cachedNews,
            context: context,
            feedKeys: feedKeys,
            githubTokens: githubTokens
        )
        try context.save()
        refreshCertificateHealthWidget()
        if outcome.refreshed > 0 {
            let freshApps = try context.fetch(FetchDescriptor<StoredDiscoverApp>())
            let libraryApps = try context.fetch(FetchDescriptor<StoredLibraryApp>())
            let alerts = UserDefaults.standard.string(forKey: DiscoverPreferenceStore.alertsKey) ?? ""
            await DiscoverUpdateNotifications.checkForUpdates(
                libraryApps: libraryApps,
                cachedApps: freshApps,
                storedIdentifiers: alerts
            )
        }
        if let failureMessage = outcome.message {
            return "Refreshed \(outcome.refreshed) of \(sources.count) repositories. \(failureMessage)"
        }
        let noun = outcome.refreshed == 1 ? "repository" : "repositories"
        return "Refreshed \(outcome.refreshed) \(noun)."
    }

    private func renewExpiringProfilesForAutomation() async throws -> String {
        let context = persistence.container.mainContext
        let before = try context.fetch(FetchDescriptor<StoredLibraryApp>())
            .filter { $0.originKind == "signed" }
            .reduce(into: [UUID: Date]()) { dates, app in
                if let signedAt = app.signedAt { dates[app.id] = signedAt }
            }
        try await autoRefreshScheduler.refreshNow()
        let after = try context.fetch(FetchDescriptor<StoredLibraryApp>())
        let renewedCount = after.filter { app in
            guard app.originKind == "signed", let signedAt = app.signedAt else { return false }
            return before[app.id] != signedAt
        }.count
        return renewedCount == 0
            ? "No eligible profiles needed renewal. Certificate health was refreshed."
            : "Renewed \(renewedCount) expiring profile\(renewedCount == 1 ? "" : "s")."
    }

    private func listCertificateHealthForAutomation() async throws -> String {
        _ = try await checkCertificateHealth()
        let certificates = try persistence.container.mainContext.fetch(FetchDescriptor<StoredCertificate>())
        guard !certificates.isEmpty else { return "No signing certificates are stored." }
        return certificates
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map { certificate in
                let expiry = certificate.expirationDate?.formatted(date: .abbreviated, time: .omitted)
                    ?? "expiry unavailable"
                return "\(certificate.name): \(certificate.revocationStatus.displayTitle), expires \(expiry)"
            }
            .joined(separator: "\n")
    }

    func publishCertificateHealth(from certificates: [StoredCertificate]) {
        let now = Date()
        let usableCertificates = certificates.filter {
            $0.revocationStatus.isUsableForSigning && ($0.expirationDate ?? .distantPast) > now
        }
        let selectedCertificateID = UUID(uuidString: UserDefaults.standard.string(forKey: "activeCertificateIdentityID") ?? "")
        let activeCertificate = selectedCertificateID.flatMap { id in
            usableCertificates.first(where: { $0.id == id })
        } ?? usableCertificates.sorted {
            ($0.expirationDate ?? .distantPast) > ($1.expirationDate ?? .distantPast)
        }.first
        let revokedCertificate = certificates.first { certificate in
            if case .revoked = certificate.revocationStatus { return true }
            return false
        }
        let recentlyCheckedCertificate = certificates.max {
            ($0.lastOCSPCheckAt ?? $0.importedAt) < ($1.lastOCSPCheckAt ?? $1.importedAt)
        }
        let selected = activeCertificate ?? revokedCertificate ?? recentlyCheckedCertificate
        let earliestSideloadedApp = (try? persistence.container.mainContext.fetch(
            FetchDescriptor<StoredLibraryApp>()
        ))?.filter { $0.originKind == "signed" && ($0.expirationDate ?? .distantPast) > now }
            .min { ($0.expirationDate ?? .distantFuture) < ($1.expirationDate ?? .distantFuture) }
        let context = persistence.container.mainContext
        let pendingUpdateCount: Int? = {
            guard let installed = try? context.fetch(FetchDescriptor<StoredLibraryApp>()),
                  let catalog = try? context.fetch(FetchDescriptor<StoredDiscoverApp>()),
                  let sources = try? context.fetch(FetchDescriptor<StoredRepoSource>()) else { return nil }
            return AppUpdateTracker().summary(installed: installed, catalog: catalog, sources: sources).badgeCount
        }()
        let summary = CertificateHealthSummary(
            certificateName: selected?.name ?? "No active certificate",
            expirationDate: selected?.expirationDate,
            revocationStatus: selected?.revocationStatus ?? .unknown,
            updatedAt: now,
            earliestSideloadedAppName: earliestSideloadedApp?.name,
            earliestSideloadedAppExpiration: earliestSideloadedApp?.expirationDate,
            ocspCheckedAt: selected?.lastOCSPCheckAt,
            pendingUpdateCount: pendingUpdateCount
        )
        guard let defaults = configuration.appGroupIdentifier.flatMap({ UserDefaults(suiteName: $0) }),
              let data = try? JSONEncoder().encode(summary) else { return }
        defaults.set(data, forKey: Self.certificateHealthStorageKey)
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// Documents directory shared by the import, tweak-vault, and sandbox paths.
    var documentsDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
    }
}
