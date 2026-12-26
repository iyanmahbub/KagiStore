//
//  SigningStore.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import SwiftUI
import KagiStoreKit

private struct StoredSigningIdentity: Codable, Sendable {
    let label: String
    let p12Base64: String
    let password: String
    let profileBase64: String
    /// Exact leaf-certificate fingerprint; optional for older Keychain indexes.
    let certificateFingerprint: String?
}

private struct StoredSigningAccount: Codable, Sendable {
    let email: String
    let session: AccountSession
}

private struct SigningStoreLoadSnapshot: Sendable {
    let identities: [PKCS12Identity]
    let profiles: [ProvisioningProfile]
    let accounts: [AccountSession]
    let nativeAppleSessions: [AppleIDNativeSession]
    let activeNativeAppleAccountIdentifier: String?
    let activeAccountID: String?
    let warnings: [String]
}

/// Signing identities, provisioning profiles, and the account session.
///
/// Imported `.p12` files are sealed into the keychain with their password;
/// profiles are plain documents and live in the workspace. The store
/// answers the pipeline's material request by matching a profile to the
/// bundle identifier being installed.
@MainActor
final class SigningStore: ObservableObject {
    @Published private(set) var identities: [PKCS12Identity] = []
    @Published private(set) var identityRevision: UInt64 = 0
    @Published private(set) var profiles: [ProvisioningProfile] = []
    /// Every session that has signed in and not been signed out.
    @Published private(set) var accounts: [AccountSession] = []
    /// Native Apple sessions are separate from relay/provider AccountSession values.
    @Published private(set) var nativeAppleSessions: [AppleIDNativeSession] = []
    /// Explicit account selection applies to Apple-account actions only; it
    /// does not alter the certificate pinned to a signing request.
    @Published private(set) var activeNativeAppleAccountIdentifier: String?
    var nativeAppleSession: AppleIDNativeSession? {
        guard let activeNativeAppleAccountIdentifier else { return nil }
        return nativeAppleSessions.first {
            $0.grandSlamCredentials.accountIdentifier.adsid == activeNativeAppleAccountIdentifier
        }
    }
    /// The session operations run against, by Apple ID email.
    @Published private(set) var activeAccountID: String?

    /// The session currently in effect, if any.
    var account: AccountSession? {
        accounts.first { $0.appleIDEmail == activeAccountID }
    }
    /// Non-fatal warning from the most recent import, for example a
    /// certificate and profile that belong to different teams.
    @Published var importNotice: String?
    @Published var lastError: String?
    /// Set when the relay demands a second-factor code for the last attempt.
    @Published private(set) var verificationCodeRequired = false
    @Published private(set) var nativeVerificationDelivery: AppleIDTwoFactorDelivery?
    /// Revocation answers from the last OCSP check, keyed by certificate fingerprint.
    @Published private(set) var revocation: [String: RevocationStatus] = [:]
    /// True while a revocation check is in flight.
    @Published private(set) var checkingRevocation = false

    private let vault: CredentialVault
    private let nativeAppleAuthorizer: GrandSlamNativeAppleAccountAuthorizer
    private var pendingNativeChallenge: NativeAppleTwoFactorChallenge?
    private let log: StoreLog
    private let profilesDirectory: URL
    private let identityIndexKey = "identities"
    private var didLoad = false

    /// Whether a failed pipeline may be replaced by the next capable one.
    ///
    /// Off, and off is the runtime rule this project already keeps: once signing starts, a
    /// failure is terminal, so a second pipeline cannot mask an authorization or
    /// verification error with a signature nobody asked for. A caller that wants the
    /// capability walk opts in per call.
    var allowPipelineFallback = false
    /// Why the last routed attempt chose what it chose, or why it refused.
    @Published private(set) var pipelineDiagnostics: [String] = []
    /// The next step for the most recent failure, when one can be named.
    @Published private(set) var lastRemedy: String?

    /// The signers the router may select between, in the order it ranks them.
    private let pipelineSigners: [any CodeSigner]

    init(
        vault: CredentialVault,
        log: StoreLog = .shared,
        signers: [any CodeSigner] = SigningStore.defaultPipelineSigners()
    ) {
        self.vault = vault
        self.pipelineSigners = signers
        self.nativeAppleAuthorizer = GrandSlamNativeAppleAccountAuthorizer(vault: vault)
        self.log = log
        self.profilesDirectory = AppEnvironment.workspaceDirectory
            .appendingPathComponent("Profiles", isDirectory: true)
    }

    /// The signers this build ships, each constructed with the conservative settings the
    /// selector already uses: no in-signer fallback unless a caller asks for it.
    static func defaultPipelineSigners() -> [any CodeSigner] {
        [CoreSigner(), StandardSigner(), NativeSigner()]
    }

    /// The pipelines that declare every required capability, best first.
    func pipelineCandidates(requiring required: SigningCapabilities = .baseline)
        -> [SigningPipelineIdentifier] {
        CodeSignerPipelineAdapter.router(signers: pipelineSigners)
            .candidates(requiring: required)
            .map(\.engine)
    }

    /// Signs through the pipeline router and records what it decided.
    ///
    /// `allowFallback` defaults to the store's own setting, which is off; passing `true`
    /// here is the only way a second pipeline is ever tried, and every failure along the way
    /// is recorded so the choice can be explained rather than guessed at.
    @discardableResult
    func signThroughPipeline(
        _ request: SigningRequest,
        requiring required: SigningCapabilities = .baseline,
        allowFallback: Bool? = nil
    ) async -> SigningResult? {
        let router = CodeSignerPipelineAdapter.router(signers: pipelineSigners)
        let fallback = allowFallback ?? allowPipelineFallback
        let capable = router.candidates(requiring: required).map(\.engine.rawValue)
        guard !capable.isEmpty else {
            let message = SigningPipelineRoutingError.noCapablePipeline(missing: required)
                .localizedDescription
            pipelineDiagnostics.append(message)
            lastError = message
            return nil
        }
        pipelineDiagnostics.append(
            "capable pipelines: " + capable.joined(separator: ", ")
                + (fallback ? " (fallback permitted)" : " (fallback disabled)"))
        do {
            let result = try await router.sign(
                request, requiring: required, allowFallback: fallback)
            pipelineDiagnostics.append(
                "signed with " + (result.executedBackendName ?? result.executedBackendID ?? "?"))
            return result
        } catch {
            pipelineDiagnostics.append(error.localizedDescription)
            lastError = error.localizedDescription
            lastRemedy = SigningFailureRemedy.guidance(for: error.localizedDescription)
            if let lastRemedy {
                pipelineDiagnostics.append("next step: " + lastRemedy)
            }
            return nil
        }
    }

