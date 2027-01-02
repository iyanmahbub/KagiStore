//
//  AppEnvironment+IncomingCredentials.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import KagiStoreKit

/// Hand-off for certificate material opened into the app or received from
/// the share extension: provisioning profiles and identity files are saved
/// for pairing, and a single-device profile donates its UDID.
extension AppEnvironment {
    static let maximumIncomingCredentialFileSize: Int64 = 32 * 1_048_576

    private var incomingCredentialsDirectory: URL {
        AppEnvironment.workspaceDirectory
            .appendingPathComponent("IncomingCertificates", isDirectory: true)
    }

    private struct PendingCertificateHandoff: Codable {
        let identityFilename: String
        let profileFilename: String?
    }

    private var pendingHandoffManifestURL: URL {
        incomingCredentialsDirectory.appendingPathComponent("pending-handoff.json")
    }

    /// Replaces the transient certificate handoff as one state transition.
    /// Only files directly inside KagiStore-managed directories may be removed.
    @discardableResult
    func replacePendingCertificateHandoff(
        with p12URL: URL,
        profileData: Data?,
        password: String?
    ) -> Bool {
        let root = incomingCredentialsDirectory.standardizedFileURL.resolvingSymlinksInPath()
        let identity = p12URL.standardizedFileURL.resolvingSymlinksInPath()
        guard identity.deletingLastPathComponent() == root,
            identity.pathExtension.lowercased() == "p12"
        else {
            log.error("credentials", "A certificate handoff outside the managed incoming directory was rejected.")
            return false
        }

        let oldManifest = (try? Data(contentsOf: pendingHandoffManifestURL))
            .flatMap { try? JSONDecoder().decode(PendingCertificateHandoff.self, from: $0) }
        let profileFilename = profileData == nil ? nil : "PendingProfile-\(UUID().uuidString).mobileprovision"
        do {
            try FileManager.default.createDirectory(
                at: incomingCredentialsDirectory,
                withIntermediateDirectories: true)
            if let profileData, let profileFilename {
                try profileData.write(
                    to: incomingCredentialsDirectory.appendingPathComponent(profileFilename),
                    options: [.atomic, .completeFileProtection])
            }
            let manifest = PendingCertificateHandoff(
                identityFilename: identity.lastPathComponent,
                profileFilename: profileFilename)
            let encoded = try JSONEncoder().encode(manifest)
            try encoded.write(
                to: pendingHandoffManifestURL,
                options: [.atomic, .completeFileProtection])
        } catch {
            log.error("credentials", "Pending certificate recovery metadata could not be saved.")
            return false
        }

        if let previous = pendingP12URL, previous.standardizedFileURL != p12URL.standardizedFileURL {
            removeManagedIncomingCredential(previous)
        }
        if let oldIdentity = oldManifest?.identityFilename,
            oldIdentity != identity.lastPathComponent
        {
            removeManagedIncomingCredential(incomingCredentialsDirectory.appendingPathComponent(oldIdentity))
        }
        if let oldProfile = oldManifest?.profileFilename, oldProfile != profileFilename {
            removeManagedIncomingCredential(incomingCredentialsDirectory.appendingPathComponent(oldProfile))
        }
        pendingP12URL = p12URL
        pendingProvisionData = profileData
        pendingP12Password = password
        pendingRoute = .certificates
        return true
    }

    /// Restores only a manifest pointing to regular, bounded files inside the
    /// managed incoming directory. Passwords are deliberately never persisted.
    func recoverPendingCertificateHandoff() {
        guard let data = try? Data(contentsOf: pendingHandoffManifestURL),
            data.count <= 16_384,
            let manifest = try? JSONDecoder().decode(PendingCertificateHandoff.self, from: data),
            !manifest.identityFilename.contains("/"),
            !manifest.identityFilename.contains("..")
        else { return }
        let identity = incomingCredentialsDirectory.appendingPathComponent(manifest.identityFilename)
        guard isSafeManagedCredential(identity, maximumSize: Int64(PKCS12Identity.maximumImportSize)) else {
            clearPendingCertificateHandoff()
            return
        }
        var profile: Data?
        if let filename = manifest.profileFilename {
            guard !filename.contains("/"), !filename.contains("..") else {
                clearPendingCertificateHandoff()
                return
            }
            let url = incomingCredentialsDirectory.appendingPathComponent(filename)
            guard isSafeManagedCredential(url, maximumSize: Self.maximumIncomingCredentialFileSize),
                let bytes = try? Data(contentsOf: url, options: [.mappedIfSafe]),
                (try? ProvisioningProfile.parse(bytes).isValid()) == true
            else {
                clearPendingCertificateHandoff()
                return
            }
            profile = bytes
        }
        pendingP12URL = identity
        pendingProvisionData = profile
        pendingP12Password = nil
        pendingRoute = .certificates
    }

