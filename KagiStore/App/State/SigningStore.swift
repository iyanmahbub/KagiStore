//
//  SigningStore.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import CryptoKit
import SwiftUI
import KagiStoreKit

struct StoredSigningIdentity: Codable, Sendable {
    let label: String
    /// Imported PKCS#12 credentials. Nil only for a native CSR-issued identity.
    let p12Base64: String?
    let password: String?
    let profileBase64: String
    /// Exact leaf-certificate fingerprint; optional for older Keychain indexes.
    let certificateFingerprint: String?
    /// Non-secret certificate material and opaque Keychain tag for native-issued identities.
    // Optional properties intentionally have no declaration-time defaults:
    // synthesized Codable must include them in CodingKeys while decodeIfPresent
    // keeps older index records backward-compatible.
    let issuedCertificateDERBase64: String?
    let issuedChainDERBase64: [String]?
    let issuedKeychainTagBase64: String?
}

private struct StoredSigningAccount: Codable, Sendable {
    let email: String
    let session: AccountSession
}

private struct StoredPendingCertificateRequest: Codable, Sendable {
    let csrDERBase64: String
    let commonName: String
    let teamIdentifier: String
    let keychainApplicationTagBase64: String
    let portalRequestID: String?
    let submissionAttempted: Bool?
}

private struct SigningStoreLoadSnapshot: Sendable {
    let identities: [PKCS12Identity]
    let profiles: [ProvisioningProfile]
    let accounts: [AccountSession]
    let nativeAppleSessions: [AppleIDNativeSession]
    let activeNativeAppleAccountIdentifier: String?
    let nativeAppleTeamIdentifiers: [String: String]
    let nativeAppleTeamHasInventoryEvidence: [String: Bool]
    let activeAccountID: String?
    /// Per-app account choices, restored with the sessions they point at.
    let perAppAccountIDs: [String: String]
    let warnings: [String]
}

/// Non-secret recovery metadata for the profile-first certificate restore transaction.
/// It contains fingerprints and profile hashes only; never P12 bytes or passwords.
private struct CertificateRestoreJournal: Codable {
    struct ProfileArtifact: Codable {
        let uuid: String
        let sha256: String
    }
    let version: Int
    let identityFingerprints: [String]
    let profiles: [ProfileArtifact]
}