    func clearPipelineDiagnostics() {
        pipelineDiagnostics.removeAll()
        lastRemedy = nil
    }

    // MARK: - Loading

    /// Reads Keychain and certificate material away from the main actor.
    /// PKCS#12 parsing is CPU-heavy on older devices and must not block the
    /// first frame while the root view is being restored.
    func load() async {
        guard !didLoad else { return }
        didLoad = true
        let vault = self.vault
        let profilesDirectory = self.profilesDirectory
        let identityIndexKey = self.identityIndexKey
        let snapshot = await Task.detached(priority: .utility) {
            var warnings: [String] = []
            var restoredProfiles: [ProvisioningProfile] = []
            var conflictedProfileUUIDs = Set<String>()
            do {
                let files = try FileManager.default.contentsOfDirectory(
                    at: profilesDirectory, includingPropertiesForKeys: nil)
                for file in files where file.pathExtension == "mobileprovision" {
                    do {
                        let values = try file.resourceValues(forKeys: [
                            .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
                        ])
                        guard values.isRegularFile == true,
                            values.isSymbolicLink != true,
                            let size = values.fileSize,
                            size <= ProvisioningProfile.maximumImportSize
                        else {
                            warnings.append("A saved provisioning profile was unsafe or exceeded size limits.")
                            continue
                        }
                        let profile = try ProvisioningProfile.parse(contentsOf: file)
                        let profileKey = profile.uuid.lowercased()
                        guard !conflictedProfileUUIDs.contains(profileKey) else { continue }
                        if let duplicateIndex = restoredProfiles.firstIndex(where: {
                            $0.uuid.caseInsensitiveCompare(profile.uuid) == .orderedSame
                        }) {
                            if restoredProfiles[duplicateIndex].rawData != profile.rawData {
                                restoredProfiles.remove(at: duplicateIndex)
                                conflictedProfileUUIDs.insert(profileKey)
                                warnings.append("Conflicting provisioning profiles share one UUID; all copies were skipped during restore.")
                            } else {
                                warnings.append("A duplicate provisioning profile UUID was skipped during restore.")
                            }
                            continue
                        }
                        restoredProfiles.append(profile)
                    } catch {
                        warnings.append("A saved provisioning profile could not be loaded.")
                    }
                }
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                // A fresh install has no profile directory.
            } catch {
                warnings.append("Saved provisioning profiles could not be read.")
            }
            restoredProfiles.sort { $0.expirationDate < $1.expirationDate }

            var restoredIdentities: [PKCS12Identity] = []
            do {
                let blob = try vault.readString(forKey: identityIndexKey)
                let indexData = Data(blob.utf8)
                guard indexData.count <= 16 * 1_048_576 else {
                    throw VaultError.unexpectedData
                }
                let entries = try JSONDecoder().decode(
                    [StoredSigningIdentity].self, from: indexData)
                guard entries.count <= 64 else { throw VaultError.unexpectedData }
                for entry in entries {
                    guard let p12 = Data(base64Encoded: entry.p12Base64),
                        p12.count <= 8 * 1_048_576
                    else {
                        warnings.append("A saved signing identity exceeded safe size limits and was skipped.")
                        continue
                    }
                    do {
                        let identity = try PKCS12Identity.importFrom(
                            p12, password: entry.password)
                        guard entry.certificateFingerprint == nil
                            || entry.certificateFingerprint?.lowercased() == identity.stableReference
                        else {
                            warnings.append("A saved signing identity fingerprint did not match its certificate and was skipped.")
                            continue
                        }
                        guard !restoredIdentities.contains(where: {
                            $0.stableReference == identity.stableReference
                        }) else {
                            warnings.append("A duplicate signing certificate was skipped during restore.")
                            continue
                        }
                        restoredIdentities.append(identity)
                    } catch {
                        warnings.append("A saved signing identity could not be restored.")
                    }
                }
            } catch VaultError.notFound {
                // No signing identities is normal on a fresh install.
            } catch {
                warnings.append("The saved signing identity index could not be read.")
            }

            var restoredAccounts: [AccountSession] = []
            var activeAccountID: String?
            do {
                let data = Data(try vault.readString(forKey: "apple-account").utf8)
                guard data.count <= 4 * 1_048_576 else { throw VaultError.unexpectedData }
                let records: [StoredSigningAccount]
                do {
                    records = try JSONDecoder().decode(
                        [StoredSigningAccount].self, from: data)
                } catch {
                    do {
                        records = [
                            try JSONDecoder().decode(
                                StoredSigningAccount.self, from: data)
                        ]
                    } catch {
                        warnings.append("Saved account sessions could not be decoded.")
                        records = []
                    }
                }
                restoredAccounts = records.map(\.session).filter { $0.isValid() }
                if !restoredAccounts.isEmpty,
                    let active = try? vault.readString(forKey: "apple-account-active"),
                    restoredAccounts.contains(where: { $0.appleIDEmail == active })
                {
                    activeAccountID = active
                } else {
                    activeAccountID = restoredAccounts.last?.appleIDEmail
                }
            } catch VaultError.notFound {
                // No relay account is normal on a fresh install.
            } catch {
                warnings.append("Saved account sessions could not be read.")
            }

            let sessionVault = AppleIDSessionVault(vault: vault)
            let nativeSessions = sessionVault.loadAll()
            let storedNativeIdentifier = sessionVault.activeIdentifier()?.adsid
            let activeNativeIdentifier = nativeSessions.contains(where: {
                $0.grandSlamCredentials.accountIdentifier.adsid == storedNativeIdentifier
            }) ? storedNativeIdentifier : nativeSessions.last?.grandSlamCredentials.accountIdentifier.adsid
            return SigningStoreLoadSnapshot(
                identities: restoredIdentities,
                profiles: restoredProfiles,
                accounts: restoredAccounts,
                nativeAppleSessions: nativeSessions,
                activeNativeAppleAccountIdentifier: activeNativeIdentifier,
                activeAccountID: activeAccountID,
                warnings: warnings)
        }.value

        identities = snapshot.identities
        identityRevision &+= 1
        profiles = snapshot.profiles
        accounts = snapshot.accounts
        nativeAppleSessions = snapshot.nativeAppleSessions
        activeNativeAppleAccountIdentifier = snapshot.activeNativeAppleAccountIdentifier
        activeAccountID = snapshot.activeAccountID
        if !snapshot.warnings.isEmpty {
            lastError =
                "Some saved signing data could not be loaded. The app remains available; review or re-import the affected credentials."
            log.notice("signing", "Saved signing data restore reported recoverable errors.")
        }
    }

