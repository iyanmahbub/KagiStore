// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreNetwork
import Signing
import Storage
import SwiftData
import WidgetKit

/// Automation entry points, URL-route execution, and local import handling.
///
/// Separated from the dependency graph in `AppContainer.swift` so the stored properties
/// stay readable and this behavior can be reviewed on its own.
extension AppContainer {
    func performAutomation(_ action: KagiAppIntentAction) async throws -> String {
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
            _ = try await pairingFileStore.importFile(
                data,
                suggestedName: fileURL.deletingPathExtension().lastPathComponent
            )
            return "Pairing file imported."
        }
    }

    func perform(_ route: StoreURLRoute) async throws -> String {
        switch route {
        case .installIPA, .addSource, .importPairingFile, .importPairingFileFromURL, .enableJIT:
            return try await performDeviceRoute(route)
        case .importCertificate, .importCertificateFromURL, .importProvision, .importProvisionFromURL, .captureUDID:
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
            return "Pairing file imported."
        case .importPairingFileFromURL(let url):
            return try await importPairingFileRoute(url)
        case .enableJIT(let bundleIdentifier):
            return try await performAutomation(.enableJIT(bundleIdentifier))
        default:
            throw KagiError.invalidInput("The route is not a device operation.")
        }
    }

    private func performCredentialRoute(_ route: StoreURLRoute) async throws -> String {
        switch route {
        case .importCertificate(let data):
            return try await saveIncomingCertificate(data)
        case .importCertificateFromURL(let url):
            let data = try await readIncomingData(from: url, maximumSize: Self.maximumIncomingCredentialFileSize)
            return try await saveIncomingCertificate(data)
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
        let didStartAccess = url.startAccessingSecurityScopedResource()
        defer { if didStartAccess { url.stopAccessingSecurityScopedResource() } }
        let destination = uniqueImportDestination(named: url.lastPathComponent)
        do {
            try FileManager.default.copyItem(at: url, to: destination)
        } catch {
            throw KagiError.storage("The shared IPA could not be copied into KagiStore: \(error.localizedDescription)")
        }
        return "Imported \(destination.lastPathComponent) into the library import folder."
    }

    func uniqueImportDestination(named fileName: String) -> URL {
        let directory = importedArchivesDirectory
        let safeName = URL(fileURLWithPath: fileName).lastPathComponent
        let candidate = directory.appendingPathComponent(safeName)
        guard !FileManager.default.fileExists(atPath: candidate.path) else {
            let stem = candidate.deletingPathExtension().lastPathComponent
            let fileExtension = candidate.pathExtension.isEmpty ? "ipa" : candidate.pathExtension
            return directory.appendingPathComponent("\(stem)-\(UUID().uuidString.prefix(8)).\(fileExtension)")
        }
        return candidate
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

    func saveIncomingProvision(_ data: Data) async throws -> String {
        guard !data.isEmpty else { throw KagiError.invalidInput("The provisioning profile is empty.") }
        guard Int64(data.count) <= Self.maximumIncomingCredentialFileSize else {
            throw KagiError.invalidInput("The provisioning profile exceeds the 32 MiB limit.")
        }
        let directory = documentsDirectory.appendingPathComponent("IncomingCertificates", isDirectory: true)
        let destination = directory.appendingPathComponent("Profile-\(UUID().uuidString).mobileprovision")
        try await Task.detached(priority: .utility) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: destination, options: [.atomic, .completeFileProtection])
        }.value
        return "Provisioning profile saved for pairing in \(destination.lastPathComponent)."
    }

    func saveIncomingCertificate(_ data: Data) async throws -> String {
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
        return "Certificate file saved for review in \(destination.lastPathComponent). "
            + "Add a matching profile in Certificates."
    }

    func publishCertificateHealth(from certificates: [StoredCertificate]) {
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
        WidgetCenter.shared.reloadTimelines(ofKind: CertificateHealthSummary.widgetKind)
    }

    /// Documents directory shared by the import, tweak-vault, and sandbox paths.
    var documentsDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
    }
}