/// Main-actor FIFO gate for Apple sign-in operations. The active slot remains
/// occupied across suspension points, so a 2FA challenge and its follow-up
/// cannot be interleaved with another account's sign-in.
@MainActor
private final class AppleIDSignInFIFO {
    private var isOccupied = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        if !isOccupied {
            isOccupied = true
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func release() {
        if waiters.isEmpty {
            isOccupied = false
        } else {
            // Keep the slot occupied while handing it directly to the oldest waiter.
            waiters.removeFirst().resume()
        }
    }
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
    @Published private(set) var pendingCertificateRequest: CertificateIssuer.PendingRequest?
    @Published private(set) var pendingDistributionCertificateRequest: CertificateIssuer.PendingRequest?
    @Published private(set) var isIssuingDistributionCertificate = false
    @Published private(set) var isIssuingDevelopmentCertificate = false
    @Published private(set) var identityRevision: UInt64 = 0
    @Published private(set) var profiles: [ProvisioningProfile] = []
    /// Every session that has signed in and not been signed out.
    @Published private(set) var accounts: [AccountSession] = []
    /// Native Apple sessions are separate from relay/provider AccountSession values.
    @Published private(set) var nativeAppleSessions: [AppleIDNativeSession] = []
    /// Explicit account selection applies to Apple-account actions only; it
    /// does not alter the certificate pinned to a signing request.
    @Published private(set) var activeNativeAppleAccountIdentifier: String?
    /// Verified Developer Program team selection, keyed by the native Apple DSID.
    @Published private(set) var nativeAppleTeamIdentifiers: [String: String] = [:]
    @Published private(set) var nativeAppleTeams: [String: [AppleDeveloperPortalClient.Team]] = [:]
    /// Inventory evidence is session-scoped and must be refreshed after relaunch.
    @Published private(set) var nativeAppleTeamHasInventoryEvidence: [String: Bool] = [:]
    @Published private(set) var nativeAppleTeamErrors: [String: String] = [:]
    var nativeAppleSession: AppleIDNativeSession? {
        guard let activeNativeAppleAccountIdentifier else { return nil }
        return nativeAppleSessions.first {
            $0.grandSlamCredentials.accountIdentifier.adsid == activeNativeAppleAccountIdentifier
        }
    }
    /// The session operations run against, by Apple ID email.
    @Published private(set) var activeAccountID: String?

    /// Which account signs which app. One default plus overrides, because a
    /// person can hold two Apple IDs and swapping the global selection before
    /// every refresh is how the wrong account ends up signing the wrong package.
    @Published private(set) var perAppAccountIDs: [String: String] = [:]

    /// The preference in force: the active account as default, with overrides.
    var accountPreference: SigningAccountPreference {
        SigningAccountPreference(
            defaultAccountID: activeAccountID, perApp: perAppAccountIDs)
    }

    /// The account offered for an app, and where that choice came from.
    func signingAccount(
        forApp bundleIdentifier: String
    ) -> (accountID: String?, source: SigningAccountPreference.Source) {
        accountPreference.selection(
            for: bundleIdentifier,
            available: Set(accounts.map(\.appleIDEmail))
        )
    }

    /// Pins an app to one account, or clears the pin when `appleID` is nil.
    func setSigningAccount(_ appleID: String?, forApp bundleIdentifier: String) {
        guard !bundleIdentifier.isEmpty else { return }
        if let appleID, !appleID.isEmpty,
            !accounts.contains(where: { $0.appleIDEmail == appleID })
        {
            lastError = "That account is not signed in on this device."
            return
        }
        var preference = accountPreference
        preference.setAccount(appleID, for: bundleIdentifier)
        perAppAccountIDs = preference.perApp
        persistAccounts()
    }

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
    @Published private(set) var isAuthenticatingAppleAccount = false
    @Published private(set) var nativeVerificationDelivery: AppleIDTwoFactorDelivery?
    @Published private(set) var nativeTrustedPhoneNumbers: [AppleIDTrustedPhoneNumber] = []
    @Published private(set) var nativeSelectedPhoneNumberID: Int?
    @Published private(set) var isResendingNativeAppleVerification = false
    /// Revocation answers from the last OCSP check, keyed by certificate fingerprint.
    @Published private(set) var revocation: [String: RevocationStatus] = [:]
    /// True while a revocation check is in flight.
    @Published private(set) var checkingRevocation = false

    private let vault: CredentialVault
    private let nativeAppleAuthorizer: GrandSlamNativeAppleAccountAuthorizer
    /// The Developer Portal half of an Apple ID session: devices, App IDs, and
    /// the seven-day development profile.
    let developerPortal: AppleDeveloperPortalClient
    private var pendingNativeChallenge: NativeAppleTwoFactorChallenge?
    private let appleIDSignInFIFO = AppleIDSignInFIFO()
    /// Cancellation handles for in-flight Anisette and Developer Portal work,
    /// keyed by the exact native Apple account DSID.
    private var activeNativePortalCancellations: [String: [UUID: () -> Void]] = [:]
    /// Tombstones close the race between a user's removal tap and Keychain deletion.
    private var revokingNativeAppleAccountIDs: Set<String> = []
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
    /// What the Developer Portal says this team holds, read with the signed-in
    /// Apple ID session. Empty until the user asks for a refresh.
    @Published private(set) var portalAppIDs: [AppleDeveloperPortalClient.AppID] = []
    @Published private(set) var portalDevices: [AppleDeveloperPortalClient.Device] = []
    @Published private(set) var portalCertificates: [AppleDeveloperPortalClient.DevelopmentCertificate] = []
    @Published private(set) var portalAppGroups: [AppleDeveloperPortalClient.AppGroup] = []
    @Published private(set) var portalUsageUpdatedAt: Date?
    @Published private(set) var portalUsageError: String?
    /// When Apple's portal asked KagiStore to pause, the deadline the countdown
    /// reads. Cleared on the next accepted call.
    @Published private(set) var serviceBusyUntil: Date?
    @Published private(set) var isRefreshingPortalUsage = false
    /// Set when the portal refused the Apple ID token (`resultCode` 1100) even
    /// after the machine identity was regenerated. The UI answers it with a
    /// pre-filled sign-in sheet, never with Apple's raw sentence.
    @Published private(set) var expiredAppleAccountEmail: String?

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
        self.developerPortal = AppleDeveloperPortalClient()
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
        -> [SigningPipelineIdentifier]
    {
        CodeSignerPipelineAdapter.router(signers: pipelineSigners)
            .candidates(requiring: required)
            .map(\.backend)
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
        let capable = router.candidates(requiring: required).map(\.backend.rawValue)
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
            log.capture(error, category: "signing", context: "Signing pipeline execution")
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
        // Reconcile a prior interrupted restore before enumerating profiles so
        // removed orphan files cannot remain in this launch's in-memory inventory.
        recoverCertificateRestoreJournal()
        let snapshot = await Task.detached(priority: .utility) {
            var warnings: [String] = []
            var restoredProfiles: [ProvisioningProfile] = []
            var conflictedProfileUUIDs = Set<String>()
            do {
                let files = try FileManager.default.contentsOfDirectory(
                    at: profilesDirectory,
                    includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                // A process can terminate after writing a restore staging file
                // but before moving it into the profile inventory. These files
                // are never valid profile records and are safe to remove on the
                // next launch only when their complete generated name matches.
                for file in files {
                    let name = file.lastPathComponent
                    guard name.hasPrefix(".restore-"), name.hasSuffix(".tmp") else {
                        continue
                    }
                    let identifier = String(name.dropFirst(".restore-".count).dropLast(".tmp".count))
                    guard UUID(uuidString: identifier) != nil else { continue }
                    do {
                        let values = try file.resourceValues(forKeys: [
                            .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
                        ])
                        guard values.isRegularFile == true,
                            values.isSymbolicLink != true,
                            let size = values.fileSize,
                            size <= ProvisioningProfile.maximumImportSize
                        else {
                            warnings.append("An interrupted certificate-restore staging artifact was unsafe and was retained.")
                            continue
                        }
                        try FileManager.default.removeItem(at: file)
                    } catch {
                        warnings.append("An interrupted certificate-restore staging artifact could not be removed.")
                    }
                }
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
            var restoredIdentityBackups: [(index: Int, entry: StoredSigningIdentity, identity: PKCS12Identity)] = []
            do {
                let blob = try vault.readString(forKey: identityIndexKey)
                let indexData = Data(blob.utf8)
                guard indexData.count <= 16 * 1_048_576 else {
                    throw VaultError.unexpectedData
                }
                let entries = try JSONDecoder().decode(
                    [StoredSigningIdentity].self, from: indexData)
                guard entries.count <= 64 else { throw VaultError.unexpectedData }
                for (entryIndex, entry) in entries.enumerated() {
                    do {
                        let identity: PKCS12Identity
                        if let p12Text = entry.p12Base64,
                            let p12 = Data(base64Encoded: p12Text),
                            p12.count <= 8 * 1_048_576,
                            let password = entry.password
                        {
                            identity = try PKCS12Identity.importFrom(p12, password: password)
                        } else if let certificateText = entry.issuedCertificateDERBase64,
                            let certificateDER = Data(base64Encoded: certificateText),
                            let tagText = entry.issuedKeychainTagBase64,
                            let keychainTag = Data(base64Encoded: tagText),
                            let chainTexts = entry.issuedChainDERBase64,
                            chainTexts.count <= 8
                        {
                            let chain = chainTexts.compactMap { Data(base64Encoded: $0) }
                            guard chain.count == chainTexts.count else {
                                throw VaultError.unexpectedData
                            }
                            identity = try PKCS12Identity.restoreIssuedCertificate(
                                certificateDER: certificateDER,
                                chainDER: chain,
                                keychainApplicationTag: keychainTag)
                        } else {
                            warnings.append("A saved signing identity was incomplete and was skipped.")
                            continue
                        }
                        guard
                            entry.certificateFingerprint == nil
                                || entry.certificateFingerprint?.lowercased() == identity.stableReference
                        else {
                            warnings.append("A saved signing identity fingerprint did not match its certificate and was skipped.")
                            continue
                        }
                        guard
                            !restoredIdentities.contains(where: {
                                $0.stableReference == identity.stableReference
                            })
                        else {
                            warnings.append("A duplicate signing certificate was skipped during restore.")
                            continue
                        }
                        restoredIdentities.append(identity)
                        restoredIdentityBackups.append((index: entryIndex, entry: entry, identity: identity))
                    } catch {
                        warnings.append("A saved signing identity could not be restored.")
                    }
                }
            } catch VaultError.notFound {
                // No signing identities is normal on a fresh install.
            } catch {
                warnings.append("The saved signing identity index could not be read.")
            }

            // Migrate legacy records that predate the stable leaf fingerprint.
            // Only successfully restored identities are normalized; malformed
            // or unavailable records remain untouched for later recovery.
            if !restoredIdentityBackups.isEmpty {
                var didMigrateLegacyFingerprint = false
                do {
                    let blob = try vault.readString(forKey: identityIndexKey)
                    let data = Data(blob.utf8)
                    guard data.count <= 16 * 1_048_576 else {
                        throw VaultError.unexpectedData
                    }
                    var entries = try JSONDecoder().decode(
                        [StoredSigningIdentity].self, from: data)
                    guard entries.count <= 64 else { throw VaultError.unexpectedData }
                    for backup in restoredIdentityBackups
                    where entries.indices.contains(backup.index)
                        && entries[backup.index].certificateFingerprint == nil
                    {
                        let old = entries[backup.index]
                        didMigrateLegacyFingerprint = true
                        entries[backup.index] = StoredSigningIdentity(
                            label: old.label,
                            p12Base64: old.p12Base64,
                            password: old.password,
                            profileBase64: old.profileBase64,
                            certificateFingerprint: backup.identity.stableReference,
                            issuedCertificateDERBase64: old.issuedCertificateDERBase64,
                            issuedChainDERBase64: old.issuedChainDERBase64,
                            issuedKeychainTagBase64: old.issuedKeychainTagBase64)
                    }
                    let encoded = try JSONEncoder().encode(entries)
                    guard encoded.count <= 16 * 1_048_576,
                        let text = String(data: encoded, encoding: .utf8)
                    else { throw VaultError.unexpectedData }
                    if didMigrateLegacyFingerprint {
                        try vault.store(string: text, forKey: identityIndexKey)
                    }
                } catch {
                    warnings.append("Legacy signing identity metadata could not be migrated; existing records were retained.")
                }
            }

            // A missing profile file may be recovered from the backup attached
            // to the exact restored leaf certificate. Never bind by label,
            // team alone, or UUID alone.
            for backup in restoredIdentityBackups {
                let entry = backup.entry
                let identity = backup.identity
                guard let encoded = Data(base64Encoded: entry.profileBase64) else {
                    if !entry.profileBase64.isEmpty {
                        warnings.append("A saved profile backup was not valid Base64 and was ignored.")
                    }
                    continue
                }
                guard !encoded.isEmpty else { continue }
                guard encoded.count <= ProvisioningProfile.maximumImportSize else {
                    warnings.append("A saved profile backup exceeded the import size limit and was ignored.")
                    continue
                }
                do {
                    let profile = try ProvisioningProfile.parse(encoded)
                    guard profile.isValid(),
                        profile.signatureVerified,
                        profile.developerCertificates.contains(identity.certificateDER),
                        let team = identity.teamIdentifier,
                        !team.isEmpty,
                        profile.matches(teamIdentifier: team)
                    else {
                        warnings.append(
                            "A certificate's saved profile backup failed certificate, team, or signature checks and was not restored.")
                        continue
                    }
                    let key = profile.uuid.lowercased()
                    guard !conflictedProfileUUIDs.contains(key) else {
                        warnings.append("A saved profile backup conflicted with another profile using the same UUID and was not restored.")
                        continue
                    }
                    if let existing = restoredProfiles.first(where: {
                        $0.uuid.caseInsensitiveCompare(profile.uuid) == .orderedSame
                    }) {
                        guard existing.rawData == encoded else {
                            warnings.append("A saved profile backup did not match the profile already restored for its UUID.")
                            continue
                        }
                        continue
                    }

                    do {
                        try FileManager.default.createDirectory(
                            at: profilesDirectory,
                            withIntermediateDirectories: true)
                    } catch {
                        warnings.append("A saved profile backup could not be recovered because the profile directory could not be created.")
                        continue
                    }
                    let directoryValues = try? profilesDirectory.resourceValues(
                        forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                    guard directoryValues?.isDirectory == true,
                        directoryValues?.isSymbolicLink != true
                    else {
                        warnings.append(
                            "A saved profile backup could not be recovered because the profile directory was unavailable or unsafe.")
                        continue
                    }
                    let destination =
                        profilesDirectory
                        .appendingPathComponent("\(profile.uuid).mobileprovision")
                    if FileManager.default.fileExists(atPath: destination.path) {
                        let values = try? destination.resourceValues(
                            forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                        guard values?.isRegularFile == true,
                            values?.isSymbolicLink != true,
                            let size = values?.fileSize,
                            size <= ProvisioningProfile.maximumImportSize
                        else {
                            warnings.append(
                                "A saved profile backup was not restored because an unsafe or oversized file occupies its UUID.")
                            continue
                        }
                        let existingData = try? Data(contentsOf: destination)
                        if existingData == encoded { continue }
                        if let existingData,
                            let existingProfile = try? ProvisioningProfile.parse(existingData),
                            existingProfile.isValid(),
                            existingProfile.signatureVerified
                        {
                            warnings.append("A saved profile backup conflicted with a different valid profile using the same UUID.")
                            continue
                        }
                        // Replace only a bounded regular file that failed profile
                        // validation; preserve every valid but different profile.
                        try encoded.write(to: destination, options: .atomic)
                    } else {
                        try encoded.write(to: destination, options: .atomic)
                    }
                    restoredProfiles.append(profile)
                } catch {
                    warnings.append("A saved certificate profile backup could not be parsed or recovered.")
                }
            }
            restoredProfiles.sort { $0.expirationDate < $1.expirationDate }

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

            var perAppAccountIDs: [String: String] = [:]
            if let text = try? vault.readString(forKey: Self.perAppAccountKey),
                let data = text.data(using: .utf8),
                data.count <= 1_048_576,
                let decoded = try? JSONDecoder().decode([String: String].self, from: data)
            {
                perAppAccountIDs = decoded
            }
            let sessionVault = AppleIDSessionVault(vault: vault)
            let nativeSessions = sessionVault.loadAll()
            let storedNativeIdentifier = sessionVault.activeIdentifier()?.adsid
            let activeNativeIdentifier =
                nativeSessions.contains(where: {
                    $0.grandSlamCredentials.accountIdentifier.adsid == storedNativeIdentifier
                }) ? storedNativeIdentifier : nativeSessions.last?.grandSlamCredentials.accountIdentifier.adsid
            return SigningStoreLoadSnapshot(
                identities: restoredIdentities,
                profiles: restoredProfiles,
                accounts: restoredAccounts,
                nativeAppleSessions: nativeSessions,
                activeNativeAppleAccountIdentifier: activeNativeIdentifier,
                nativeAppleTeamIdentifiers: nativeSessions.reduce(into: [String: String]()) { result, session in
                    let identifier = session.grandSlamCredentials.accountIdentifier
                    do {
                        if let team = try sessionVault.selectedTeamIdentifier(for: identifier) {
                            result[identifier.adsid] = team
                        }
                    } catch {
                        warnings.append("A saved Developer Program team selection could not be read.")
                    }
                },
                nativeAppleTeamHasInventoryEvidence: [:],
                activeAccountID: activeAccountID,
                perAppAccountIDs: perAppAccountIDs,
                warnings: warnings)
        }.value

        identities = snapshot.identities
        if let blob = try? vault.readString(forKey: Self.pendingCertificateRequestKey),
            let data = blob.data(using: .utf8),
            data.count <= 128 * 1_024,
            let record = try? JSONDecoder().decode(StoredPendingCertificateRequest.self, from: data),
            let csr = Data(base64Encoded: record.csrDERBase64),
            !csr.isEmpty, csr.count <= 64 * 1_024,
            let tag = Data(base64Encoded: record.keychainApplicationTagBase64),
            !tag.isEmpty, tag.count <= 256
        {
            pendingCertificateRequest = CertificateIssuer.PendingRequest(
                csrDER: csr,
                commonName: record.commonName,
                teamIdentifier: record.teamIdentifier,
                keychainApplicationTag: tag,
                portalRequestID: record.portalRequestID,
                submissionAttempted: record.submissionAttempted ?? (record.portalRequestID != nil))
        } else {
            pendingCertificateRequest = nil
        }
        if let blob = try? vault.readString(forKey: Self.pendingDistributionCertificateRequestKey),
            let data = blob.data(using: .utf8),
            data.count <= 128 * 1_024,
            let record = try? JSONDecoder().decode(StoredPendingCertificateRequest.self, from: data),
            let csr = Data(base64Encoded: record.csrDERBase64),
            !csr.isEmpty, csr.count <= 64 * 1_024,
            let tag = Data(base64Encoded: record.keychainApplicationTagBase64),
            !tag.isEmpty, tag.count <= 256
        {
            pendingDistributionCertificateRequest = CertificateIssuer.PendingRequest(
                csrDER: csr,
                commonName: record.commonName,
                teamIdentifier: record.teamIdentifier,
                keychainApplicationTag: tag,
                portalRequestID: record.portalRequestID,
                submissionAttempted: record.submissionAttempted ?? (record.portalRequestID != nil))
        } else {
            pendingDistributionCertificateRequest = nil
        }
        identityRevision &+= 1
        profiles = snapshot.profiles
        accounts = snapshot.accounts
        nativeAppleSessions = snapshot.nativeAppleSessions
        activeNativeAppleAccountIdentifier = snapshot.activeNativeAppleAccountIdentifier
        nativeAppleTeamIdentifiers = snapshot.nativeAppleTeamIdentifiers
        nativeAppleTeamHasInventoryEvidence = snapshot.nativeAppleTeamHasInventoryEvidence
        activeAccountID = snapshot.activeAccountID
        perAppAccountIDs = snapshot.perAppAccountIDs
        if !snapshot.warnings.isEmpty {
            lastError =
                "Some saved signing data could not be loaded. The app remains available; review or re-import the affected credentials."
            log.notice("signing", "Saved signing data restore reported recoverable errors.")
        }
    }

    /// Reconciles a restore interrupted around the profile-file/Keychain commit.
    /// Ambiguous or unsafe state is retained for manual review; cleanup is never
    /// based on a filename alone.
    private func recoverCertificateRestoreJournal() {
        let url = profilesDirectory.appendingPathComponent(".certificate-restore-journal.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            let values = try url.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true,
                values.isSymbolicLink != true,
                let size = values.fileSize,
                size > 0, size <= 32 * 1_024
            else {
                log.notice("signing", "An unsafe certificate-restore journal was retained for review.")
                return
            }
            let data = try Data(contentsOf: url)
            let journal = try JSONDecoder().decode(CertificateRestoreJournal.self, from: data)
            guard journal.version == 1,
                !journal.identityFingerprints.isEmpty,
                journal.identityFingerprints.count <= 64,
                journal.identityFingerprints.allSatisfy({
                    $0.count == 64 && $0.allSatisfy(\.isHexDigit)
                }),
                journal.profiles.count <= 64,
                journal.profiles.allSatisfy({
                    UUID(uuidString: $0.uuid) != nil
                        && $0.sha256.count == 64
                        && $0.sha256.allSatisfy(\.isHexDigit)
                })
            else {
                log.notice("signing", "An invalid certificate-restore journal was retained for review.")
                return
            }
            // Read and decode the durable index independently. A Keychain
            // read/decoding failure is ambiguous and must never trigger rollback.
            let indexText: String?
            do {
                indexText = try vault.readString(forKey: identityIndexKey)
            } catch VaultError.notFound {
                indexText = nil
            } catch {
                log.notice("signing", "The certificate-restore journal was retained because the identity index could not be read.")
                return
            }
            let committed: Set<String>
            if let indexText {
                guard let indexData = indexText.data(using: .utf8),
                    indexData.count <= 16 * 1_048_576,
                    let entries = try? JSONDecoder().decode(
                        [StoredSigningIdentity].self, from: indexData),
                    entries.count <= 64
                else {
                    log.notice("signing", "The certificate-restore journal was retained because the identity index was invalid.")
                    return
                }
                committed = Set(entries.compactMap { $0.certificateFingerprint?.lowercased() })
            } else {
                committed = []
            }
            let expected = Set(journal.identityFingerprints.map { $0.lowercased() })
            if expected.isSubset(of: committed) {
                try FileManager.default.removeItem(at: url)
                return
            }
            // A failed Keychain commit leaves the previous identity index intact.
            // Remove only exact profile payloads named by the journal; unrelated,
            // replaced, or modified files are preserved.
            for artifact in journal.profiles {
                let profileURL =
                    profilesDirectory
                    .appendingPathComponent("\(artifact.uuid).mobileprovision")
                guard FileManager.default.fileExists(atPath: profileURL.path) else { continue }
                let fileValues = try profileURL.resourceValues(
                    forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                guard fileValues.isRegularFile == true,
                    fileValues.isSymbolicLink != true,
                    let fileSize = fileValues.fileSize,
                    fileSize <= ProvisioningProfile.maximumImportSize
                else { continue }
                let profileData = try readBoundedProfileData(from: profileURL)
                let digest = SHA256.hash(data: profileData)
                    .map { String(format: "%02x", $0) }.joined()
                guard digest.caseInsensitiveCompare(artifact.sha256) == .orderedSame,
                    let profile = try? ProvisioningProfile.parse(profileData),
                    profile.uuid.caseInsensitiveCompare(artifact.uuid) == .orderedSame
                else { continue }
                try FileManager.default.removeItem(at: profileURL)
            }
            try FileManager.default.removeItem(at: url)
            log.notice("signing", "An interrupted certificate restore was rolled back during startup.")
        } catch {
            log.notice("signing", "An interrupted certificate restore could not be reconciled; its journal was retained.")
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
        let identity: PKCS12Identity
        if let p12Text = entry.p12Base64,
            let p12 = Data(base64Encoded: p12Text),
            p12.count <= PKCS12Identity.maximumImportSize,
            let password = entry.password,
            let imported = try? PKCS12Identity.importFrom(p12, password: password)
        {
            identity = imported
        } else if let certificateText = entry.issuedCertificateDERBase64,
            let certificateDER = Data(base64Encoded: certificateText)
        {
            // The fingerprint is certificate-derived; Keychain availability is
            // checked during restore before the identity can enter memory.
            return entry.certificateFingerprint?.lowercased()
                == PKCS12Identity.fingerprint(for: certificateDER)
                ? entry.certificateFingerprint?.lowercased() : nil
        } else {
            return nil
        }
        let actualFingerprint = identity.stableReference
        guard
            entry.certificateFingerprint == nil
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
            // Treat the parsed leaf certificate—not the PKCS#12 container bytes,
            // filename, or display label—as the identity. Refuse an incomplete
            // or internally inconsistent identity before changing the vault.
            let fingerprint = identity.stableReference
            guard identity.certificateKeyMatchVerified,
                !identity.certificateDER.isEmpty,
                fingerprint.count == 64,
                fingerprint.unicodeScalars.allSatisfy({
                    CharacterSet(charactersIn: "0123456789abcdef").contains($0)
                })
            else {
                throw StoreError.preconditionFailed(
                    "The PKCS#12 certificate and private key could not be verified as one signing identity.")
            }
            if let profileData {
                let profile = try ProvisioningProfile.parse(profileData)
                guard profile.isValid() else {
                    throw StoreError.profileUnavailable(
                        "The provisioning profile is expired, not yet valid, or has an unverified Apple signature.")
                }
                guard profile.developerCertificates.contains(identity.certificateDER),
                    try DeveloperCertificateAuthorizer.authorizes(
                        certificateDER: identity.certificateDER,
                        in: profileData)
                else {
                    throw StoreError.profileUnavailable(
                        "The .p12 certificate is not authorized by the selected provisioning profile.")
                }
                guard let team = identity.teamIdentifier,
                    !team.isEmpty,
                    !profile.teamIdentifiers.isEmpty,
                    profile.matches(teamIdentifier: team)
                else {
                    throw StoreError.profileUnavailable(
                        "The certificate Team ID is missing or does not match the provisioning profile Team ID. Import a profile issued for this certificate's team."
                    )
                }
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
            let matchingEntries = stored.filter {
                certificateFingerprint(for: $0) == fingerprint
            }
            let matchingEntry = matchingEntries.first
            // Collapse any legacy duplicate records for the same leaf
            // certificate, including P12 files re-exported with new salts.
            stored.removeAll {
                certificateFingerprint(for: $0) == fingerprint
            }
            let p12Base64 = data.base64EncodedString()
            stored.append(
                StoredSigningIdentity(
                    label: identity.label,
                    p12Base64: p12Base64,
                    password: password,
                    profileBase64: (profileData?.base64EncodedString()
                        ?? matchingEntry?.profileBase64
                        ?? Data().base64EncodedString()),
                    certificateFingerprint: fingerprint,
                    issuedCertificateDERBase64: nil,
                    issuedChainDERBase64: nil,
                    issuedKeychainTagBase64: nil))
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
                    if importNotice == nil,
                        identity.teamIdentifier == nil
                            || identity.teamIdentifier?.isEmpty == true
                            || profile.teamIdentifiers.isEmpty
                            || !profile.matches(teamIdentifier: identity.teamIdentifier ?? "")
                    {
                        importNotice =
                            "The certificate and provisioning profile do not provide a verified matching Team ID. Signing with this pair will be refused."
                    } else if importNotice == nil, !profile.isValid() {
                        importNotice =
                            "The bundled profile expired on \(profile.expirationDate.formatted(date: .abbreviated, time: .omitted)); renew it before signing."
                    }
                }
            }
            lastError = profileImportError.map {
                "Certificate imported, but its provisioning profile was not imported: \($0)"
            }
            if !matchingEntries.isEmpty, importNotice == nil {
                importNotice =
                    matchingEntries.count > 1
                    ? "Duplicate entries for this certificate were consolidated into one signing identity."
                    : "This signing certificate was already imported. Its credential entry was refreshed without creating a duplicate."
            }
            log.info("signing", "Imported certificate \(identity.label)")
            return true
        } catch {
            log.capture(error, category: "certificates", context: "PKCS#12 identity import")
            lastError = "Could not import that certificate: \(error.localizedDescription)"
            log.error("signing", lastError ?? "")
            return false
        }
    }

    /// Persists the non-secret CSR request metadata so the certificate can
    /// be imported after returning from Apple's Developer website or relaunching.
    func savePendingCertificateRequest(_ request: CertificateIssuer.PendingRequest) throws {
        guard !request.csrDER.isEmpty, request.csrDER.count <= 64 * 1_024,
            !request.keychainApplicationTag.isEmpty,
            request.keychainApplicationTag.count <= 256,
            !request.teamIdentifier.isEmpty,
            request.portalRequestID.map({ !$0.isEmpty && $0.count <= 256 }) ?? true,
            request.portalRequestID == nil || request.submissionAttempted
        else { throw VaultError.unexpectedData }
        let record = StoredPendingCertificateRequest(
            csrDERBase64: request.csrDER.base64EncodedString(),
            commonName: request.commonName,
            teamIdentifier: request.teamIdentifier,
            keychainApplicationTagBase64: request.keychainApplicationTag.base64EncodedString(),
            portalRequestID: request.portalRequestID,
            submissionAttempted: request.submissionAttempted)
        let data = try JSONEncoder().encode(record)
        guard data.count <= 128 * 1_024,
            let string = String(data: data, encoding: .utf8)
        else { throw VaultError.unexpectedData }
        try vault.store(string: string, forKey: Self.pendingCertificateRequestKey)
        pendingCertificateRequest = request
    }

    /// Records that the person submitted the exported CSR on Apple's
    /// website. Future automatic actions inspect inventory only and never
    /// submit the same request a second time.
    func markPendingCertificateRequestSubmittedManually() throws {
        guard let request = pendingCertificateRequest else {
            throw StoreError.preconditionFailed("There is no pending certificate request.")
        }
        guard !request.submissionAttempted else { return }
        try savePendingCertificateRequest(
            request.withPortalSubmission(requestID: nil, attempted: true))
    }

    /// Clears pending CSR metadata after successful issuance, or discards its
    /// generated private key when the user explicitly abandons the request.
    func clearPendingCertificateRequest(discardPrivateKey: Bool = false) {
        if discardPrivateKey, let request = pendingCertificateRequest {
            do {
                try KeychainPrivateKeyStore.deleteGeneratedKey(
                    applicationTag: request.keychainApplicationTag)
            } catch {
                lastError = "Could not remove the abandoned certificate request key: " + error.localizedDescription
                return
            }
        }
        do {
            try vault.delete(forKey: Self.pendingCertificateRequestKey)
            pendingCertificateRequest = nil
        } catch VaultError.notFound {
            pendingCertificateRequest = nil
        } catch {
            lastError = "Could not clear the pending certificate request: " + error.localizedDescription
        }
    }

    private static let pendingCertificateRequestKey = "apple-certificate-pending-request"

    /// Registers a certificate issued for a KagiStore-generated CSR.
    /// Only public certificate material and the opaque Keychain tag are stored
    /// in the identity index; the private key remains device-only in Keychain.
    @discardableResult
    func importIssuedCertificate(
        request: CertificateIssuer.PendingRequest,
        issuedCertificate: CertificateIssuer.IssuedCertificate,
        profileData: Data? = nil
    ) -> Bool {
        importNotice = nil
        lastError = nil
        do {
            let identity = try CertificateIssuer.makeSigningIdentity(
                for: request,
                issuedCertificate: issuedCertificate)
            if let profileData {
                let profile = try ProvisioningProfile.parse(profileData)
                guard profile.isValid(),
                    profile.signatureVerified,
                    try DeveloperCertificateAuthorizer.authorizes(
                        certificateDER: identity.certificateDER,
                        in: profileData),
                    profile.matches(teamIdentifier: request.teamIdentifier)
                else {
                    throw StoreError.profileUnavailable(
                        "The downloaded profile does not authorize the issued certificate and requested team.")
                }
            }
            var entries: [StoredSigningIdentity]
            do {
                let data = Data(try vault.readString(forKey: identityIndexKey).utf8)
                guard data.count <= 16 * 1_048_576 else { throw VaultError.unexpectedData }
                entries = try JSONDecoder().decode([StoredSigningIdentity].self, from: data)
                guard entries.count <= 64 else { throw VaultError.unexpectedData }
            } catch VaultError.notFound {
                entries = []
            }
            entries.removeAll {
                certificateFingerprint(for: $0) == identity.stableReference
            }
            entries.append(
                StoredSigningIdentity(
                    label: identity.label,
                    p12Base64: nil,
                    password: nil,
                    profileBase64: (profileData ?? Data()).base64EncodedString(),
                    certificateFingerprint: identity.stableReference,
                    issuedCertificateDERBase64: issuedCertificate.certificateDER.base64EncodedString(),
                    issuedChainDERBase64: issuedCertificate.chainDER.map { $0.base64EncodedString() },
                    issuedKeychainTagBase64: request.keychainApplicationTag.base64EncodedString()))
            guard entries.count <= 64 else { throw VaultError.unexpectedData }
            let encoded = try JSONEncoder().encode(entries)
            guard encoded.count <= 16 * 1_048_576,
                let string = String(data: encoded, encoding: .utf8)
            else { throw VaultError.unexpectedData }
            try vault.store(string: string, forKey: identityIndexKey)

            identities.removeAll { $0.stableReference == identity.stableReference }
            identities.append(identity)
            identityRevision &+= 1
            if let profileData { importProfile(data: profileData) }
            log.info("signing", "Registered Apple-issued certificate (\(identity.label))")
            return true
        } catch {
            log.capture(error, category: "certificates", context: "Register Apple-issued certificate")
            lastError = "Could not register the issued Apple certificate: \(error.localizedDescription)"
            log.error("signing", lastError ?? "")
            return false
        }
    }

    /// Issues a development certificate through the authenticated native
    /// Apple Developer Portal session. The CSR key remains in Keychain and is
    /// reused after transient failures; a successful response is accepted only
    /// after the returned certificate proves possession of that exact key.
    @discardableResult
    func issueDevelopmentCertificateForActiveTeam() async -> Bool {
        guard let session = nativeAppleSession else {
            lastError = "Sign in with an Apple Account before requesting a development certificate."
            return false
        }
        guard
            let team = nativeAppleTeamIdentifiers[
                session.grandSlamCredentials.accountIdentifier.adsid],
            !team.isEmpty
        else {
            lastError = "Select and verify a Developer Portal Team before requesting a certificate."
            return false
        }
        guard !isIssuingDevelopmentCertificate else { return false }

        // A free team has a very small development-certificate budget. A
        // second certificate can invalidate the one another sideloading tool
        // is already using, so inspect Apple's inventory before creating a
        // fresh CSR. An ambiguous in-flight KagiStore request is exempt: it
        // must be resolved from inventory rather than submitted again.
        if pendingCertificateRequest?.submissionAttempted != true {
            do {
                let membership = try await portalAction(session: session) { session, anisette in
                    let teams = try await self.developerPortal.teams(
                        session: session, anisette: anisette)
                    guard
                        let selected = teams.first(where: {
                            $0.teamIdentifier.caseInsensitiveCompare(team) == .orderedSame
                        })
                    else {
                        throw AppleDeveloperPortalClient.Failure.rejected(
                            "The selected team is no longer present in Apple's account inventory.")
                    }
                    return selected.membership
                }
                if membership == .free {
                    let certificates = try await portalAction(session: session) { session, anisette in
                        try await self.developerPortal.developmentCertificates(
                            session: session, anisette: anisette, teamIdentifier: team)
                    }
                    let now = Date()
                    let activeCertificates = certificates.filter { certificate in
                        let status = certificate.status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        let notRevoked = !status.contains("revok") && !status.contains("invalid")
                        let notExpired = certificate.expirationDate.map { $0 > now } ?? true
                        return notRevoked && notExpired
                    }
                    guard activeCertificates.isEmpty else {
                        lastError =
                            "Apple already lists an active development certificate for this free team. Import its matching .p12, or explicitly revoke the existing certificate before requesting another. KagiStore did not create a replacement."
                        log.notice("signing", "Skipped free-team certificate issuance because an active portal certificate already exists.")
                        return false
                    }
                }
            } catch {
                log.capture(
                    error, category: "apple-account.certificates",
                    context: "Check existing development certificates before issuance")
                lastError =
                    "Could not verify the existing Apple development certificates. No new certificate was requested: "
                    + error.localizedDescription
                return false
            }
        }

        if let pendingCertificateRequest,
            pendingCertificateRequest.teamIdentifier != team
        {
            lastError = "A certificate request for another team is still pending. Finish or discard it before switching teams."
            return false
        }

        isIssuingDevelopmentCertificate = true
        defer { isIssuingDevelopmentCertificate = false }
        do {
            var request: CertificateIssuer.PendingRequest
            if let pendingCertificateRequest {
                request = pendingCertificateRequest
            } else {
                request = try CertificateIssuer.makeRequest(
                    commonName: "Apple Development",
                    teamIdentifier: team)
                do {
                    try savePendingCertificateRequest(request)
                } catch {
                    try? KeychainPrivateKeyStore.deleteGeneratedKey(
                        applicationTag: request.keychainApplicationTag)
                    throw error
                }
            }

            if !request.submissionAttempted {
                // Persist the ambiguous in-flight state before contacting Apple.
                // If the response is lost or the app exits, a retry searches the
                // inventory instead of submitting a duplicate CSR.
                request = request.withPortalSubmission(requestID: nil, attempted: true)
                try savePendingCertificateRequest(request)
                do {
                    let requestID = try await portalAction(session: session) { session, anisette in
                        try await self.developerPortal.submitDevelopmentCertificateRequest(
                            request: request,
                            session: session,
                            anisette: anisette,
                            teamIdentifier: team)
                    }
                    request = request.withPortalSubmission(
                        requestID: requestID,
                        attempted: true)
                    try savePendingCertificateRequest(request)
                } catch let portalFailure as AppleDeveloperPortalClient.Failure {
                    switch portalFailure {
                    case .noSession, .invalidInput(_), .rejected(_), .sessionExpired, .serviceBusy(_):
                        // These are explicit pre-acceptance refusals. A later
                        // user retry may safely submit again after the remedy.
                        request = request.withPortalSubmission(
                            requestID: nil,
                            attempted: false)
                        try? savePendingCertificateRequest(request)
                    case .transport(_), .malformed(_):
                        // The request may have reached Apple. Keep attempted=true.
                        break
                    }
                    throw portalFailure
                }
            }
            let issued = try await portalAction(session: session) { session, anisette in
                try await self.developerPortal.resolveDevelopmentCertificate(
                    request: request,
                    requestID: request.portalRequestID,
                    session: session,
                    anisette: anisette,
                    teamIdentifier: team)
            }
            guard
                importIssuedCertificate(
                    request: request,
                    issuedCertificate: issued)
            else {
                throw StoreError.preconditionFailed(
                    lastError ?? "The Apple-issued certificate could not be registered.")
            }
            clearPendingCertificateRequest()
            lastError = nil
            return true
        } catch {
            log.capture(
                error, category: "apple-account.certificates",
                context: "Issue Apple development certificate")
            lastError = "Could not issue an Apple development certificate: " + error.localizedDescription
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
                    certificateFingerprint: identity.stableReference,
                    issuedCertificateDERBase64: nil,
                    issuedChainDERBase64: nil,
                    issuedKeychainTagBase64: nil),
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
        let restoreJournalURL =
            profilesDirectory
            .appendingPathComponent(".certificate-restore-journal.json")
        let journal = CertificateRestoreJournal(
            version: 1,
            identityFingerprints: prepared.map { $0.identity.stableReference },
            profiles: prepared.compactMap { item -> CertificateRestoreJournal.ProfileArtifact? in
                guard let profile = item.profile, let data = item.profileData else { return nil }
                return CertificateRestoreJournal.ProfileArtifact(
                    uuid: profile.uuid,
                    sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
            })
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

            // Persist non-secret intent before the first profile move. On relaunch,
            // the Keychain index determines whether this batch committed.
            let journalData = try JSONEncoder().encode(journal)
            guard journalData.count <= 32 * 1_024 else { throw VaultError.unexpectedData }
            try journalData.write(
                to: restoreJournalURL,
                options: [.atomic, .completeFileProtection])

            // Install profile files first. Until the identity index commits, a
            // crash can leave only harmless orphan profiles; the journal lets
            // startup distinguish that case from a committed batch.
            var installed: [URL] = []
            do {
                for file in staged {
                    try FileManager.default.moveItem(
                        at: file.temporary,
                        to: file.destination)
                    installed.append(file.destination)
                }
                try vault.store(string: nextString, forKey: identityIndexKey)
                // The Keychain index is the commit point. A stale journal after
                // this point is harmless; startup will verify the fingerprints.
                try? FileManager.default.removeItem(at: restoreJournalURL)
            } catch {
                let commitError = error.localizedDescription
                var rollbackErrors: [String] = []
                for url in installed {
                    do {
                        try FileManager.default.removeItem(at: url)
                    } catch {
                        rollbackErrors.append("new profile cleanup failed")
                    }
                }
                for file in staged where FileManager.default.fileExists(atPath: file.temporary.path) {
                    do {
                        try FileManager.default.removeItem(at: file.temporary)
                    } catch {
                        rollbackErrors.append("staged profile cleanup failed")
                    }
                }
                if rollbackErrors.isEmpty { throw error }
                throw StoreError.preconditionFailed(
                    "Profile restore failed (\(commitError)); \(rollbackErrors.joined(separator: ", ")). The existing identity index was not intentionally replaced; review the profile directory before retrying."
                )
            }
        } catch {
            for file in staged { try? FileManager.default.removeItem(at: file.temporary) }
            throw error
        }

        // The durable index now contains exactly one refreshed record per
        // certificate fingerprint. Mirror that replacement in memory instead
        // of keeping a stale PKCS12Identity instance from an earlier import.
        for item in prepared {
            identities.removeAll {
                $0.stableReference == item.identity.stableReference
            }
            identities.append(item.identity)
        }

        // UUID is the profile's stable identity. The disk check above only
        // accepts byte-identical existing profiles, so replace any stale
        // in-memory representation and collapse legacy duplicate UUID entries.
        let restoredProfiles = prepared.compactMap(\.profile) + alreadyPresent
        let restoredUUIDs = Set(restoredProfiles.map { $0.uuid.lowercased() })
        profiles.removeAll { restoredUUIDs.contains($0.uuid.lowercased()) }
        profiles.append(contentsOf: restoredProfiles)
        profiles.sort { $0.expirationDate < $1.expirationDate }
        identityRevision &+= 1
        lastError = nil
        return prepared.count
    }

    /// The stored identities as backup entries: the original `.p12`
    /// bytes, their passwords, and any profile that came with them.
    func exportableCertificates() throws -> [BackupBundle.SavedCertificate] {
        let blob: String
        do {
            blob = try vault.readString(forKey: identityIndexKey)
        } catch VaultError.notFound {
            return []
        }
        guard let data = blob.data(using: .utf8), data.count <= 16 * 1_048_576 else {
            throw VaultError.unexpectedData
        }
        let entries = try JSONDecoder().decode([StoredSigningIdentity].self, from: data)
        guard entries.count <= 64 else { throw VaultError.unexpectedData }

        var result: [BackupBundle.SavedCertificate] = []
        for entry in entries {
            // Native-issued identities are device-Keychain backed and do not
            // have a portable PKCS#12 representation.
            guard let p12Text = entry.p12Base64 else { continue }
            guard let p12 = Data(base64Encoded: p12Text),
                !p12.isEmpty, p12.count <= PKCS12Identity.maximumImportSize,
                let password = entry.password
            else { throw VaultError.unexpectedData }

            let identity = try PKCS12Identity.importFrom(p12, password: password)
            if let fingerprint = entry.certificateFingerprint,
                fingerprint.lowercased() != identity.stableReference
            {
                throw StoreError.preconditionFailed(
                    "A saved certificate no longer matches its recorded fingerprint. The backup was not created.")
            }

            guard let decodedProfile = Data(base64Encoded: entry.profileBase64) else {
                throw VaultError.unexpectedData
            }
            let profile: Data?
            if !decodedProfile.isEmpty {
                guard decodedProfile.count <= ProvisioningProfile.maximumImportSize else {
                    throw VaultError.unexpectedData
                }
                let parsed = try ProvisioningProfile.parse(decodedProfile)
                guard parsed.signatureVerified,
                    try DeveloperCertificateAuthorizer.authorizes(
                        certificateDER: identity.certificateDER,
                        in: decodedProfile),
                    let team = identity.teamIdentifier,
                    parsed.matches(teamIdentifier: team)
                else {
                    throw StoreError.profileUnavailable(
                        "A saved provisioning profile no longer authorizes its signing certificate. The backup was not created.")
                }
                profile = decodedProfile
            } else {
                profile = nil
            }

            result.append(
                BackupBundle.SavedCertificate(
                    label: entry.label,
                    p12: p12,
                    password: password,
                    profile: profile))
        }
        return result
    }

    /// Resolves one exact certificate by DER fingerprint, never by its
    /// potentially duplicated display name.
    func exportableCertificate(for stableReference: String) -> BackupBundle.SavedCertificate? {
        (try? exportableCertificates())?.first { saved in
            guard
                let identity = try? PKCS12Identity.importFrom(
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
        let removedIdentity = identities.first(where: { $0.stableReference == stableReference })
        let retained = entries.filter { certificateFingerprint(for: $0) != stableReference }
        guard retained.count < entries.count, let removedIdentity else {
            throw StoreError.preconditionFailed("The selected certificate could not be matched to its Keychain entry.")
        }

        // Only consider profiles whose signed DeveloperCertificates array
        // contains exactly the identity being removed. Multi-certificate
        // profiles are shared assets and are never auto-cleaned here.
        let cleanupCandidates = profiles.filter { profile in
            profile.developerCertificates.count == 1
                && profile.developerCertificates[0] == removedIdentity.certificateDER
        }
        let retainedProfileUUIDs = Set(
            retained.compactMap { entry -> String? in
                guard let data = Data(base64Encoded: entry.profileBase64),
                    !data.isEmpty,
                    data.count <= ProvisioningProfile.maximumImportSize,
                    let profile = try? ProvisioningProfile.parse(data)
                else { return nil }
                return profile.uuid.lowercased()
            })
        let unusedProfileUUIDs =
            cleanupCandidates
            .map(\.uuid)
            .filter { !retainedProfileUUIDs.contains($0.lowercased()) }

        if retained.isEmpty {
            try vault.delete(forKey: identityIndexKey)
        } else {
            let encoded = try JSONEncoder().encode(retained)
            guard encoded.count <= 16 * 1_048_576,
                let text = String(data: encoded, encoding: .utf8)
            else { throw VaultError.unexpectedData }
            try vault.store(string: text, forKey: identityIndexKey)
        }
        if let issuedEntry = entries.first(where: {
            certificateFingerprint(for: $0) == stableReference
                && $0.issuedKeychainTagBase64 != nil
        }), let tagText = issuedEntry.issuedKeychainTagBase64,
            let tag = Data(base64Encoded: tagText)
        {
            try? KeychainPrivateKeyStore.deleteGeneratedKey(applicationTag: tag)
        } else {
            try? KeychainPrivateKeyStore.deleteKey(for: removedIdentity.certificateDER)
        }
        identities.removeAll { $0.stableReference == stableReference }
        revocation.removeValue(forKey: stableReference)
        identityRevision &+= 1
        lastError = nil

        // Profile cleanup is deliberately best-effort after the credential
        // index has committed. A cleanup failure must not report that the
        // already-removed certificate is still present or roll it back.
        for uuid in unusedProfileUUIDs {
            do {
                try removeProfile(uuid: uuid)
            } catch {
                log.notice(
                    "certificates.cleanup",
                    "Certificate removal succeeded, but unused profile \(uuid) was retained because safe cleanup failed: \(error.localizedDescription)"
                )
            }
        }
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

    /// Persists an Apple-issued profile only after the caller has completed
    /// compatibility checks and the device accepted the replacement grant.
    @discardableResult
    func persistVerifiedRenewedProfile(_ profile: ProvisioningProfile) -> Bool {
        guard profile.signatureVerified, profile.isValid(),
            !profile.uuid.isEmpty, profile.rawData.count <= ProvisioningProfile.maximumImportSize
        else { return false }
        do {
            try FileManager.default.createDirectory(
                at: profilesDirectory, withIntermediateDirectories: true)
            let directoryValues = try profilesDirectory.resourceValues(
                forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard directoryValues.isDirectory == true,
                directoryValues.isSymbolicLink != true
            else { throw StoreError.preconditionFailed("The profile directory is not safe.") }
            let destination =
                profilesDirectory
                .appendingPathComponent("\(profile.uuid).mobileprovision")
            if FileManager.default.fileExists(atPath: destination.path) {
                guard
                    let existing = profiles.first(where: {
                        $0.uuid.caseInsensitiveCompare(profile.uuid) == .orderedSame
                    }), try readBoundedProfileData(from: destination) == existing.rawData
                else {
                    throw StoreError.preconditionFailed(
                        "An untracked or changed profile file already uses the renewed profile UUID.")
                }
            }
            try profile.rawData.write(to: destination, options: .atomic)
            profiles.removeAll {
                $0.uuid.caseInsensitiveCompare(profile.uuid) == .orderedSame
            }
            profiles.append(profile)
            profiles.sort { $0.expirationDate < $1.expirationDate }
            identityRevision &+= 1
            lastError = nil
            return true
        } catch {
            lastError = "The renewed profile was accepted by the device but could not be persisted locally: \(error.localizedDescription)"
            return false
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
            if let existing = existingProfile, existing.rawData != data {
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
            let destination =
                profilesDirectory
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
        guard
            let profile = profiles.first(where: {
                $0.uuid.caseInsensitiveCompare(uuid) == .orderedSame
            })
        else {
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
                    certificateFingerprint: entry.certificateFingerprint,
                    issuedCertificateDERBase64: entry.issuedCertificateDERBase64,
                    issuedChainDERBase64: entry.issuedChainDERBase64,
                    issuedKeychainTagBase64: entry.issuedKeychainTagBase64)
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
            anisetteServerURL: SettingsStore.snapshot.anisetteServerURL,
            savedAnisetteEndpoints: AnisetteServerCatalog.savedUserEndpoints())
    }

    /// Team IDs already present in imported signing artifacts are useful
    /// candidates, not proof of membership. The user still has to verify one
    /// against the selected native Apple session before it is persisted.
    var nativeAppleTeamCandidates: [String] {
        let candidates =
            identities.compactMap(\.teamIdentifier)
            + profiles.filter(\.signatureVerified).flatMap(\.teamIdentifiers)
        return Array(
            Set(
                candidates.compactMap {
                    try? AppleDeveloperTeamIdentifier($0).rawValue
                })
        ).sorted()
    }

    func nativeAppleTeamIdentifier(for session: AppleIDNativeSession) -> String? {
        nativeAppleTeamIdentifiers[session.grandSlamCredentials.accountIdentifier.adsid]
    }

    func nativeAppleSigningMaterialSummary(
        for session: AppleIDNativeSession
    ) -> (certificateLabels: [String], profileCount: Int) {
        guard let team = nativeAppleTeamIdentifier(for: session) else {
            return ([], 0)
        }
        let teamProfiles = profiles.filter {
            $0.isValid()
                && $0.matches(teamIdentifier: team)
        }
        let teamCertificates = identities.filter {
            $0.teamIdentifier?.caseInsensitiveCompare(team) == .orderedSame
        }
        let mappedCertificates = teamCertificates.filter { identity in
            teamProfiles.contains { profile in
                profile.developerCertificates.contains(identity.certificateDER)
            }
        }
        let mappedProfiles = teamProfiles.filter { profile in
            mappedCertificates.contains { identity in
                profile.developerCertificates.contains(identity.certificateDER)
            }
        }
        return (mappedCertificates.map(\.label).sorted(), mappedProfiles.count)
    }

    /// A team selection is committed only after both read-only portal inventory
    /// actions succeed for this exact native Apple session. No relay account
    /// token or unverified team-list response is involved.
    /// Reads the account-level team list from Apple's Developer Portal.
    /// Membership is reported as unknown when Apple omits membership evidence.
    @discardableResult
    func refreshNativeAppleTeams(for requestedSession: AppleIDNativeSession) async -> Bool {
        let accountID = requestedSession.grandSlamCredentials.accountIdentifier.adsid
        guard
            nativeAppleSessions.contains(where: {
                $0.grandSlamCredentials.accountIdentifier.adsid == accountID
            })
        else {
            nativeAppleTeamErrors[accountID] = "That Apple Account session is no longer available."
            return false
        }
        do {
            let teams = try await portalAction(session: requestedSession) { session, anisette in
                try await self.developerPortal.teams(
                    session: session,
                    anisette: anisette)
            }
            nativeAppleTeams[accountID] = teams

            // A team removed from Apple's latest account inventory must not
            // remain selected locally or continue authorizing portal actions.
            let accountIdentifier = requestedSession.grandSlamCredentials.accountIdentifier
            if let selectedTeam = try AppleIDSessionVault(vault: vault)
                .selectedTeamIdentifier(for: accountIdentifier),
                !teams.contains(where: {
                    $0.teamIdentifier.caseInsensitiveCompare(selectedTeam) == .orderedSame
                })
            {
                try AppleIDSessionVault(vault: vault).setSelectedTeamIdentifier(
                    nil, for: accountIdentifier)
                nativeAppleTeamIdentifiers[accountID] = nil
                nativeAppleTeamHasInventoryEvidence[accountID] = nil
                if activeNativeAppleAccountIdentifier == accountID {
                    portalAppIDs = []
                    portalDevices = []
                    portalCertificates = []
                    portalAppGroups = []
                    portalUsageUpdatedAt = nil
                    portalUsageError = "The previously selected Developer Program team is no longer available. Select a current team."
                }
                log.notice(
                    "apple-account.teams",
                    "Cleared a Developer Portal team selection that is absent from the refreshed account inventory.")
            }
            nativeAppleTeamErrors[accountID] = nil
            lastError = nil
            return true
        } catch let failure as AppleDeveloperPortalClient.Failure {
            log.capture(
                failure, category: "apple-account.teams",
                context: "Refresh Apple Developer teams")
            nativeAppleTeamErrors[accountID] = failure.errorDescription
            if failure == .sessionExpired { markAppleSessionExpired(requestedSession) }
            return false
        } catch {
            log.capture(
                error, category: "apple-account.teams",
                context: "Refresh Apple Developer teams")
            nativeAppleTeamErrors[accountID] = error.localizedDescription
            lastError = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func checkAndSelectNativeAppleTeam(
        _ rawTeamIdentifier: String,
        for requestedSession: AppleIDNativeSession
    ) async -> Bool {
        let accountIdentifier = requestedSession.grandSlamCredentials.accountIdentifier
        guard
            nativeAppleSessions.contains(where: {
                $0.grandSlamCredentials.accountIdentifier == accountIdentifier
            })
        else {
            nativeAppleTeamErrors[accountIdentifier.adsid] = "That Apple Account session is no longer available."
            return false
        }
        guard !isRefreshingPortalUsage else { return false }
        let team: AppleDeveloperTeamIdentifier
        do {
            team = try AppleDeveloperTeamIdentifier(rawTeamIdentifier)
        } catch {
            nativeAppleTeamErrors[accountIdentifier.adsid] = error.localizedDescription
            return false
        }

        isRefreshingPortalUsage = true
        defer { isRefreshingPortalUsage = false }
        do {
            let inventory = try await portalAction(session: requestedSession) { session, anisette in
                try await self.developerPortal.readTeamInventory(
                    teamIdentifier: team.rawValue,
                    session: session,
                    anisette: anisette)
            }
            try AppleIDSessionVault(vault: vault).setSelectedTeamIdentifier(
                inventory.teamIdentifier,
                for: accountIdentifier)
            nativeAppleTeamIdentifiers[accountIdentifier.adsid] = inventory.teamIdentifier
            nativeAppleTeamHasInventoryEvidence[accountIdentifier.adsid] = inventory.hasInventoryEvidence
            if activeNativeAppleAccountIdentifier == accountIdentifier.adsid {
                portalAppIDs = inventory.appIDs
                portalDevices = inventory.devices
                portalUsageUpdatedAt = Date()
            }
            nativeAppleTeamErrors[accountIdentifier.adsid] = nil
            lastError = nil
            return true
        } catch let failure as AppleDeveloperPortalClient.Failure {
            log.capture(
                failure, category: "apple-account.teams",
                context: "Select and verify Apple Developer team")
            nativeAppleTeamErrors[accountIdentifier.adsid] = failure.errorDescription
            if failure == .sessionExpired { markAppleSessionExpired(requestedSession) }
            return false
        } catch {
            log.capture(
                error, category: "apple-account.teams",
                context: "Select and verify Apple Developer team")
            nativeAppleTeamErrors[accountIdentifier.adsid] =
                (error as? LocalizedError)?.errorDescription
                ?? error.localizedDescription
            return false
        }
    }

    /// Reads the team's devices and App IDs from the Developer Portal with the
    /// signed-in Apple ID session.
    ///
    /// This is the call that makes the ten-slot budget a fact rather than an
    /// estimate: the portal lists the App IDs the team holds, and the App ID the
    /// signer will reuse is one of them.
    func refreshDeveloperPortalUsage(teamIdentifier: String) async {
        guard !isRefreshingPortalUsage else { return }
        let normalizedTeam = teamIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedTeam.isEmpty else {
            portalUsageError = "Choose a team before reading its App IDs."
            return
        }
        guard let session = nativeAppleSession else {
            portalUsageError = AppleDeveloperPortalClient.Failure.noSession.localizedDescription
            portalAppIDs = []
            portalDevices = []
            portalCertificates = []
            portalAppGroups = []
            portalUsageUpdatedAt = nil
            return
        }
        guard nativeAppleTeamIdentifier(for: session) == normalizedTeam else {
            portalUsageError = "Select and verify this Developer Program team for the active Apple Account before refreshing its inventory."
            portalAppIDs = []
            portalDevices = []
            portalCertificates = []
            portalAppGroups = []
            portalUsageUpdatedAt = nil
            log.notice(
                "apple-account.teams", "Rejected Developer Portal inventory refresh for a team not selected by the active Apple Account.")
            return
        }
        isRefreshingPortalUsage = true
        defer { isRefreshingPortalUsage = false }
        do {
            let (appIDs, devices, certificates, groups) = try await portalAction(session: session) { session, anisette in
                let appIDs = try await self.developerPortal.appIDs(
                    session: session, anisette: anisette, teamIdentifier: normalizedTeam)
                let devices = try await self.developerPortal.devices(
                    session: session, anisette: anisette, teamIdentifier: normalizedTeam)
                let certificates = try await self.developerPortal.developmentCertificates(
                    session: session, anisette: anisette, teamIdentifier: normalizedTeam)
                let groups = try await self.developerPortal.appGroups(
                    session: session, anisette: anisette, teamIdentifier: normalizedTeam)
                return (appIDs, devices, certificates, groups)
            }
            portalAppIDs = appIDs
            portalDevices = devices
            portalCertificates = certificates
            portalAppGroups = groups
            portalUsageUpdatedAt = Date()
            portalUsageError = nil
            expiredAppleAccountEmail = nil
            log.info(
                "signing",
                "portal usage: \(appIDs.count) App IDs, \(devices.count) devices")
        } catch let failure as AppleDeveloperPortalClient.Failure {
            portalUsageError = failure.errorDescription
            if failure == .sessionExpired { markAppleSessionExpired(session) }
        } catch {
            portalUsageError =
                (error as? LocalizedError)?.errorDescription
                ?? error.localizedDescription
        }
    }

    /// Persists a separate App Store Connect distribution CSR. Its ambiguous
    /// submission state is isolated from the native development-certificate flow.
    private func savePendingDistributionCertificateRequest(
        _ request: CertificateIssuer.PendingRequest
    ) throws {
        guard !request.csrDER.isEmpty, request.csrDER.count <= 64 * 1_024,
            !request.keychainApplicationTag.isEmpty,
            request.keychainApplicationTag.count <= 256,
            !request.teamIdentifier.isEmpty,
            request.portalRequestID.map({ !$0.isEmpty && $0.count <= 256 }) ?? true,
            request.portalRequestID == nil || request.submissionAttempted
        else { throw VaultError.unexpectedData }
        let record = StoredPendingCertificateRequest(
            csrDERBase64: request.csrDER.base64EncodedString(),
            commonName: request.commonName,
            teamIdentifier: request.teamIdentifier,
            keychainApplicationTagBase64: request.keychainApplicationTag.base64EncodedString(),
            portalRequestID: request.portalRequestID,
            submissionAttempted: request.submissionAttempted)
        let data = try JSONEncoder().encode(record)
        guard data.count <= 128 * 1_024,
            let text = String(data: data, encoding: .utf8)
        else { throw VaultError.unexpectedData }
        try vault.store(string: text, forKey: Self.pendingDistributionCertificateRequestKey)
        pendingDistributionCertificateRequest = request
    }

    private func clearPendingDistributionCertificateRequest(discardPrivateKey: Bool = false) {
        if discardPrivateKey, let request = pendingDistributionCertificateRequest {
            do {
                try KeychainPrivateKeyStore.deleteGeneratedKey(
                    applicationTag: request.keychainApplicationTag)
            } catch {
                lastError = "Could not remove the abandoned distribution CSR key: " + error.localizedDescription
                return
            }
        }
        do {
            try vault.delete(forKey: Self.pendingDistributionCertificateRequestKey)
            pendingDistributionCertificateRequest = nil
        } catch VaultError.notFound {
            pendingDistributionCertificateRequest = nil
        } catch {
            lastError = "Could not clear the pending distribution CSR: " + error.localizedDescription
        }
    }

    private static let pendingDistributionCertificateRequestKey =
        "appstoreconnect-distribution-certificate-pending-request"

    /// Issues an iOS Distribution certificate with the saved App Store Connect
    /// Team API key. The CSR and Keychain key are persisted before the POST;
    /// retries after an ambiguous result only inspect Apple's inventory.
    @discardableResult
    func issueDistributionCertificateWithAppStoreConnect() async -> Bool {
        guard !isIssuingDistributionCertificate else { return false }
        guard let session = nativeAppleSession,
            let team = nativeAppleTeamIdentifier(for: session)
        else {
            lastError =
                "Sign in with an Apple Account and select a verified Developer Program team before issuing a distribution certificate."
            return false
        }
        isIssuingDistributionCertificate = true
        defer { isIssuingDistributionCertificate = false }
        do {
            let key = try AppStoreConnectAPIKeyVault(vault: vault).load()
            let api = AppStoreConnectAPI(apiKey: key)
            var request: CertificateIssuer.PendingRequest
            if let pendingDistributionCertificateRequest {
                guard pendingDistributionCertificateRequest.teamIdentifier == team else {
                    throw StoreError.preconditionFailed(
                        "A distribution certificate request for another team is pending. Resolve or discard it before switching teams.")
                }
                request = pendingDistributionCertificateRequest
            } else {
                request = try CertificateIssuer.makeRequest(
                    commonName: "Apple Distribution",
                    teamIdentifier: team)
                do {
                    try savePendingDistributionCertificateRequest(request)
                } catch {
                    try? KeychainPrivateKeyStore.deleteGeneratedKey(
                        applicationTag: request.keychainApplicationTag)
                    throw error
                }
            }

            if !request.submissionAttempted {
                request = request.withPortalSubmission(requestID: nil, attempted: true)
                try savePendingDistributionCertificateRequest(request)
                let created = try await api.createCertificate(
                    certificateType: .distribution,
                    csrDER: request.csrDER)
                if let der = created.certificateContent, !der.isEmpty {
                    let issued = CertificateIssuer.IssuedCertificate(certificateDER: der)
                    guard importIssuedCertificate(request: request, issuedCertificate: issued) else {
                        throw StoreError.preconditionFailed(
                            lastError ?? "The distribution certificate did not match its Keychain key.")
                    }
                    clearPendingDistributionCertificateRequest()
                    return true
                }
            }

            let modernInventory = try await api.certificates(certificateType: .distribution)
            let legacyInventory = try await api.certificates(certificateType: .iOSDistribution)
            for certificate in modernInventory + legacyInventory {
                guard let der = certificate.certificateContent, !der.isEmpty else { continue }
                let issued = CertificateIssuer.IssuedCertificate(certificateDER: der)
                if importIssuedCertificate(request: request, issuedCertificate: issued) {
                    clearPendingDistributionCertificateRequest()
                    log.info("signing", "imported App Store Connect distribution certificate")
                    return true
                }
            }
            throw StoreError.preconditionFailed(
                "Apple has not returned a distribution certificate matching the saved CSR key yet. KagiStore will inspect inventory again and will not submit a duplicate request."
            )
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    /// Explicitly abandons a pending App Store Connect CSR and its device-only key.
    func discardPendingDistributionCertificateRequest() {
        clearPendingDistributionCertificateRequest(discardPrivateKey: true)
    }

    /// Matches the source session policy: keep using Apple's persisted
    /// Developer Portal token, but require a fresh interactive sign-in ten
    /// minutes before its stated expiry. Tokens with no stated expiry are tried
    /// until Apple explicitly refuses them.
    private static let nativePortalTokenExpiryMargin: TimeInterval = 10 * 60

    private func portalAction<T: Sendable>(
        session: AppleIDNativeSession,
        _ operation: @escaping @MainActor @Sendable (AppleIDNativeSession, AnisetteHeaderBundle) async throws -> T
    ) async throws -> T {
        let accountID = session.grandSlamCredentials.accountIdentifier.adsid
        guard isNativeAppleSessionAvailable(accountID) else {
            throw AppleIDServiceError.sessionInvalidated
        }
        guard
            !session.portalCredentials.isExpired(
                at: .now, margin: Self.nativePortalTokenExpiryMargin)
        else {
            markAppleSessionExpired(session)
            throw AppleDeveloperPortalClient.Failure.sessionExpired
        }

        let requestID = UUID()
        let requestTask = Task { @MainActor in
            try await self.runPortalAction(session: session, operation)
        }
        activeNativePortalCancellations[accountID, default: [:]][requestID] = {
            requestTask.cancel()
        }
        defer {
            activeNativePortalCancellations[accountID]?[requestID] = nil
            if activeNativePortalCancellations[accountID]?.isEmpty == true {
                activeNativePortalCancellations[accountID] = nil
            }
        }

        do {
            let result = try await withTaskCancellationHandler {
                try await requestTask.value
            } onCancel: {
                requestTask.cancel()
            }
            try Task.checkCancellation()
            guard isNativeAppleSessionAvailable(accountID) else {
                throw AppleIDServiceError.sessionInvalidated
            }
            serviceBusyUntil = nil
            return result
        } catch let failure as AppleDeveloperPortalClient.Failure {
            if case .serviceBusy(let until) = failure {
                serviceBusyUntil = until
                lastError = failure.errorDescription
            }
            throw failure
        }
    }

    private func isNativeAppleSessionAvailable(_ accountID: String) -> Bool {
        !revokingNativeAppleAccountIDs.contains(accountID)
            && nativeAppleSessions.contains {
                $0.grandSlamCredentials.accountIdentifier.adsid == accountID
            }
    }

    private func runPortalAction<T: Sendable>(
        session: AppleIDNativeSession,
        _ operation: @escaping @MainActor @Sendable (AppleIDNativeSession, AnisetteHeaderBundle) async throws -> T
    ) async throws -> T {
        let accountID = session.grandSlamCredentials.accountIdentifier.adsid
        try Task.checkCancellation()
        guard isNativeAppleSessionAvailable(accountID) else {
            throw AppleIDServiceError.sessionInvalidated
        }
        let anisette = try await currentAnisetteBundle(serverURL: session.anisetteServerURL)
        try Task.checkCancellation()
        guard isNativeAppleSessionAvailable(accountID) else {
            throw AppleIDServiceError.sessionInvalidated
        }
        do {
            let result = try await operation(session, anisette)
            try Task.checkCancellation()
            guard isNativeAppleSessionAvailable(accountID) else {
                throw AppleIDServiceError.sessionInvalidated
            }
            return result
        } catch let failure as AppleDeveloperPortalClient.Failure where failure == .sessionExpired {
            // Do not regenerate Anisette or spend another sign-in code behind
            // the user's back. The saved portal token has been refused; the
            // account UI can now request an explicit interactive sign-in.
            markAppleSessionExpired(session)
            throw failure
        }
    }

    /// Records that this Apple ID has to be signed in again, keeping the email so
    /// the sign-in sheet opens on the right account.
    private func markAppleSessionExpired(_ session: AppleIDNativeSession) {
        expiredAppleAccountEmail = session.email
        portalUsageError = AppleDeveloperPortalClient.Failure.sessionExpiredMessage
        log.notice("signing", "Apple ID session expired; a new sign-in is required")
    }

    /// Registers an App ID explicitly for the currently active native Apple
    /// account and selected team. The portal inventory is refreshed after the
    /// write so the UI shows Apple's authoritative result rather than a local
    /// optimistic count.
    @discardableResult
    func registerPortalAppID(
        bundleIdentifier: String,
        displayName: String,
        teamIdentifier: String
    ) async -> Bool {
        guard !isRefreshingPortalUsage else { return false }
        guard let session = nativeAppleSession else {
            portalUsageError = AppleDeveloperPortalClient.Failure.noSession.localizedDescription
            return false
        }
        guard nativeAppleTeamIdentifier(for: session) == teamIdentifier else {
            portalUsageError = "Select this Developer Program team for the active Apple Account before registering an App ID."
            return false
        }
        isRefreshingPortalUsage = true
        defer { isRefreshingPortalUsage = false }
        do {
            _ = try await portalAction(session: session) { session, anisette in
                try await self.developerPortal.registerAppID(
                    identifier: bundleIdentifier,
                    name: displayName,
                    session: session,
                    anisette: anisette,
                    teamIdentifier: teamIdentifier)
            }
            let appIDs = try await portalAction(session: session) { session, anisette in
                try await self.developerPortal.appIDs(
                    session: session,
                    anisette: anisette,
                    teamIdentifier: teamIdentifier)
            }
            portalAppIDs = appIDs
            portalUsageUpdatedAt = Date()
            portalUsageError = nil
            lastError = nil
            log.info("signing", "registered or reused App ID \(bundleIdentifier)")
            return true
        } catch let failure as AppleDeveloperPortalClient.Failure {
            portalUsageError = failure.errorDescription
            if failure == .sessionExpired { markAppleSessionExpired(session) }
            return false
        } catch {
            portalUsageError = error.localizedDescription
            return false
        }
    }

    /// Deletes a team App ID after the user confirms the destructive action.
    /// The portal inventory is refreshed before returning so the quota display
    /// reflects Apple's result rather than a local optimistic removal.
    @discardableResult
    func deletePortalAppID(
        _ appID: AppleDeveloperPortalClient.AppID,
        teamIdentifier: String
    ) async -> Bool {
        guard !isRefreshingPortalUsage else { return false }
        guard let session = nativeAppleSession else {
            portalUsageError = AppleDeveloperPortalClient.Failure.noSession.localizedDescription
            return false
        }
        guard nativeAppleTeamIdentifier(for: session) == teamIdentifier else {
            portalUsageError = "Select this Developer Program team for the active Apple Account before deleting an App ID."
            return false
        }
        guard
            portalAppIDs.contains(where: {
                $0.appIDID == appID.appIDID && $0.identifier == appID.identifier
            })
        else {
            portalUsageError = "That App ID is no longer in the latest portal inventory. Refresh and try again."
            return false
        }
        isRefreshingPortalUsage = true
        defer { isRefreshingPortalUsage = false }
        do {
            _ = try await portalAction(session: session) { session, anisette in
                try await self.developerPortal.deleteAppID(
                    appID: appID,
                    session: session,
                    anisette: anisette,
                    teamIdentifier: teamIdentifier)
            }
            let inventory = try await portalAction(session: session) { session, anisette in
                try await self.developerPortal.readTeamInventory(
                    teamIdentifier: teamIdentifier,
                    session: session,
                    anisette: anisette)
            }
            portalAppIDs = inventory.appIDs
            portalDevices = inventory.devices
            portalUsageUpdatedAt = Date()
            portalUsageError = nil
            lastError = nil
            log.notice("signing", "deleted App ID \(appID.identifier) from the developer portal")
            return true
        } catch let failure as AppleDeveloperPortalClient.Failure {
            portalUsageError = failure.errorDescription
            if failure == .sessionExpired { markAppleSessionExpired(session) }
            return false
        } catch {
            portalUsageError = error.localizedDescription
            return false
        }
    }

    /// Creates or reuses a team App Group, then refreshes Apple's inventory.
    @discardableResult
    func createPortalAppGroup(
        identifier: String, name: String, teamIdentifier: String
    ) async -> Bool {
        guard !isRefreshingPortalUsage else { return false }
        guard let session = nativeAppleSession else {
            portalUsageError = AppleDeveloperPortalClient.Failure.noSession.localizedDescription
            return false
        }
        guard nativeAppleTeamIdentifier(for: session) == teamIdentifier else {
            portalUsageError = "Select this Developer Program team before managing App Groups."
            return false
        }
        isRefreshingPortalUsage = true
        defer { isRefreshingPortalUsage = false }
        do {
            _ = try await portalAction(session: session) { session, anisette in
                try await self.developerPortal.createAppGroup(
                    identifier: identifier, name: name, session: session,
                    anisette: anisette, teamIdentifier: teamIdentifier)
            }
            portalAppGroups = try await portalAction(session: session) { session, anisette in
                try await self.developerPortal.appGroups(
                    session: session, anisette: anisette, teamIdentifier: teamIdentifier)
            }
            portalUsageUpdatedAt = Date()
            portalUsageError = nil
            lastError = nil
            return true
        } catch let failure as AppleDeveloperPortalClient.Failure {
            portalUsageError = failure.errorDescription
            if failure == .sessionExpired { markAppleSessionExpired(session) }
            return false
        } catch {
            portalUsageError = error.localizedDescription
            return false
        }
    }

    /// Renames an App Group and refreshes the remote list.
    @discardableResult
    func renamePortalAppGroup(
        _ group: AppleDeveloperPortalClient.AppGroup,
        name: String, teamIdentifier: String
    ) async -> Bool {
        guard !isRefreshingPortalUsage, let session = nativeAppleSession,
            nativeAppleTeamIdentifier(for: session) == teamIdentifier,
            portalAppGroups.contains(where: { $0.applicationGroup == group.applicationGroup })
        else { return false }
        isRefreshingPortalUsage = true
        defer { isRefreshingPortalUsage = false }
        do {
            try await portalAction(session: session) { session, anisette in
                try await self.developerPortal.renameAppGroup(
                    group, name: name, session: session,
                    anisette: anisette, teamIdentifier: teamIdentifier)
            }
            portalAppGroups = try await portalAction(session: session) { session, anisette in
                try await self.developerPortal.appGroups(
                    session: session, anisette: anisette, teamIdentifier: teamIdentifier)
            }
            portalUsageUpdatedAt = Date()
            portalUsageError = nil
            return true
        } catch let failure as AppleDeveloperPortalClient.Failure {
            portalUsageError = failure.errorDescription
            if failure == .sessionExpired { markAppleSessionExpired(session) }
            return false
        } catch {
            portalUsageError = error.localizedDescription
            return false
        }
    }

    /// Deletes a team App Group after the UI's destructive confirmation.
    @discardableResult
    func deletePortalAppGroup(
        _ group: AppleDeveloperPortalClient.AppGroup,
        teamIdentifier: String
    ) async -> Bool {
        guard !isRefreshingPortalUsage else { return false }
        guard let session = nativeAppleSession else {
            portalUsageError = AppleDeveloperPortalClient.Failure.noSession.localizedDescription
            return false
        }
        guard nativeAppleTeamIdentifier(for: session) == teamIdentifier,
            portalAppGroups.contains(where: { $0.applicationGroup == group.applicationGroup })
        else {
            portalUsageError = "That App Group is no longer in the selected team's inventory."
            return false
        }
        isRefreshingPortalUsage = true
        defer { isRefreshingPortalUsage = false }
        do {
            try await portalAction(session: session) { session, anisette in
                try await self.developerPortal.deleteAppGroup(
                    group, session: session, anisette: anisette,
                    teamIdentifier: teamIdentifier)
            }
            portalAppGroups = try await portalAction(session: session) { session, anisette in
                try await self.developerPortal.appGroups(
                    session: session, anisette: anisette, teamIdentifier: teamIdentifier)
            }
            portalUsageUpdatedAt = Date()
            portalUsageError = nil
            return true
        } catch let failure as AppleDeveloperPortalClient.Failure {
            portalUsageError = failure.errorDescription
            if failure == .sessionExpired { markAppleSessionExpired(session) }
            return false
        } catch {
            portalUsageError = error.localizedDescription
            return false
        }
    }

    /// Reads the current App Group grants from Apple's verified team profile.
    func portalAppGroupAssignments(
        for appID: AppleDeveloperPortalClient.AppID,
        teamIdentifier: String
    ) async -> [String]? {
        guard let session = nativeAppleSession else {
            portalUsageError = AppleDeveloperPortalClient.Failure.noSession.localizedDescription
            return nil
        }
        guard nativeAppleTeamIdentifier(for: session) == teamIdentifier,
            portalAppIDs.contains(where: { $0.appIDID == appID.appIDID })
        else {
            portalUsageError = "Refresh and select the App ID's Developer Program team before editing its App Groups."
            return nil
        }
        do {
            let groups = try await portalAction(session: session) { session, anisette in
                try await self.developerPortal.appGroupIdentifiers(
                    appID: appID,
                    session: session,
                    anisette: anisette,
                    teamIdentifier: teamIdentifier)
            }
            portalUsageError = nil
            return groups
        } catch let failure as AppleDeveloperPortalClient.Failure {
            portalUsageError = failure.errorDescription
            if failure == .sessionExpired { markAppleSessionExpired(session) }
            return nil
        } catch {
            portalUsageError = error.localizedDescription
            return nil
        }
    }

    /// Assigns an explicit set of team groups to a registered App ID.
    @discardableResult
    func assignPortalAppGroups(
        _ groups: [AppleDeveloperPortalClient.AppGroup],
        to appID: AppleDeveloperPortalClient.AppID,
        teamIdentifier: String
    ) async -> Bool {
        guard !isRefreshingPortalUsage else { return false }
        guard let session = nativeAppleSession else {
            portalUsageError = AppleDeveloperPortalClient.Failure.noSession.localizedDescription
            return false
        }
        guard nativeAppleTeamIdentifier(for: session) == teamIdentifier else {
            portalUsageError = "Select this Developer Program team before assigning App Groups."
            return false
        }
        isRefreshingPortalUsage = true
        defer { isRefreshingPortalUsage = false }
        do {
            try await portalAction(session: session) { session, anisette in
                try await self.developerPortal.assignAppGroups(
                    groups, to: appID, session: session, anisette: anisette,
                    teamIdentifier: teamIdentifier)
            }
            let refreshedProfile = try await portalAction(session: session) { session, anisette in
                try await ProfileProvisioner.request(
                    .init(
                        bundleIdentifier: appID.identifier,
                        displayName: appID.name,
                        deviceUDIDs: [],
                        wildcard: false),
                    session: session,
                    anisette: anisette,
                    teamIdentifier: teamIdentifier,
                    portal: self.developerPortal)
            }
            importProfile(data: refreshedProfile.rawData)
            guard profiles.contains(where: { $0.uuid == refreshedProfile.uuid }) else {
                throw StoreError.preconditionFailed(
                    "App Group assignments were saved, but the refreshed provisioning profile could not be persisted.")
            }
            portalUsageError = nil
            lastError = nil
            log.info("signing", "updated App Group assignments and refreshed profile for \(appID.identifier)")
            return true
        } catch let failure as AppleDeveloperPortalClient.Failure {
            portalUsageError = failure.errorDescription
            if failure == .sessionExpired { markAppleSessionExpired(session) }
            return false
        } catch {
            portalUsageError = error.localizedDescription
            return false
        }
    }

    /// Registers a device for a specific saved native Apple session and
    /// selected team. Existing UDIDs are treated as an idempotent success;
    /// Apple's inventory is refreshed after the operation.
    @discardableResult
    func registerPortalDevice(
        udid: String,
        name: String,
        teamIdentifier: String,
        for requestedSession: AppleIDNativeSession
    ) async -> Bool {
        guard !isRefreshingPortalUsage else { return false }
        let accountIdentifier = requestedSession.grandSlamCredentials.accountIdentifier
        guard
            nativeAppleSessions.contains(where: {
                $0.grandSlamCredentials.accountIdentifier == accountIdentifier
            })
        else {
            nativeAppleTeamErrors[accountIdentifier.adsid] = "That Apple Account session is no longer available."
            return false
        }
        guard nativeAppleTeamIdentifier(for: requestedSession) == teamIdentifier else {
            nativeAppleTeamErrors[accountIdentifier.adsid] = "Select and verify this Developer Program team before registering a device."
            return false
        }
        isRefreshingPortalUsage = true
        defer { isRefreshingPortalUsage = false }
        do {
            let didRegister = try await portalAction(session: requestedSession) { session, anisette in
                try await self.developerPortal.registerDevice(
                    udid: udid,
                    name: name,
                    session: session,
                    anisette: anisette,
                    teamIdentifier: teamIdentifier)
            }
            let inventory = try await portalAction(session: requestedSession) { session, anisette in
                try await self.developerPortal.readTeamInventory(
                    teamIdentifier: teamIdentifier,
                    session: session,
                    anisette: anisette)
            }
            if activeNativeAppleAccountIdentifier == accountIdentifier.adsid {
                portalAppIDs = inventory.appIDs
                portalDevices = inventory.devices
                portalUsageUpdatedAt = Date()
                portalUsageError = nil
            }
            nativeAppleTeamHasInventoryEvidence[accountIdentifier.adsid] = inventory.hasInventoryEvidence
            nativeAppleTeamErrors[accountIdentifier.adsid] = nil
            lastError = nil
            log.info(
                "signing",
                didRegister
                    ? "registered device in the Apple Developer Portal"
                    : "device was already registered in the Apple Developer Portal")
            return true
        } catch let failure as AppleDeveloperPortalClient.Failure {
            log.capture(
                failure, category: "apple-account.devices",
                context: "Register Apple Developer device")
            nativeAppleTeamErrors[accountIdentifier.adsid] = failure.errorDescription
            if failure == .sessionExpired { markAppleSessionExpired(requestedSession) }
            return false
        } catch {
            log.capture(
                error, category: "apple-account.devices",
                context: "Register Apple Developer device")
            nativeAppleTeamErrors[accountIdentifier.adsid] = error.localizedDescription
            return false
        }
    }

    /// Revokes one certificate the signed-in Apple ID issued.
    ///
    /// Subject to the same session handling as every other portal call: one
    /// retry with a regenerated machine identity, then the re-auth prompt.
    func revokePortalCertificate(
        certificateID: String? = nil,
        serialNumber: String? = nil,
        teamIdentifier: String
    ) async -> Bool {
        guard !isRefreshingPortalUsage else { return false }
        guard let session = nativeAppleSession else {
            lastError = AppleDeveloperPortalClient.Failure.noSession.localizedDescription
            return false
        }
        isRefreshingPortalUsage = true
        defer { isRefreshingPortalUsage = false }
        do {
            let revoked = try await portalAction(session: session) { session, anisette in
                try await self.developerPortal.revokeCertificate(
                    certificateID: certificateID,
                    serialNumber: serialNumber,
                    session: session,
                    anisette: anisette,
                    teamIdentifier: teamIdentifier)
            }
            if revoked {
                do {
                    portalCertificates = try await portalAction(session: session) { session, anisette in
                        try await self.developerPortal.developmentCertificates(
                            session: session,
                            anisette: anisette,
                            teamIdentifier: teamIdentifier)
                    }
                    portalUsageUpdatedAt = Date()
                    portalUsageError = nil
                } catch {
                    portalUsageError =
                        "Certificate was revoked, but the portal inventory could not be refreshed: \(error.localizedDescription)"
                }
                log.notice(
                    "signing",
                    "revoked certificate \(serialNumber ?? certificateID ?? "unknown") on the developer portal")
            }
            return revoked
        } catch let failure as AppleDeveloperPortalClient.Failure {
            log.capture(
                failure, category: "apple-account.certificates",
                context: "Revoke Apple development certificate")
            lastError = failure.errorDescription
            if failure == .sessionExpired { markAppleSessionExpired(session) }
            return false
        } catch {
            log.capture(
                error, category: "apple-account.certificates",
                context: "Revoke Apple development certificate")
            lastError = error.localizedDescription
            return false
        }
    }

    /// Downloads a team-scoped development profile using the native Apple
    /// session and the same Anisette identity used for every portal request.
    /// The profile is verified before it is persisted through the existing
    /// import path; an unverified or mismatched response never enters the store.
    @discardableResult
    func provisionDevelopmentProfile(
        bundleIdentifier: String,
        displayName: String,
        teamIdentifier: String
    ) async -> Bool {
        guard !isRefreshingPortalUsage else { return false }
        guard let session = nativeAppleSession else {
            lastError = AppleDeveloperPortalClient.Failure.noSession.localizedDescription
            return false
        }
        guard nativeAppleTeamIdentifier(for: session) == teamIdentifier else {
            lastError = "Select and verify this Developer Program team for the active Apple Account before requesting a profile."
            return false
        }
        isRefreshingPortalUsage = true
        defer { isRefreshingPortalUsage = false }
        do {
            let profile = try await portalAction(session: session) { session, anisette in
                try await ProfileProvisioner.request(
                    .init(
                        bundleIdentifier: bundleIdentifier,
                        displayName: displayName,
                        deviceUDIDs: [],
                        wildcard: false),
                    session: session,
                    anisette: anisette,
                    teamIdentifier: teamIdentifier,
                    portal: self.developerPortal)
            }
            guard profile.isValid(),
                profile.signatureVerified,
                profile.matches(teamIdentifier: teamIdentifier),
                profile.covers(bundleIdentifier: bundleIdentifier)
            else {
                throw StoreError.profileUnavailable(
                    "Apple returned a profile that is expired, unverified, or does not cover the requested app and selected team.")
            }
            importProfile(data: profile.rawData)
            guard profiles.contains(where: { $0.uuid == profile.uuid }) else {
                if lastError == nil {
                    lastError = "Apple returned a profile, but KagiStore could not persist it."
                }
                return false
            }
            lastError = nil
            log.info("signing", "provisioned development profile for \(bundleIdentifier)")
            return true
        } catch let failure as AppleDeveloperPortalClient.Failure {
            log.capture(
                failure, category: "apple-account.profile",
                context: "Provision development profile")
            lastError = failure.errorDescription
            if failure == .sessionExpired { markAppleSessionExpired(session) }
            return false
        } catch {
            log.capture(
                error, category: "apple-account.profile",
                context: "Provision development profile")
            lastError = error.localizedDescription
            return false
        }
    }

    /// Requests a fresh Apple-issued development profile for profile-only
    /// refresh. The caller must compare the returned grant with the installed
    /// profile before installing it on a device.
    func requestProfileForRefresh(
        bundleIdentifier: String,
        displayName: String,
        teamIdentifier: String,
        deviceUDID: String
    ) async -> ProvisioningProfile? {
        guard !isRefreshingPortalUsage else {
            lastError = "Another Developer Portal operation is already running."
            return nil
        }
        guard let session = nativeAppleSession else {
            lastError = AppleDeveloperPortalClient.Failure.noSession.localizedDescription
            return nil
        }
        guard nativeAppleTeamIdentifier(for: session) == teamIdentifier else {
            lastError = "Select and verify this Developer Portal team before refreshing the profile."
            return nil
        }
        isRefreshingPortalUsage = true
        defer { isRefreshingPortalUsage = false }
        do {
            let profile = try await portalAction(session: session) { session, anisette in
                try await ProfileProvisioner.request(
                    .init(
                        bundleIdentifier: bundleIdentifier,
                        displayName: displayName,
                        deviceUDIDs: [],
                        wildcard: false),
                    session: session,
                    anisette: anisette,
                    teamIdentifier: teamIdentifier,
                    portal: self.developerPortal)
            }
            guard profile.isValid(), profile.signatureVerified,
                profile.matches(teamIdentifier: teamIdentifier),
                profile.covers(bundleIdentifier: bundleIdentifier),
                profile.isEligible(forDeviceUDID: deviceUDID)
            else {
                throw StoreError.profileUnavailable(
                    "Apple returned a profile that is expired, unverified, or does not cover the requested app, team and device.")
            }
            lastError = nil
            return profile
        } catch let failure as AppleDeveloperPortalClient.Failure {
            lastError = failure.errorDescription
            if failure == .sessionExpired { markAppleSessionExpired(session) }
            return nil
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    func signIn(email: String, password: String, code: String?) async {
        // Queue instead of dropping a second request. This gate spans the
        // entire authentication/2FA operation, not just the initial SRP call.
        await appleIDSignInFIFO.acquire()
        defer { appleIDSignInFIFO.release() }
        guard !Task.isCancelled else { return }
        isAuthenticatingAppleAccount = true
        defer { isAuthenticatingAppleAccount = false }
        verificationCodeRequired = false
        guard nativeAppleReadiness.isReady else {
            lastError =
                nativeAppleReadiness.userMessage
                ?? "Native Apple Account authorization is unavailable."
            return
        }
        do {
            let anisette = try await currentAnisetteBundle()
            try Task.checkCancellation()
            let result: NativeAppleAccountAuthorization
            if let pendingNativeChallenge {
                let requestedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard requestedEmail == pendingNativeChallenge.email else {
                    lastError =
                        "A verification challenge is already active for another Apple Account. Complete or cancel that sign-in first."
                    return
                }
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
                result = try await beginNativeAppleSignIn(
                    email: email,
                    password: password,
                    serviceURL: serviceURL,
                    initialAnisette: anisette)
            }
            try Task.checkCancellation()
            switch result {
            case .verificationRequired(let challenge):
                pendingNativeChallenge = challenge
                nativeVerificationDelivery = challenge.delivery
                nativeTrustedPhoneNumbers = challenge.trustedPhoneNumbers
                nativeSelectedPhoneNumberID = challenge.selectedPhoneNumberID
                verificationCodeRequired = true
                lastError = "Apple sent a verification code. Enter it to continue."
            case .authorized(let session):
                pendingNativeChallenge = nil
                nativeVerificationDelivery = nil
                nativeTrustedPhoneNumbers = []
                nativeSelectedPhoneNumberID = nil
                let identifier = session.grandSlamCredentials.accountIdentifier
                revokingNativeAppleAccountIDs.remove(identifier.adsid)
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
                expiredAppleAccountEmail = nil
            }
        } catch {
            log.capture(
                error, category: "apple-account.authentication",
                context: "Sign in or verify Apple Account")
            lastError = error.localizedDescription
            if let serviceError = error as? AppleIDServiceError {
                switch serviceError {
                case .verificationCompleted, .verificationChallengeExpired:
                    // An accepted or expired challenge cannot be submitted again.
                    // Return the user to password sign-in instead of leaving a dead
                    // verification screen with no usable challenge behind it.
                    pendingNativeChallenge = nil
                    nativeVerificationDelivery = nil
                    nativeTrustedPhoneNumbers = []
                    nativeSelectedPhoneNumberID = nil
                    verificationCodeRequired = false
                default:
                    if pendingNativeChallenge != nil {
                        verificationCodeRequired = true
                    }
                }
            } else if pendingNativeChallenge != nil {
                verificationCodeRequired = true
            }
        }
    }

    /// Retries only when Apple explicitly rejects the Anisette machine identity.
    /// Invalid credentials, locked accounts, rate limits and 2FA challenges are
    /// returned immediately and never cause another Apple authentication attempt.
    private func beginNativeAppleSignIn(
        email: String,
        password: String,
        serviceURL: URL,
        initialAnisette: AnisetteHeaderBundle
    ) async throws -> NativeAppleAccountAuthorization {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: AnisetteServerFailoverPolicy.maximumDuration)
        do {
            return try await withAnisetteFailoverDeadline(remaining: clock.now.duration(to: deadline)) {
                try await self.nativeAppleAuthorizer.beginSignIn(
                    email: email,
                    password: password,
                    serviceURL: serviceURL,
                    anisette: initialAnisette)
            }
        } catch let firstFailure as AppleIDAuthenticationError
            where firstFailure.shouldFailoverAnisetteServer
        {
            var lastFailure: any Error = firstFailure
            var attemptsUsed = 1
            if let endpoint = initialAnisette.serverURL {
                await AnisetteServerCircuitBreaker.shared.recordFailure(firstFailure, for: endpoint)
            }
            let initialEndpoint = initialAnisette.serverURL.flatMap {
                AnisetteServerCatalog.canonicalServerURL($0.absoluteString)?.absoluteString
            }

            // A direct machine-identity rejection is different from a generic
            // endpoint/header rejection. Clear only this endpoint's ADI record,
            // provision one fresh identity, and spend one slot from the same
            // six-attempt/75-second budget before moving to another provider.
            if firstFailure.grandSlamCode == String(AnisetteIdentityRotation.identityRejectedCode),
                let endpoint = initialAnisette.serverURL
            {
                let remaining = clock.now.duration(to: deadline)
                guard remaining > .zero else {
                    throw AnisetteFailoverDeadlineExceeded()
                }
                do {
                    let regenerated = try await withAnisetteFailoverDeadline(remaining: remaining) {
                        try await self.currentAnisetteBundle(
                            serverURL: endpoint, regenerate: true)
                    }
                    try Task.checkCancellation()
                    attemptsUsed += 1
                    return try await withAnisetteFailoverDeadline(
                        remaining: clock.now.duration(to: deadline)
                    ) {
                        try await self.nativeAppleAuthorizer.beginSignIn(
                            email: email,
                            password: password,
                            serviceURL: serviceURL,
                            anisette: regenerated)
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch is AnisetteFailoverDeadlineExceeded {
                    throw AnisetteFailoverDeadlineExceeded()
                } catch let failure as AppleIDAuthenticationError
                    where failure.shouldFailoverAnisetteServer
                {
                    lastFailure = failure
                    await AnisetteServerCircuitBreaker.shared.recordFailure(failure, for: endpoint)
                } catch {
                    // A failed provisioning handshake is an endpoint failure too.
                    // It must not prevent trying the remaining bounded providers.
                    lastFailure = error
                    await AnisetteServerCircuitBreaker.shared.recordFailure(error, for: endpoint)
                }
            }

            guard clock.now < deadline else {
                throw AppleIDServiceError.unavailable(
                    "Anisette provider failover exceeded its 75-second sign-in budget.")
            }
            let discoveryRemaining = clock.now.duration(to: deadline)
            guard discoveryRemaining > .zero else {
                throw AnisetteFailoverDeadlineExceeded()
            }
            let alternatives = try await withAnisetteFailoverDeadline(remaining: discoveryRemaining) {
                await AnisetteGenerator().rankedServerCandidates(
                    forSelection: "auto",
                    additionalEndpoints: AnisetteServerCatalog.savedUserEndpoints())
            }
            var seenEndpoints = Set<String>()
            let alternateCandidates = alternatives.filter { endpoint in
                let key =
                    AnisetteServerCatalog.canonicalServerURL(endpoint.absoluteString)?.absoluteString
                    ?? endpoint.absoluteString
                guard key != initialEndpoint else { return false }
                return seenEndpoints.insert(key).inserted
            }
            let remainingAttempts = max(
                0, AnisetteServerFailoverPolicy.maximumIdentityAttempts - attemptsUsed)
            for endpoint in alternateCandidates.prefix(remainingAttempts) {
                try Task.checkCancellation()
                let remaining = clock.now.duration(to: deadline)
                guard remaining > .zero else {
                    throw AnisetteFailoverDeadlineExceeded()
                }
                do {
                    let alternateBundle = try await withAnisetteFailoverDeadline(remaining: remaining) {
                        try await self.currentAnisetteBundle(serverURL: endpoint)
                    }
                    try Task.checkCancellation()
                    let authRemaining = clock.now.duration(to: deadline)
                    guard authRemaining > .zero else {
                        throw AnisetteFailoverDeadlineExceeded()
                    }
                    return try await withAnisetteFailoverDeadline(remaining: authRemaining) {
                        try await self.nativeAppleAuthorizer.beginSignIn(
                            email: email,
                            password: password,
                            serviceURL: serviceURL,
                            anisette: alternateBundle)
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch is AnisetteFailoverDeadlineExceeded {
                    throw AnisetteFailoverDeadlineExceeded()
                } catch let failure as AppleIDAuthenticationError
                    where failure.shouldFailoverAnisetteServer
                {
                    lastFailure = failure
                    await AnisetteServerCircuitBreaker.shared.recordFailure(failure, for: endpoint)
                } catch {
                    // Endpoint provisioning errors are isolated to this candidate.
                    // Continue only within the existing attempt and time budgets.
                    lastFailure = error
                    await AnisetteServerCircuitBreaker.shared.recordFailure(error, for: endpoint)
                }
            }
            throw lastFailure
        }
    }

    private struct AnisetteFailoverDeadlineExceeded: LocalizedError, Sendable {
        var errorDescription: String? {
            "Anisette provider failover exceeded its 75-second sign-in budget."
        }
    }

    /// Cancels an alternate provider attempt when the shared sign-in failover
    /// budget expires. The underlying URLSession operations are cancellation-aware.
    private func withAnisetteFailoverDeadline<T: Sendable>(
        remaining: Duration,
        operation: @escaping @MainActor @Sendable () async throws -> T
    ) async throws -> T {
        guard remaining > .zero else { throw AnisetteFailoverDeadlineExceeded() }
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: remaining)
                throw AnisetteFailoverDeadlineExceeded()
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else {
                throw AnisetteFailoverDeadlineExceeded()
            }
            return result
        }
    }

    /// Requests another code using the same live Apple challenge.
    func resendNativeAppleVerification(
        delivery: AppleIDTwoFactorDelivery? = nil,
        phoneNumberID: Int? = nil
    ) async {
        guard let challenge = pendingNativeChallenge,
            !isResendingNativeAppleVerification
        else { return }
        isResendingNativeAppleVerification = true
        defer { isResendingNativeAppleVerification = false }
        do {
            let updatedChallenge = try await nativeAppleAuthorizer.resendVerification(
                for: challenge, delivery: delivery, phoneNumberID: phoneNumberID)
            pendingNativeChallenge = updatedChallenge
            nativeVerificationDelivery = updatedChallenge.delivery
            nativeTrustedPhoneNumbers = updatedChallenge.trustedPhoneNumbers
            nativeSelectedPhoneNumberID = updatedChallenge.selectedPhoneNumberID
            lastError = nil
        } catch {
            log.capture(
                error, category: "apple-account.two-factor",
                context: "Resend Apple verification code")
            lastError = error.localizedDescription
            if let serviceError = error as? AppleIDServiceError,
                serviceError == .verificationChallengeExpired
            {
                pendingNativeChallenge = nil
                nativeVerificationDelivery = nil
                nativeTrustedPhoneNumbers = []
                nativeSelectedPhoneNumberID = nil
                verificationCodeRequired = false
            }
        }
    }

    /// Cancels the active 2FA challenge and releases transient credentials.
    func cancelNativeAppleSignIn() async {
        if let challenge = pendingNativeChallenge {
            await nativeAppleAuthorizer.cancelVerification(for: challenge)
        }
        pendingNativeChallenge = nil
        nativeVerificationDelivery = nil
        nativeTrustedPhoneNumbers = []
        nativeSelectedPhoneNumberID = nil
        verificationCodeRequired = false
    }

    /// Selects a previously persisted native Apple session for account-scoped
    /// actions. This changes no signing identity or pinned certificate.
    func selectNativeAppleSession(_ session: AppleIDNativeSession) {
        let identifier = session.grandSlamCredentials.accountIdentifier
        guard
            nativeAppleSessions.contains(where: {
                $0.grandSlamCredentials.accountIdentifier == identifier
            })
        else {
            lastError = "That Apple Account session is no longer available."
            return
        }
        do {
            try AppleIDSessionVault(vault: vault).setActive(identifier)
            activeNativeAppleAccountIdentifier = identifier.adsid
            portalAppIDs = []
            portalDevices = []
            portalCertificates = []
            portalUsageUpdatedAt = nil
            portalUsageError = nil
            lastError = nil
        } catch {
            lastError = "The selected Apple Account could not be saved: \(error.localizedDescription)"
        }
    }

    func refreshNativeAppleSession(_ requestedSession: AppleIDNativeSession? = nil) async {
        guard let session = requestedSession ?? nativeAppleSession else { return }
        do {
            let anisette = try await currentAnisetteBundle(serverURL: session.anisetteServerURL)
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
        let identifier = session.grandSlamCredentials.accountIdentifier
        let accountID = identifier.adsid
        revokingNativeAppleAccountIDs.insert(accountID)
        let cancellations = activeNativePortalCancellations.removeValue(forKey: accountID) ?? [:]
        cancellations.values.forEach { $0() }
        do {
            try await nativeAppleAuthorizer.removeSessionLocally(session)
            nativeAppleSessions.removeAll {
                $0.grandSlamCredentials.accountIdentifier == identifier
            }
            nativeAppleTeamIdentifiers[identifier.adsid] = nil
            nativeAppleTeamHasInventoryEvidence[identifier.adsid] = nil
            nativeAppleTeamErrors[identifier.adsid] = nil
            activeNativeAppleAccountIdentifier =
                AppleIDSessionVault(vault: vault)
                .activeIdentifier()?.adsid
                ?? nativeAppleSessions.last?.grandSlamCredentials.accountIdentifier.adsid
            pendingNativeChallenge = nil
            nativeVerificationDelivery = nil
            nativeTrustedPhoneNumbers = []
            nativeSelectedPhoneNumberID = nil
            verificationCodeRequired = false
            lastError = nil
        } catch {
            revokingNativeAppleAccountIDs.remove(accountID)
            lastError = error.localizedDescription
        }
    }

    /// Generates the machine identity for the current request.
    ///
    /// `regenerate` drops the stored provisioning record first, which is the one
    /// silent renewal this app can perform: the Apple ID password is never
    /// stored, so a refused token can only be replaced by the user. A fresh
    /// identity is worth exactly one attempt because a stale record is the other
    /// way the portal answers `1100`.
    private func currentAnisetteBundle(
        serverURL requestedServerURL: URL? = nil,
        regenerate: Bool = false
    ) async throws -> AnisetteHeaderBundle {
        // A saved Apple session stays with the endpoint that created its ADI
        // identity. Only a new sign-in follows the user's current Auto/custom choice.
        let endpoint = requestedServerURL ?? SettingsStore.snapshot.anisetteServerURL
        if regenerate,
            let selected = endpoint,
            let validated = AnisetteServerURL.validatedServerURL(selected.absoluteString)
        {
            AnisetteRecordVault.clear(serverURL: validated, vault: vault)
        }
        let provider = ProvisionedAnisetteProvider(
            serverURL: endpoint,
            vault: vault)
        let bundle = try await provider.bundle()
        guard !bundle.clientInfo.isEmpty,
            !bundle.userAgent.isEmpty,
            bundle.serverURL != nil
        else {
            throw AppleIDServiceError.unavailable("The configured Anisette endpoint did not return a complete identity.")
        }
        return bundle
    }

    /// Signs the active account out, keeping any others signed in.
    func signOut() {
        guard let active = activeAccountID else { return }
        accounts.removeAll { $0.appleIDEmail == active }
        activeAccountID = accounts.last?.appleIDEmail
        // A pin that names a signed-out account would otherwise sit there
        // refusing to resolve; drop it with the session.
        var preference = accountPreference
        preference.forgetAccount(active)
        perAppAccountIDs = preference.perApp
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
            if perAppAccountIDs.isEmpty {
                try vault.delete(forKey: Self.perAppAccountKey)
            } else if let encoded = try? JSONEncoder().encode(perAppAccountIDs),
                let overrideText = String(data: encoded, encoding: .utf8)
            {
                try vault.store(string: overrideText, forKey: Self.perAppAccountKey)
            }
        } catch {
            log.notice("signing", "Session persisted with an error: \(error.localizedDescription)")
        }
    }

    private static let accountKey = "apple-account"
    private static let activeAccountKey = "apple-account-active"
    nonisolated private static let perAppAccountKey = "apple-account-per-app"

    // MARK: - Pipeline material

    /// Supplies identity + profile for a pipeline run.
    func signingMaterial(
        identityReference: String?,
        bundleHint: String?
    ) async throws -> InstallPipeline.SigningMaterial {
        let identity = try pickIdentity(identityReference, bundleHint: bundleHint)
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
    private func pickIdentity(
        _ reference: String?,
        bundleHint: String?
    ) throws -> PKCS12Identity {
        if let reference {
            // New requests pin the leaf-certificate fingerprint. Legacy
            // label references are accepted only when they resolve uniquely;
            // two Apple certificates can legitimately share a common name.
            let exact = identities.first(where: {
                $0.stableReference.caseInsensitiveCompare(reference) == .orderedSame
            })
            let labelMatches = identities.filter { $0.label == reference }
            guard let match = exact ?? (labelMatches.count == 1 ? labelMatches[0] : nil) else {
                let detail =
                    labelMatches.count > 1
                    ? "The saved signing request uses a certificate label shared by multiple identities. Re-select the certificate using its SHA-256 fingerprint."
                    : "The selected signing certificate is no longer stored. Choose an available identity explicitly."
                throw InstallFailure.identityUnavailable(detail)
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

        let usable = identities.filter { candidate in
            SigningIdentityAvailability.isUsable(
                SigningIdentityAvailability.snapshot(
                    for: candidate, isRevoked: isRevoked(candidate)))
        }
        if let withProfile = usable.first(where: {
            hasEligibleProfile(for: $0, covering: bundleHint)
        }) {
            return withProfile
        }
        guard let firstUsable = usable.first else {
            if identities.isEmpty {
                throw InstallFailure.identityUnavailable(
                    "Import a certificate in Certificates first.")
            }
            throw InstallFailure.identityUnavailable(
                "No usable signing identity remains — every stored "
                    + "certificate is expired or revoked.")
        }
        // Preserve the more specific profile-rejected error from
        // signingMaterial when identities exist but none has a matching profile.
        return firstUsable
    }

    /// A default identity is eligible only when at least one authenticated,
    /// current profile authorizes its exact certificate and team. A bundle
    /// hint narrows that relationship to the requested app or extension.
    private func hasEligibleProfile(
        for identity: PKCS12Identity,
        covering bundleIdentifier: String?
    ) -> Bool {
        profiles.contains { profile in
            profile.isValid()
                && profile.developerCertificates.contains(identity.certificateDER)
                && profile.matches(teamIdentifier: identity.teamIdentifier ?? "")
                && (bundleIdentifier.map { profile.covers(bundleIdentifier: $0) } ?? true)
        }
    }

    /// Revocation evidence for one stored identity.
    func isRevoked(_ identity: PKCS12Identity) -> Bool {
        revocation[identity.stableReference]?.state == .revoked
    }

    func revocationStatus(for identity: PKCS12Identity) -> RevocationStatus? {
        revocation[identity.stableReference]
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
        let usable = identities.filter { identity in
            SigningIdentityAvailability.isUsable(
                SigningIdentityAvailability.snapshot(
                    for: identity, isRevoked: isRevoked(identity)))
        }
        return usable.first(where: { hasEligibleProfile(for: $0, covering: nil) })
            ?? usable.first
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