    // MARK: - Import

    /// CMS authenticity notice for the import UI. A warning does not turn
    /// an invalid CMS envelope into usable signing material: profile parsing
    /// rejects failed CMS verification, while plain plist data remains
    /// diagnostic-only and cannot pass `ProvisioningProfile.isValid()`.
    private static func profileAuthenticityNotice(_ data: Data) -> String? {
        do {
            try ProfileCMSVerifier.verify(data)
            return nil
        } catch {
            return "The profile's signature could not be verified (\(error)). It was imported anyway — treat it as untrusted."
        }
    }

    /// Resolve legacy entries without a stored fingerprint by reopening the
    /// bounded PKCS#12 and binding the result to its actual leaf certificate.
    private func certificateFingerprint(for entry: StoredSigningIdentity) -> String? {
        guard let p12 = Data(base64Encoded: entry.p12Base64),
            p12.count <= PKCS12Identity.maximumImportSize,
            let identity = try? PKCS12Identity.importFrom(p12, password: entry.password)
        else { return nil }
        let actualFingerprint = identity.stableReference
        guard entry.certificateFingerprint == nil
            || entry.certificateFingerprint?.lowercased() == actualFingerprint
        else { return nil }
        return actualFingerprint
    }

    /// Imports a `.p12` with its password and optionally a profile.
    @discardableResult
    func importP12(data: Data, password: String, profileData: Data? = nil) -> Bool {
        importNotice = nil
        lastError = nil
        do {
            guard profileData.map({ $0.count <= ProvisioningProfile.maximumImportSize }) ?? true else {
                throw ProvisioningProfile.ProfileError.tooLarge
            }
            let identity = try PKCS12Identity.importFrom(data, password: password)
            if let profileData {
                // Validate the structure before persisting it alongside the
                // credential. Plain plist payloads remain diagnostic-only.
                _ = try ProvisioningProfile.parse(profileData)
            }
            var stored: [StoredSigningIdentity]
            do {
                let encoded = try vault.readString(forKey: identityIndexKey)
                let indexData = Data(encoded.utf8)
                guard indexData.count <= 16 * 1_048_576 else { throw VaultError.unexpectedData }
                stored = try JSONDecoder().decode(
                    [StoredSigningIdentity].self, from: indexData)
                guard stored.count <= 64 else { throw VaultError.unexpectedData }
            } catch VaultError.notFound {
                stored = []
            }
            let matchingEntry = stored.first {
                certificateFingerprint(for: $0) == identity.stableReference
            }
            stored.removeAll {
                certificateFingerprint(for: $0) == identity.stableReference
            }
            let p12Base64 = data.base64EncodedString()
            stored.append(
                StoredSigningIdentity(
                    label: identity.label,
                    p12Base64: p12Base64,
                    password: password,
                    profileBase64: (
                        profileData?.base64EncodedString()
                            ?? matchingEntry?.profileBase64
                            ?? Data().base64EncodedString()),
                    certificateFingerprint: identity.stableReference))
            guard stored.count <= 64 else { throw VaultError.unexpectedData }
            let encodedIndex = try JSONEncoder().encode(stored)
            guard encodedIndex.count <= 16 * 1_048_576,
                let encodedString = String(data: encodedIndex, encoding: .utf8)
            else {
                throw VaultError.unexpectedData
            }
            try vault.store(string: encodedString, forKey: identityIndexKey)

            identities.removeAll { $0.certificateDER == identity.certificateDER }
            identities.append(identity)
            identityRevision &+= 1
            var profileImportError: String?
            if let profileData {
                importProfile(data: profileData)
                profileImportError = lastError
                // A pairing that cannot work is worth saying out loud:
                // the profile must belong to the certificate's team.
                if let profile = try? ProvisioningProfile.parse(profileData) {
                    if importNotice == nil, let team = identity.teamIdentifier,
                        !profile.teamIdentifiers.isEmpty,
                        !profile.matches(teamIdentifier: team)
                    {
                        importNotice =
                            "The profile is for team \(profile.teamIdentifiers.joined(separator: ", ")), but the certificate belongs to team \(team). Signing with this pair will be refused."
                    } else if importNotice == nil, !profile.isValid() {
                        importNotice =
                            "The bundled profile expired on \(profile.expirationDate.formatted(date: .abbreviated, time: .omitted)); renew it before signing."
                    }
                }
            }
            lastError = profileImportError.map {
                "Certificate imported, but its provisioning profile was not imported: \($0)"
            }
            log.info("signing", "Imported certificate \(identity.label)")
            return true
        } catch {
            lastError = "Could not import that certificate: \(error.localizedDescription)"
            log.error("signing", lastError ?? "")
            return false
        }
    }

