// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Signing
import Storage

extension AppContainer {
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
        _ = await populateDeviceUDID(fromProvisioningProfile: data)
        showIncomingCredentials()
        return "Provisioning profile saved for pairing in \(destination.lastPathComponent)."
    }

    @discardableResult
    func populateDeviceUDID(fromProvisioningProfile data: Data) async -> String? {
        if let existing = await savedDeviceUDID() { return existing }
        guard let udid = Self.singleDeviceUDID(fromProvisioningProfile: data) else { return nil }
        return await persistDeviceUDID(udid)
    }

    func populateDeviceUDIDFromImportedProvisioningProfileIfMissing() async -> String? {
        if let existing = await savedDeviceUDID() { return existing }
        let directory = documentsDirectory.appendingPathComponent("IncomingCertificates", isDirectory: true)
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        let profiles = urls.filter { $0.pathExtension.lowercased() == "mobileprovision" }.sorted {
            let lhs = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                ?? .distantPast
            let rhs = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                ?? .distantPast
            return lhs > rhs
        }
        for url in profiles {
            guard let data = try? Data(contentsOf: url),
                  let udid = Self.singleDeviceUDID(fromProvisioningProfile: data),
                  let saved = await persistDeviceUDID(udid) else { continue }
            return saved
        }
        return nil
    }

    private func savedDeviceUDID() async -> String? {
        if let value = UserDefaults.standard.string(forKey: "deviceUDID"),
           let normalized = UDIDMatcher.normalizeUDID(value), UDIDMatcher.isSupportedUDID(normalized) {
            return normalized
        }
        guard let saved = try? await vault.data(for: CertificateVaultKeys.deviceUDID),
              let value = String(data: saved, encoding: .utf8),
              let normalized = UDIDMatcher.normalizeUDID(value),
              UDIDMatcher.isSupportedUDID(normalized) else { return nil }
        UserDefaults.standard.set(normalized, forKey: "deviceUDID")
        return normalized
    }

    private func persistDeviceUDID(_ udid: String) async -> String? {
        do {
            try await vault.save(Data(udid.utf8), for: CertificateVaultKeys.deviceUDID)
            UserDefaults.standard.set(udid, forKey: "deviceUDID")
            return udid
        } catch {
            return nil
        }
    }

    private static func singleDeviceUDID(fromProvisioningProfile data: Data) -> String? {
        guard let profile = try? MobileProvisionParser.propertyList(from: data),
              let devices = profile["ProvisionedDevices"] as? [String], devices.count == 1,
              let udid = UDIDMatcher.normalizeUDID(devices[0]), UDIDMatcher.isSupportedUDID(udid) else { return nil }
        return udid
    }

    func saveIncomingCertificate(_ data: Data, password: String? = nil) async throws -> String {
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
        pendingCertificateHandoffURL = password == nil ? nil : destination
        pendingCertificateHandoffPassword = password
        showIncomingCredentials()
        return password == nil
            ? "Certificate file saved for review in \(destination.lastPathComponent)."
            : "Password-protected certificate handoff is ready to import."
    }

    private func showIncomingCredentials() {
        if !tabs.visibleTabs.contains(.certificates) { tabs.setVisible(true, for: .certificates) }
        tabs.select(.certificates)
    }
}
