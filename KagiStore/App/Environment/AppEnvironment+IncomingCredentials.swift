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

    /// Replaces the transient certificate handoff as one state transition.
    /// Only files inside KagiStore-managed import directories may be removed.
    func replacePendingCertificateHandoff(
        with p12URL: URL,
        profileData: Data?,
        password: String?
    ) {
        if let previous = pendingP12URL, previous.standardizedFileURL != p12URL.standardizedFileURL {
            let managedRoots = [
                incomingCredentialsDirectory,
                Self.workspaceDirectory.appendingPathComponent("Imports", isDirectory: true),
            ].map { $0.standardizedFileURL.resolvingSymlinksInPath() }
            let candidate = previous.standardizedFileURL.resolvingSymlinksInPath()
            if managedRoots.contains(where: { candidate.deletingLastPathComponent() == $0 }) {
                try? FileManager.default.removeItem(at: candidate)
            }
        }
        pendingP12URL = p12URL
        pendingProvisionData = profileData
        pendingP12Password = password
        pendingRoute = .certificates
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
            replacePendingCertificateHandoff(
                with: destination, profileData: nil, password: password)
            return "Certificate saved for review. The automatic import did not complete: "
                + (signingStore.lastError ?? "Check the password and certificate pairing.")
        }
        replacePendingCertificateHandoff(
            with: destination, profileData: nil, password: nil)
        return "Certificate file saved for review in \(destination.lastPathComponent)."
    }
}