    /// Restores a validated certificate batch as one Keychain index update.
    /// Provisioning profiles are staged before the Keychain commit and rolled
    /// back if any profile move fails, so a partial batch is never reported as
    /// complete.
    @discardableResult
    func restoreCertificates(_ certificates: [BackupBundle.SavedCertificate]) throws -> Int {
        guard !certificates.isEmpty else { return 0 }
        struct Prepared {
            let identity: PKCS12Identity
            let stored: StoredSigningIdentity
            let profile: ProvisioningProfile?
            let profileData: Data?
        }

        let prepared = try certificates.map { certificate -> Prepared in
            let identity = try PKCS12Identity.importFrom(
                certificate.p12, password: certificate.password)
            var profile: ProvisioningProfile?
            if let profileData = certificate.profile {
                let parsed = try ProvisioningProfile.parse(profileData)
                guard parsed.signatureVerified,
                    try DeveloperCertificateAuthorizer.authorizes(
                        certificateDER: identity.certificateDER,
                        in: profileData),
                    let team = identity.teamIdentifier,
                    parsed.matches(teamIdentifier: team)
                else {
                    throw StoreError.profileUnavailable(
                        "A restored profile does not authorize its certificate and team.")
                }
                profile = parsed
            }
            return Prepared(
                identity: identity,
                stored: StoredSigningIdentity(
                    label: identity.label,
                    p12Base64: certificate.p12.base64EncodedString(),
                    password: certificate.password,
                    profileBase64: (certificate.profile ?? Data()).base64EncodedString(),
                    certificateFingerprint: identity.stableReference),
                profile: profile,
                profileData: certificate.profile)
        }
        guard Set(prepared.map { $0.identity.stableReference }).count == prepared.count,
            Set(prepared.compactMap { $0.profile?.uuid.lowercased() }).count
                == prepared.compactMap({ $0.profile?.uuid }).count
        else {
            throw StoreError.preconditionFailed(
                "The restored backup contains duplicate certificate or profile identities.")
        }

        let oldString: String?
        do {
            oldString = try vault.readString(forKey: identityIndexKey)
        } catch VaultError.notFound {
            oldString = nil
        }
        let oldEntries: [StoredSigningIdentity]
        if let oldString {
            guard let data = oldString.data(using: .utf8),
                data.count <= 16 * 1_048_576
            else {
                throw VaultError.unexpectedData
            }
            oldEntries = try JSONDecoder().decode([StoredSigningIdentity].self, from: data)
            guard oldEntries.count <= 64 else { throw VaultError.unexpectedData }
        } else {
            oldEntries = []
        }
        var nextEntries = oldEntries
        for item in prepared {
            nextEntries.removeAll {
                certificateFingerprint(for: $0) == item.identity.stableReference
            }
            nextEntries.append(item.stored)
        }
        guard nextEntries.count <= 64 else { throw VaultError.unexpectedData }
        let encoded = try JSONEncoder().encode(nextEntries)
        guard encoded.count <= 16 * 1_048_576,
            let nextString = String(data: encoded, encoding: .utf8)
        else {
            throw VaultError.unexpectedData
        }

        try FileManager.default.createDirectory(
            at: profilesDirectory,
            withIntermediateDirectories: true)
        let directoryValues = try profilesDirectory.resourceValues(
            forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard directoryValues.isDirectory == true,
            directoryValues.isSymbolicLink != true
        else {
            throw StoreError.preconditionFailed(
                "The provisioning profile directory is not safe to write.")
        }
        var staged: [(temporary: URL, destination: URL)] = []
        var alreadyPresent: [ProvisioningProfile] = []
        do {
            for item in prepared {
                guard let profile = item.profile,
                    let data = item.profileData
                else { continue }
                let destination =
                    profilesDirectory
                    .appendingPathComponent("\(profile.uuid).mobileprovision")
                if FileManager.default.fileExists(atPath: destination.path) {
                    let values = try destination.resourceValues(
                        forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    guard values.isRegularFile == true,
                        values.isSymbolicLink != true,
                        try readBoundedProfileData(from: destination) == data
                    else {
                        throw StoreError.preconditionFailed(
                            "A different or unsafe profile already exists for UUID \(profile.uuid).")
                    }
                    alreadyPresent.append(profile)
                    continue
                }
                let temporary = profilesDirectory.appendingPathComponent(
                    ".restore-\(UUID().uuidString).tmp")
                try data.write(to: temporary, options: [.atomic, .completeFileProtection])
                staged.append((temporary, destination))
            }

            try vault.store(string: nextString, forKey: identityIndexKey)
            var installed: [URL] = []
            do {
                for file in staged {
                    try FileManager.default.moveItem(
                        at: file.temporary,
                        to: file.destination)
                    installed.append(file.destination)
                }
            } catch {
                let commitError = error.localizedDescription
                var rollbackErrors: [String] = []
                for url in installed {
                    do { try FileManager.default.removeItem(at: url) } catch { rollbackErrors.append("profile cleanup failed") }
                }
                do {
                    if let oldString {
                        try vault.store(string: oldString, forKey: identityIndexKey)
                    } else {
                        try vault.delete(forKey: identityIndexKey)
                    }
                } catch {
                    rollbackErrors.append("credential index rollback failed")
                }
                if rollbackErrors.isEmpty { throw error }
                throw StoreError.preconditionFailed(
                    "Profile restore failed (\(commitError)); \(rollbackErrors.joined(separator: ", ")). Check restored identities and profiles before retrying."
                )
            }
        } catch {
            for file in staged { try? FileManager.default.removeItem(at: file.temporary) }
            throw error
        }

        for item in prepared {
            if !identities.contains(where: {
                $0.certificateDER == item.identity.certificateDER
            }) {
                identities.append(item.identity)
            }
            if let profile = item.profile,
                !profiles.contains(where: { $0.uuid == profile.uuid })
            {
                profiles.append(profile)
            }
        }
        for profile in alreadyPresent
        where !profiles.contains(where: {
            $0.uuid == profile.uuid
        }) {
            profiles.append(profile)
        }
        profiles.sort { $0.expirationDate < $1.expirationDate }
        identityRevision &+= 1
        lastError = nil
        return prepared.count
    }

    /// The stored identities as backup entries: the original `.p12`
    /// bytes, their passwords, and any profile that came with them.
    func exportableCertificates() -> [BackupBundle.SavedCertificate] {
        guard let blob = try? vault.readString(forKey: identityIndexKey),
            let data = blob.data(using: .utf8), data.count <= 16 * 1_048_576,
            let entries = try? JSONDecoder().decode([StoredSigningIdentity].self, from: data),
            entries.count <= 64
        else {
            return []
        }
        return entries.compactMap { entry in
            guard let p12 = Data(base64Encoded: entry.p12Base64),
                p12.count <= PKCS12Identity.maximumImportSize
            else { return nil }
            let profile = Data(base64Encoded: entry.profileBase64)
            guard (profile?.count ?? 0) <= ProvisioningProfile.maximumImportSize else { return nil }
            return BackupBundle.SavedCertificate(
                label: entry.label,
                p12: p12,
                password: entry.password,
                profile: (profile?.isEmpty ?? true) ? nil : profile)
        }
    }

    /// Resolves one exact certificate by DER fingerprint, never by its
    /// potentially duplicated display name.
    func exportableCertificate(for stableReference: String) -> BackupBundle.SavedCertificate? {
        exportableCertificates().first { saved in
            guard let identity = try? PKCS12Identity.importFrom(
                saved.p12, password: saved.password)
            else { return false }
            return identity.stableReference == stableReference
        }
    }

    /// Removes one certificate and all duplicate encodings of that same leaf
    /// from the Keychain index. The index is committed before memory changes;
    /// failures leave the current identity available for recovery.
    func removeIdentity(stableReference: String) throws {
        guard identities.contains(where: { $0.stableReference == stableReference }) else {
            throw StoreError.preconditionFailed("The selected signing identity is no longer available.")
        }
        let blob: String
        do {
            blob = try vault.readString(forKey: identityIndexKey)
        } catch VaultError.notFound {
            throw StoreError.preconditionFailed("The saved identity index is missing; no certificate was removed.")
        }
        guard let data = blob.data(using: .utf8), data.count <= 16 * 1_048_576 else {
            throw VaultError.unexpectedData
        }
        let entries = try JSONDecoder().decode([StoredSigningIdentity].self, from: data)
        guard entries.count <= 64 else { throw VaultError.unexpectedData }
        let retained = entries.filter { certificateFingerprint(for: $0) != stableReference }
        guard retained.count < entries.count else {
            throw StoreError.preconditionFailed("The selected certificate could not be matched to its Keychain entry.")
        }
        if retained.isEmpty {
            try vault.delete(forKey: identityIndexKey)
        } else {
            let encoded = try JSONEncoder().encode(retained)
            guard encoded.count <= 16 * 1_048_576,
                let text = String(data: encoded, encoding: .utf8)
            else { throw VaultError.unexpectedData }
            try vault.store(string: text, forKey: identityIndexKey)
        }
        identities.removeAll { $0.stableReference == stableReference }
        revocation.removeValue(forKey: stableReference)
        identityRevision &+= 1
        lastError = nil
    }

    /// Convenience for a Files import of a `.p12`.
    func importP12(contentsOf url: URL, password: String) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try readBoundedCredentialData(
                from: url, maximumSize: PKCS12Identity.maximumImportSize)
            importP12(data: data, password: password)
        } catch {
            lastError = "Could not read the selected PKCS#12 file: \(error.localizedDescription)"
        }
    }

