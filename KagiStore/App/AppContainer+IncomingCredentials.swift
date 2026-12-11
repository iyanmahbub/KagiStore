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
        if let existing = UserDefaults.standard.string(forKey: "deviceUDID"),
           let normalized = UDIDMatcher.normalizeUDID(existing), UDIDMatcher.isSupportedUDID(normalized) {
            return normalized
        }
        if let saved = try? await vault.data(for: CertificateVaultKeys.deviceUDID),
           let value = String(data: saved, encoding: .utf8),
           let normalized = UDIDMatcher.normalizeUDID(value), UDIDMatcher.isSupportedUDID(normalized) {
            UserDefaults.standard.set(normalized, forKey: "deviceUDID")
            return normalized
        }
        guard let profile = try? MobileProvisionParser.propertyList(from: data),
              let devices = profile["ProvisionedDevices"] as? [String] else { return nil }
        let normalizedDevices = devices.compactMap { UDIDMatcher.normalizeUDID($0) }
        guard let udid = normalizedDevices.first(where: { UDIDMatcher.isSupportedUDID($0) }) else { return nil }
        do {
            try await vault.save(Data(udid.utf8), for: CertificateVaultKeys.deviceUDID)
            UserDefaults.standard.set(udid, forKey: "deviceUDID")
            return udid
        } catch {
            return nil
        }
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
        showIncomingCredentials()
        return "Certificate file saved for review in \(destination.lastPathComponent). "
            + "Add a matching profile in Certificates."
    }

    private func showIncomingCredentials() {
        if !tabs.visibleTabs.contains(.certificates) { tabs.setVisible(true, for: .certificates) }
        tabs.select(.certificates)
    }
}
