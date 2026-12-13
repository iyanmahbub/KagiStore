// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreNetwork
import Signing
import Storage
import SwiftData
import UIKit

typealias HeadlessSigningOutcome = (artifact: SignedArchiveArtifact, certificateID: UUID?)

/// Signing identities that can be used without any interaction, best candidate first.
struct HeadlessSigningIdentities {
    let certificates: [StoredCertificate]
    let credentials: AppleIDDeveloperCredentials?

    var isEmpty: Bool { certificates.isEmpty && credentials == nil }
}

extension AppContainer {
    /// Signs with one stored certificate. Returns `nil` when its key material is missing from the Keychain.
    func signHeadless(
        archiveURL: URL,
        certificate: StoredCertificate,
        configuration: SigningConfiguration
    ) async throws -> HeadlessSigningOutcome? {
        guard let p12Data = try await vault.data(for: CertificateVaultKeys.p12(certificate.id)),
              let passwordData = try await vault.data(for: CertificateVaultKeys.password(certificate.id)),
              let profileData = try await vault.data(for: CertificateVaultKeys.provision(certificate.id)) else {
            return nil
        }
        let artifact = try await certificateSigner.signIPA(
            archiveURL: archiveURL,
            p12Data: p12Data,
            p12Password: String(data: passwordData, encoding: .utf8) ?? "",
            mobileProvisionData: profileData,
            configuration: configuration,
            hostOSVersion: UIDevice.current.systemVersion,
            deviceUDID: UserDefaults.standard.string(forKey: "deviceUDID"),
            revocationStatus: certificate.revocationStatus,
            outputDirectory: signedArchivesDirectory
        )
        return (artifact, certificate.id)
    }

    /// Signs with a Free Apple ID session and keeps the Anisette record that session produced.
    func signHeadless(
        archiveURL: URL,
        credentials: AppleIDDeveloperCredentials,
        configuration: SigningConfiguration
    ) async throws -> HeadlessSigningOutcome {
        let anisetteServerURL = credentials.summary.anisetteServerURL
        let existingRecord = await AnisetteRecordVault.load(serverURL: anisetteServerURL, vault: vault)
        let result = try await appleIDSigner.signIPAWithAppleIDAndRecord(
            archiveURL: archiveURL,
            credentials: credentials,
            deviceUDID: UserDefaults.standard.string(forKey: "deviceUDID") ?? "",
            deviceName: UIDevice.current.name,
            configuration: configuration,
            hostOSVersion: UIDevice.current.systemVersion,
            existingAnisetteRecord: existingRecord,
            requestTimeout: anisetteRequestTimeout,
            outputDirectory: signedArchivesDirectory
        )
        try await AnisetteRecordVault.save(result.anisetteRecord, serverURL: anisetteServerURL, vault: vault)
        return (result.artifact, nil)
    }

    /// Certificates that are not revoked or expired, with the user's default first, then Free Apple ID access.
    func headlessSigningIdentities(
        in modelContext: ModelContext,
        now: Date = .now
    ) async -> HeadlessSigningIdentities {
        let preferredID = UserDefaults.standard.string(forKey: "defaultCertificateID")
            .flatMap { UUID(uuidString: $0) }
        let stored = (try? modelContext.fetch(FetchDescriptor<StoredCertificate>())) ?? []
        let certificates = stored
            .filter { $0.revocationStatus.isUsableForSigning && ($0.expirationDate ?? .distantFuture) > now }
            .sorted { lhs, rhs in
                if (lhs.id == preferredID) != (rhs.id == preferredID) { return lhs.id == preferredID }
                return (lhs.expirationDate ?? .distantFuture) > (rhs.expirationDate ?? .distantFuture)
            }
        let accounts = (try? modelContext.fetch(FetchDescriptor<StoredAppleIDAccount>())) ?? []
        let sessionCredentials = try? await credentials(for: accounts, at: now)
        return HeadlessSigningIdentities(certificates: certificates, credentials: sessionCredentials)
    }

    /// Installs a signed archive over the Lockdown tunnel with the newest pairing record.
    /// The floating progress capsule shows the install while it runs.
    func installSignedIPA(at url: URL, bundleIdentifier: String, displayName: String) async throws {
        let activityID = beginSigningActivity(name: displayName, phase: .installing)
        defer { endSigningActivity(activityID) }
        await logger.record(.installationStarted)
        do {
            try await installOverTunnel(at: url, bundleIdentifier: bundleIdentifier)
            await logger.record(.installationCompleted)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            await logger.record(.installationFailed)
            throw error
        }
    }

    private func installOverTunnel(at url: URL, bundleIdentifier: String) async throws {
        guard let pairingRecord = try await pairingFileStore.latestRecord() else {
            throw KagiError.unavailable(
                "The signed IPA was saved. Classic Lockdown pairing (.plist/.mobiledevicepairing) over 10.7.0.1 "
                    + "is Supported; iOS 17.4+ Remote Pairing (RPPairing/CDTunnel) is Not Yet Supported (Planned). "
                    + "Import a classic pairing record before using Express Sign & Install."
            )
        }
        let installer = AFCTunnelInstaller(transport: AFCDeviceTransport())
        try await installer.installIPA(
            at: url,
            pairingData: pairingRecord.data,
            bundleIdentifier: bundleIdentifier
        )
    }
}