    /// Imports a provisioning profile from Files.
    func importProfile(contentsOf url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let profile = try ProvisioningProfile.parse(contentsOf: url)
            importProfile(data: profile.rawData)
        } catch {
            lastError = "Could not read the selected profile: \(error.localizedDescription)"
        }
    }

    func importProfile(data: Data) {
        // Authenticity is checked separately from extraction: a
        // readable payload says nothing about who signed the envelope.
        if let warning = Self.profileAuthenticityNotice(data) {
            importNotice = warning
        }
        do {
            let profile = try ProvisioningProfile.parse(data)
            let existingProfile = profiles.first {
                $0.uuid.caseInsensitiveCompare(profile.uuid) == .orderedSame
            }
            if let existing = existingProfile, existing.rawData != data
            {
                throw StoreError.preconditionFailed(
                    "A different profile already uses UUID \(profile.uuid). The existing profile was kept unchanged.")
            }
            try FileManager.default.createDirectory(
                at: profilesDirectory,
                withIntermediateDirectories: true)
            let directoryValues = try profilesDirectory.resourceValues(
                forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard directoryValues.isDirectory == true,
                directoryValues.isSymbolicLink != true
            else {
                throw StoreError.preconditionFailed("The provisioning profile directory is not safe to write.")
            }
            let destination = profilesDirectory
                .appendingPathComponent("\(existingProfile?.uuid ?? profile.uuid).mobileprovision")
            if FileManager.default.fileExists(atPath: destination.path) {
                let values = try destination.resourceValues(
                    forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true else {
                    throw StoreError.preconditionFailed("An unsafe file occupies this profile UUID.")
                }
                guard try readBoundedProfileData(from: destination) == data else {
                    throw StoreError.preconditionFailed(
                        "A different profile already uses UUID \(profile.uuid). The existing file was kept unchanged.")
                }
            } else {
                try data.write(to: destination, options: .atomic)
            }
            if existingProfile == nil {
                profiles.append(profile)
                profiles.sort { $0.expirationDate < $1.expirationDate }
            }
            lastError = nil
            log.info("signing", "Imported profile \(profile.name)")
        } catch {
            lastError = "Could not import that profile: \(error.localizedDescription)"
        }
    }

    /// Removes a profile only when its on-disk file is a regular, bounded file
    /// whose bytes still match the inspected profile. Matching backup copies
    /// are removed from the identity index as part of the same operation.
    func removeProfile(uuid: String) throws {
        guard let profile = profiles.first(where: {
            $0.uuid.caseInsensitiveCompare(uuid) == .orderedSame
        }) else {
            throw StoreError.preconditionFailed("The selected provisioning profile is no longer available.")
        }
        let url = profilesDirectory.appendingPathComponent("\(profile.uuid).mobileprovision")
        if FileManager.default.fileExists(atPath: url.path) {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw StoreError.preconditionFailed("The saved profile file is not a safe regular file; it was not removed.")
            }
            guard try readBoundedProfileData(from: url) == profile.rawData else {
                throw StoreError.preconditionFailed("The saved profile bytes changed since import; inspect the file before removing it.")
            }
        }

        let oldIndex: String?
        do {
            oldIndex = try vault.readString(forKey: identityIndexKey)
        } catch VaultError.notFound {
            oldIndex = nil
        }
        var changedIndex: String?
        if let oldIndex {
            guard let indexData = oldIndex.data(using: .utf8), indexData.count <= 16 * 1_048_576 else {
                throw VaultError.unexpectedData
            }
            var entries = try JSONDecoder().decode([StoredSigningIdentity].self, from: indexData)
            guard entries.count <= 64 else { throw VaultError.unexpectedData }
            var didClearProfile = false
            entries = entries.map { entry in
                guard let encodedProfile = Data(base64Encoded: entry.profileBase64),
                    encodedProfile.count <= ProvisioningProfile.maximumImportSize,
                    let storedProfile = try? ProvisioningProfile.parse(encodedProfile),
                    storedProfile.uuid.caseInsensitiveCompare(profile.uuid) == .orderedSame
                else { return entry }
                didClearProfile = true
                return StoredSigningIdentity(
                    label: entry.label,
                    p12Base64: entry.p12Base64,
                    password: entry.password,
                    profileBase64: Data().base64EncodedString(),
                    certificateFingerprint: entry.certificateFingerprint)
            }
            if didClearProfile {
                let encoded = try JSONEncoder().encode(entries)
                guard encoded.count <= 16 * 1_048_576,
                    let text = String(data: encoded, encoding: .utf8)
                else { throw VaultError.unexpectedData }
                changedIndex = text
                try vault.store(string: text, forKey: identityIndexKey)
            }
        }

        do {
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
        } catch {
            if changedIndex != nil, let oldIndex {
                do {
                    try vault.store(string: oldIndex, forKey: identityIndexKey)
                } catch {
                    throw StoreError.preconditionFailed(
                        "Profile removal failed and its backup-index rollback failed. Review stored identities before retrying.")
                }
            }
            throw error
        }
        profiles.removeAll { $0.uuid.caseInsensitiveCompare(uuid) == .orderedSame }
        lastError = nil
    }

    // MARK: - Account

    var nativeAppleReadiness: NativeAppleAccountReadiness {
        NativeAppleAccountReadiness.evaluate(
            authorizer: nativeAppleAuthorizer,
            anisetteServerURL: SettingsStore.snapshot.anisetteServerURL)
    }

    func signIn(email: String, password: String, code: String?) async {
        verificationCodeRequired = false
        guard nativeAppleReadiness.isReady else {
            lastError =
                nativeAppleReadiness.userMessage
                ?? "Native Apple Account authorization is unavailable."
            return
        }
        do {
            let anisette = try await currentAnisetteBundle()
            let result: NativeAppleAccountAuthorization
            if let pendingNativeChallenge {
                guard let code, !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    verificationCodeRequired = true
                    lastError = "Enter the verification code sent by Apple."
                    return
                }
                result = try await nativeAppleAuthorizer.submitVerificationCode(
                    code, for: pendingNativeChallenge)
            } else {
                guard let serviceURL = URL(string: "https://gsa.apple.com/grandslam/GsService2") else {
                    throw AppleIDServiceError.invalidInput("Apple GrandSlam endpoint is invalid.")
                }
                result = try await nativeAppleAuthorizer.beginSignIn(
                    email: email, password: password,
                    serviceURL: serviceURL, anisette: anisette)
            }
            switch result {
            case .verificationRequired(let challenge):
                pendingNativeChallenge = challenge
                nativeVerificationDelivery = challenge.delivery
                verificationCodeRequired = true
                lastError = "Apple sent a verification code. Enter it to continue."
            case .authorized(let session):
                pendingNativeChallenge = nil
                nativeVerificationDelivery = nil
                let identifier = session.grandSlamCredentials.accountIdentifier
                nativeAppleSessions.removeAll {
                    $0.grandSlamCredentials.accountIdentifier == identifier
                }
                nativeAppleSessions.append(session)
                do {
                    try AppleIDSessionVault(vault: vault).setActive(identifier)
                    activeNativeAppleAccountIdentifier = identifier.adsid
                    lastError = nil
                } catch {
                    activeNativeAppleAccountIdentifier = nil
                    lastError = "Apple Account was saved, but its local selection could not be saved: \(error.localizedDescription)"
                }
                verificationCodeRequired = false
            }
        } catch {
            lastError = error.localizedDescription
            if let serviceError = error as? AppleIDServiceError,
                case .verificationCompleted = serviceError
            {
                pendingNativeChallenge = nil
                nativeVerificationDelivery = nil
                verificationCodeRequired = false
            } else if pendingNativeChallenge != nil {
                verificationCodeRequired = true
            }
        }
    }

    /// Selects a previously persisted native Apple session for account-scoped
    /// actions. This changes no signing identity or pinned certificate.
    func selectNativeAppleSession(_ session: AppleIDNativeSession) {
        let identifier = session.grandSlamCredentials.accountIdentifier
        guard nativeAppleSessions.contains(where: {
            $0.grandSlamCredentials.accountIdentifier == identifier
        }) else {
            lastError = "That Apple Account session is no longer available."
            return
        }
        do {
            try AppleIDSessionVault(vault: vault).setActive(identifier)
            activeNativeAppleAccountIdentifier = identifier.adsid
            lastError = nil
        } catch {
            lastError = "The selected Apple Account could not be saved: \(error.localizedDescription)"
        }
    }

    func refreshNativeAppleSession(_ requestedSession: AppleIDNativeSession? = nil) async {
        guard let session = requestedSession ?? nativeAppleSession else { return }
        do {
            let anisette = try await currentAnisetteBundle()
            let updated = try await nativeAppleAuthorizer.refreshSession(session, anisette: anisette)
            nativeAppleSessions.removeAll {
                $0.grandSlamCredentials.accountIdentifier == updated.grandSlamCredentials.accountIdentifier
            }
            nativeAppleSessions.append(updated)
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    func removeNativeAppleSessionLocally(_ requestedSession: AppleIDNativeSession? = nil) async {
        guard let session = requestedSession ?? nativeAppleSession else { return }
        do {
            try await nativeAppleAuthorizer.removeSessionLocally(session)
            let identifier = session.grandSlamCredentials.accountIdentifier
            nativeAppleSessions.removeAll {
                $0.grandSlamCredentials.accountIdentifier == identifier
            }
            activeNativeAppleAccountIdentifier = AppleIDSessionVault(vault: vault)
                .activeIdentifier()?.adsid
                ?? nativeAppleSessions.last?.grandSlamCredentials.accountIdentifier.adsid
            pendingNativeChallenge = nil
            nativeVerificationDelivery = nil
            verificationCodeRequired = false
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func currentAnisetteBundle() async throws -> AnisetteHeaderBundle {
        let provider = ProvisionedAnisetteProvider(
            serverURL: SettingsStore.snapshot.anisetteServerURL,
            vault: vault)
        var headers = try await provider.headers()
        guard let clientInfo = headers.removeValue(forKey: "X-MMe-Client-Info"),
            let userAgent = headers.removeValue(forKey: "User-Agent"),
            !clientInfo.isEmpty, !userAgent.isEmpty
        else {
            throw AppleIDServiceError.unavailable("The configured Anisette endpoint did not return a complete identity.")
        }
        return AnisetteHeaderBundle(
            clientInfo: clientInfo,
            userAgent: userAgent,
            headers: headers)
    }

    /// Signs the active account out, keeping any others signed in.
    func signOut() {
        guard let active = activeAccountID else { return }
        accounts.removeAll { $0.appleIDEmail == active }
        activeAccountID = accounts.last?.appleIDEmail
        persistAccounts()
    }

    /// Makes another stored session the active one.
    func switchAccount(to session: AccountSession) {
        guard accounts.contains(where: { $0.appleIDEmail == session.appleIDEmail }) else { return }
        activeAccountID = session.appleIDEmail
        persistAccounts()
    }

    /// Pins the active session to one of the account's teams so signing
    /// and issuance use that membership.
    func setPreferredTeam(_ identifier: String) {
        guard let index = accounts.firstIndex(where: { $0.appleIDEmail == activeAccountID }),
            accounts[index].teams.contains(where: { $0.identifier == identifier })
        else {
            return
        }
        accounts[index].preferredTeamIdentifier = identifier
        persistAccounts()
    }

    /// Writes every session and the active pointer to the vault;
    /// failures are logged, never surfaced as operation errors.
    private func persistAccounts() {
        let records = accounts.map {
            StoredSigningAccount(
                email: $0.appleIDEmail,
                session: $0)
        }
        guard let data = try? JSONEncoder().encode(records),
            let text = String(data: data, encoding: .utf8)
        else { return }
        do {
            try vault.store(string: text, forKey: Self.accountKey)
            if let active = activeAccountID {
                try vault.store(string: active, forKey: Self.activeAccountKey)
            } else {
                try vault.delete(forKey: Self.activeAccountKey)
            }
        } catch {
            log.notice("signing", "Session persisted with an error: \(error.localizedDescription)")
        }
    }

    private static let accountKey = "apple-account"
    private static let activeAccountKey = "apple-account-active"

    // MARK: - Pipeline material

    /// Supplies identity + profile for a pipeline run.
    func signingMaterial(
        identityReference: String?,
        bundleHint: String?
    ) async throws -> InstallPipeline.SigningMaterial {
        let identity = try pickIdentity(identityReference)
        let status: RevocationStatus
        if let cached = revocation[identity.stableReference], cached.isFreshVerifiedGood(for: identity.certificateDER) {
            status = cached
        } else {
            status = await CertificateRevocationChecker.check(
                certificateDER: identity.certificateDER)
            revocation[identity.stableReference] = status
        }
        guard status.isFreshVerifiedGood(for: identity.certificateDER) else {
            throw InstallFailure.identityUnavailable(
                "The certificate's OCSP status is revoked, stale, unverifiable, or unavailable; signing is blocked.")
        }

        let eligibleProfiles = profiles.filter { profile in
            profile.isValid()
                && profile.developerCertificates.contains(identity.certificateDER)
                && profile.matches(teamIdentifier: identity.teamIdentifier ?? "")
        }
        let profile: ProvisioningProfile
        if let bundleHint, !bundleHint.isEmpty {
            guard
                let match = ProfileProvisioner.bestMatch(
                    in: eligibleProfiles, for: bundleHint)
            else {
                throw InstallFailure.profileRejected(
                    "No verified profile for this certificate covers the app. Import a matching profile.")
            }
            profile = match
        } else if let first = eligibleProfiles.first {
            // The installer does not know a remote package's bundle ID yet.
            // Return eligible material; InstallPipeline selects the best match
            // after bounded archive inspection, before signing.
            profile = first
        } else {
            throw InstallFailure.profileRejected(
                "No verified provisioning profile authorizes this certificate.")
        }
        let selectedIndex = eligibleProfiles.firstIndex {
            $0.uuid == profile.uuid && $0.rawData == profile.rawData
        }
        let extensionProfiles = eligibleProfiles.enumerated().compactMap { index, candidate in
            index == selectedIndex ? nil : candidate
        }
        return InstallPipeline.SigningMaterial(
            identity: identity, profile: profile,
            extensionProfiles: extensionProfiles,
            revocationStatus: status)
    }

    /// Picks the identity for one signing run under the shared
    /// availability rule: an explicit reference must pass every leg,
    /// and the fallback walks past expired or revoked identities
    /// instead of stopping at the first merely unexpired one.
    private func pickIdentity(_ reference: String?) throws -> PKCS12Identity {
        if let reference {
            // New requests use the certificate's stable fingerprint. Keep
            // label lookup for previously-created requests and test callers.
            let match = identities.first(where: { $0.stableReference == reference })
                ?? identities.first(where: { $0.label == reference })
            guard let match else {
                throw InstallFailure.identityUnavailable(
                    "The selected signing certificate is no longer stored. Choose an available identity explicitly.")
            }
            let verdict = SigningIdentityAvailability.verdict(
                SigningIdentityAvailability.snapshot(
                    for: match, isRevoked: isRevoked(match)))
            switch verdict {
            case .usable:
                return match
            case .revoked:
                throw InstallFailure.identityUnavailable(
                    "The signing certificate \(match.label) has been revoked.")
            case .expired(let date):
                throw InstallFailure.identityUnavailable(
                    "The signing certificate \(match.label) expired on "
                        + date.formatted(date: .abbreviated, time: .omitted) + ".")
            case .notConsented:
                throw InstallFailure.identityUnavailable(
                    "The signing identity \(match.label) has not been approved for use.")
            }
        }
        guard
            let usable = identities.first(where: { candidate in
                SigningIdentityAvailability.isUsable(
                    SigningIdentityAvailability.snapshot(
                        for: candidate, isRevoked: isRevoked(candidate)))
            })
        else {
            if identities.isEmpty {
                throw InstallFailure.identityUnavailable(
                    "Import a certificate in Certificates first.")
            }
            throw InstallFailure.identityUnavailable(
                "No usable signing identity remains — every stored "
                    + "certificate is expired or revoked.")
        }
        return usable
    }

    /// Revocation evidence for one stored identity.
    func isRevoked(_ identity: PKCS12Identity) -> Bool {
        revocation[identity.stableReference]?.state == .revoked
    }

    /// Records a fresh revocation answer — the checker's write path,
    /// and the seam tests use to pin the availability rule.
    func recordRevocation(
        _ status: RevocationStatus,
        for identity: PKCS12Identity
    ) {
        revocation[identity.stableReference] = status
    }

    /// The single question update advertising and queue admission
    /// ask: does any stored identity pass the shared rule?
    var hasUsableIdentity: Bool {
        SigningIdentityAvailability.hasUsableIdentity(
            in: identities.map { identity in
                SigningIdentityAvailability.snapshot(
                    for: identity, isRevoked: isRevoked(identity))
            })
    }

    /// Profiles that could sign a given bundle identifier right now.
    /// Asks each certificate's OCSP responder whether it is still good.
    /// A revoked certificate is shown in the UI so the user can swap it
    /// out before an install fails.
    func checkRevocation() async {
        guard !identities.isEmpty, !checkingRevocation else { return }
        checkingRevocation = true
        defer { checkingRevocation = false }
        for identity in identities {
            let status = await CertificateRevocationChecker.check(
                certificateDER: identity.certificateDER)
            revocation[identity.stableReference] = status
            if status.state == .revoked {
                log.notice(
                    "signing",
                    "Certificate \(identity.label) is revoked")
            }
        }
    }

    func matchingProfiles(covering bundleIdentifier: String) -> [ProvisioningProfile] {
        profiles.filter { $0.covers(bundleIdentifier: bundleIdentifier) }
    }

    /// Avoid offering a Store signing action when the currently usable
    /// identity has no imported profile covering the app's main bundle.
    /// The pipeline still validates profile trust and every nested target.
    func hasProfileForSigning(bundleIdentifier: String) -> Bool {
        guard let identity = preferredIdentity else { return false }
        let team = identity.teamIdentifier ?? ""
        return profiles.contains { profile in
            profile.isValid()
                && profile.covers(bundleIdentifier: bundleIdentifier)
                && profile.developerCertificates.contains(identity.certificateDER)
                && profile.matches(teamIdentifier: team)
        }
    }

    /// At least one currently valid profile authorizes this identity. Used
    /// for packages whose bundle identifier is not known until inspection.
    func hasEligibleProfileForSigning() -> Bool {
        guard let identity = preferredIdentity else { return false }
        let team = identity.teamIdentifier ?? ""
        return profiles.contains { profile in
            profile.isValid()
                && profile.developerCertificates.contains(identity.certificateDER)
                && profile.matches(teamIdentifier: team)
        }
    }

    /// The identity a new signing run picks by default — the first
    /// that passes the shared availability rule, so an expired or
    /// revoked certificate is never advertised as the active pick.
    var preferredIdentity: PKCS12Identity? {
        identities.first { identity in
            SigningIdentityAvailability.isUsable(
                SigningIdentityAvailability.snapshot(
                    for: identity, isRevoked: isRevoked(identity)))
        }
    }
}

private func readBoundedProfileData(from url: URL) throws -> Data {
    guard url.isFileURL,
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
        values.isRegularFile == true,
        values.isSymbolicLink != true
    else {
        throw ProvisioningProfile.ProfileError.notAProfile("the saved file is not a safe regular file")
    }
    if let size = values.fileSize, size > ProvisioningProfile.maximumImportSize {
        throw ProvisioningProfile.ProfileError.tooLarge
    }
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    guard let data = try handle.read(upToCount: ProvisioningProfile.maximumImportSize + 1),
        data.count <= ProvisioningProfile.maximumImportSize
    else {
        throw ProvisioningProfile.ProfileError.tooLarge
    }
    return data
}

private func readBoundedCredentialData(from url: URL, maximumSize: Int) throws -> Data {
    guard url.isFileURL,
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
        values.isRegularFile == true,
        values.isSymbolicLink != true
    else {
        throw PKCS12Identity.ImportError.unreadable("the selected file is not a safe regular file")
    }
    if let size = values.fileSize, size > maximumSize {
        throw PKCS12Identity.ImportError.tooLarge
    }
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    guard let data = try handle.read(upToCount: maximumSize + 1),
        data.count <= maximumSize
    else {
        throw PKCS12Identity.ImportError.tooLarge
    }
    return data
}