    /// Completes or cancels a handoff and removes only its managed files.
    func clearPendingCertificateHandoff() {
        let manifest = (try? Data(contentsOf: pendingHandoffManifestURL))
            .flatMap { try? JSONDecoder().decode(PendingCertificateHandoff.self, from: $0) }
        if let filename = manifest?.identityFilename {
            removeManagedIncomingCredential(incomingCredentialsDirectory.appendingPathComponent(filename))
        } else if let pendingP12URL {
            removeManagedIncomingCredential(pendingP12URL)
        }
        if let filename = manifest?.profileFilename {
            removeManagedIncomingCredential(incomingCredentialsDirectory.appendingPathComponent(filename))
        }
        try? FileManager.default.removeItem(at: pendingHandoffManifestURL)
        pendingP12URL = nil
        pendingProvisionData = nil
        pendingP12Password = nil
    }

    private func removeManagedIncomingCredential(_ url: URL) {
        let root = incomingCredentialsDirectory.standardizedFileURL.resolvingSymlinksInPath()
        let candidate = url.standardizedFileURL.resolvingSymlinksInPath()
        guard candidate.deletingLastPathComponent() == root else { return }
        try? FileManager.default.removeItem(at: candidate)
    }

    private func isSafeManagedCredential(_ url: URL, maximumSize: Int64) -> Bool {
        let root = incomingCredentialsDirectory.standardizedFileURL.resolvingSymlinksInPath()
        let candidate = url.standardizedFileURL.resolvingSymlinksInPath()
        guard candidate.deletingLastPathComponent() == root,
            let values = try? candidate.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
            values.isRegularFile == true, values.isSymbolicLink != true,
            let size = values.fileSize, size > 0, Int64(size) <= maximumSize
        else { return false }
        return true
    }

    /// Removes only abandoned handoff artifacts after recovery has had a
    /// chance to restore the manifest. Ordinary saved provisioning profiles
    /// are intentionally outside this cleanup namespace.
    func cleanupStaleIncomingCertificateArtifacts(
        olderThan age: TimeInterval = 7 * 24 * 60 * 60
    ) {
        let directory = incomingCredentialsDirectory
        guard
            let urls = try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            )
        else { return }

        let manifest = (try? Data(contentsOf: pendingHandoffManifestURL))
            .flatMap { try? JSONDecoder().decode(PendingCertificateHandoff.self, from: $0) }
        let retained = Set([manifest?.identityFilename, manifest?.profileFilename].compactMap { $0 })
        let cutoff = Date().addingTimeInterval(-age)
        for url in urls {
            let filename = url.lastPathComponent
            guard !retained.contains(filename),
                (filename.hasPrefix("Certificate-") && url.pathExtension.lowercased() == "p12")
                    || (filename.hasPrefix("PendingProfile-") && url.pathExtension.lowercased() == "mobileprovision"),
                let values = try? url.resourceValues(forKeys: [
                    .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey,
                ]),
                values.isRegularFile == true,
                values.isSymbolicLink != true,
                let modified = values.contentModificationDate,
                modified < cutoff
            else { continue }
            removeManagedIncomingCredential(url)
        }
    }

    /// Saves a provisioning profile for later pairing and captures the
    /// device identifier when the profile provisions exactly one device.
    func saveIncomingProvision(_ data: Data) async throws -> String {
        guard !data.isEmpty else {
            throw StoreError.preconditionFailed("The provisioning profile is empty.")
        }
        guard Int64(data.count) <= Self.maximumIncomingCredentialFileSize else {
            throw StoreError.preconditionFailed("The provisioning profile exceeds the 32 MiB limit.")
        }
        let profile = try ProvisioningProfile.parse(data)
        guard profile.isValid() else {
            throw StoreError.profileUnavailable(
                "The provisioning profile is expired, not yet valid, or does not have a verified Apple signature.")
        }
        let directory = incomingCredentialsDirectory
        let destination =
            directory
            .appendingPathComponent("Profile-\(UUID().uuidString).mobileprovision")
        try await Task.detached(priority: .utility) {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true)
            try data.write(to: destination, options: [.atomic, .completeFileProtection])
        }.value
        _ = await populateDeviceUDID(fromProvisioningProfile: data)
        pendingRoute = .certificates
        return "Provisioning profile saved for pairing in \(destination.lastPathComponent)."
    }

    @discardableResult
    func populateDeviceUDID(fromProvisioningProfile data: Data) async -> String? {
        if let existing = savedDeviceUDID() { return existing }
        guard let udid = Self.singleDeviceUDID(fromProvisioningProfile: data) else { return nil }
        return persistDeviceUDID(udid)
    }

    /// Picks up a saved profile when the device identifier is still unknown.
    func populateDeviceUDIDFromImportedProvisioningProfileIfMissing() async -> String? {
        if let existing = savedDeviceUDID() { return existing }
        let directory = incomingCredentialsDirectory
        let urls =
            (try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            )) ?? []
        let profiles = urls.filter { $0.pathExtension.lowercased() == "mobileprovision" }.sorted {
            let lhs =
                (try? $0.resourceValues(forKeys: [.contentModificationDateKey])
                    .contentModificationDate) ?? .distantPast
            let rhs =
                (try? $1.resourceValues(forKeys: [.contentModificationDateKey])
                    .contentModificationDate) ?? .distantPast
            return lhs > rhs
        }
        for url in profiles {
            guard let data = try? Data(contentsOf: url),
                let udid = Self.singleDeviceUDID(fromProvisioningProfile: data),
                let saved = persistDeviceUDID(udid)
            else { continue }
            return saved
        }
        return nil
    }

    private func savedDeviceUDID() -> String? {
        if let value = UserDefaults.standard.string(forKey: InstallTargetStorage.legacyDeviceUDIDKey),
            Self.isPlausibleUDID(value)
        {
            return value
        }
        guard let saved = try? credentialVault.readString(forKey: CertificateVaultKeys.deviceUDID),
            Self.isPlausibleUDID(saved)
        else { return nil }
        UserDefaults.standard.set(saved, forKey: InstallTargetStorage.legacyDeviceUDIDKey)
        return saved
    }

    private func persistDeviceUDID(_ udid: String) -> String? {
        do {
            try credentialVault.store(
                string: udid,
                forKey: CertificateVaultKeys.deviceUDID)
            UserDefaults.standard.set(udid, forKey: InstallTargetStorage.legacyDeviceUDIDKey)
            return udid
        } catch {
            log.error("credentials", "Device identifier could not be saved: \(error)")
            return nil
        }
    }

    private static func singleDeviceUDID(fromProvisioningProfile data: Data) -> String? {
        guard let profile = try? ProvisioningProfile.parse(data),
            let devices = profile.provisionedDevices,
            devices.count == 1,
            isPlausibleUDID(devices[0])
        else { return nil }
        return devices[0]
    }

    /// Device identifiers are alphanumeric with dashes, at most 64 characters.
    private static func isPlausibleUDID(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 64 else { return false }
        return value.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
    }

    /// Saves an identity file for the Certificates review flow. When a
    /// password accompanies it, the pairing sheet opens ready to import.
    func saveIncomingCertificate(_ data: Data, password: String? = nil) async throws -> String {
        guard !data.isEmpty else {
            throw StoreError.preconditionFailed("The certificate file is empty.")
        }
        guard Int64(data.count) <= Self.maximumIncomingCredentialFileSize else {
            throw StoreError.preconditionFailed("The certificate file exceeds the 32 MiB limit.")
        }
        let directory = incomingCredentialsDirectory
        let destination =
            directory
            .appendingPathComponent("Certificate-\(UUID().uuidString).p12")
        try await Task.detached(priority: .utility) {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true)
            try data.write(to: destination, options: [.atomic, .completeFileProtection])
        }.value
        if let password {
            let imported = signingStore.importP12(contentsOf: destination, password: password)
            if imported, signingStore.lastError == nil {
                try? FileManager.default.removeItem(at: destination)
                return "Password-protected certificate handoff imported."
            }
            // Keep a failed handoff available for the Certificates review
            // sheet instead of losing the file or reporting a false success.
            guard
                replacePendingCertificateHandoff(
                    with: destination, profileData: nil, password: password)
            else {
                try? FileManager.default.removeItem(at: destination)
                throw StoreError.preconditionFailed("The certificate could not be staged for secure recovery.")
            }
            return "Certificate saved for review. The automatic import did not complete: "
                + (signingStore.lastError ?? "Check the password and certificate pairing.")
        }
        guard
            replacePendingCertificateHandoff(
                with: destination, profileData: nil, password: nil)
        else {
            try? FileManager.default.removeItem(at: destination)
            throw StoreError.preconditionFailed("The certificate could not be staged for secure recovery.")
        }
        return "Certificate file saved for review in \(destination.lastPathComponent)."
    }
}
