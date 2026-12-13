// Copyright (c) KagiStore. All rights reserved.

import CommonCrypto
import CryptoKit
import Foundation
import KagiFoundation
import KagiStoreArchives
import OpenSSL
import Security
import Storage

public typealias AppleIDAnisetteRecordHandler = @Sendable (AnisetteProvisioningRecord) async throws -> Void

/// Generated Anisette v3 headers and client metadata for Apple GrandSlam and Developer Portal requests.
public struct AnisetteHeaderBundle: Codable, Equatable, Sendable {
    public var clientInfo: String
    public var userAgent: String
    public var headers: [String: String]

    public init(clientInfo: String, userAgent: String, headers: [String: String]) {
        self.clientInfo = clientInfo
        self.userAgent = userAgent
        self.headers = headers
    }
}

/// Persisted Anisette v3 machine provisioning state (`identifier` + `adi_pb`).
public struct AnisetteProvisioningRecord: Codable, Equatable, Sendable {
    public var identifierBase64: String
    public var adiPBBase64: String?

    public init(identifierBase64: String, adiPBBase64: String? = nil) {
        self.identifierBase64 = identifierBase64
        self.adiPBBase64 = adiPBBase64
    }
}

/// Encrypted session credentials returned by Free Apple ID authentication.
public struct AppleIDDeveloperCredentials: Codable, Equatable, Sendable {
    public var summary: AppleIDAccountSummary
    public var adsid: String
    public var xcodeToken: String
    public var idmsToken: String
    public var p12Data: Data
    public var p12Password: String

    public init(
        summary: AppleIDAccountSummary,
        adsid: String,
        xcodeToken: String,
        idmsToken: String,
        p12Data: Data,
        p12Password: String
    ) {
        self.summary = summary
        self.adsid = adsid
        self.xcodeToken = xcodeToken
        self.idmsToken = idmsToken
        self.p12Data = p12Data
        self.p12Password = p12Password
    }
}

/// A signed artifact plus the Anisette machine state that must be persisted for the chosen server.
public struct AppleIDSigningResult: Sendable, Equatable {
    public let artifact: SignedArchiveArtifact
    public let anisetteRecord: AnisetteProvisioningRecord
    public let provisioningProfileData: Data
    public let profileBundleIdentifier: String

    public init(
        artifact: SignedArchiveArtifact,
        anisetteRecord: AnisetteProvisioningRecord,
        provisioningProfileData: Data,
        profileBundleIdentifier: String
    ) {
        self.artifact = artifact
        self.anisetteRecord = anisetteRecord
        self.provisioningProfileData = provisioningProfileData
        self.profileBundleIdentifier = profileBundleIdentifier
    }
}

/// Two-factor verification callback invoked when Apple challenges a Free Apple ID login.
public typealias AppleIDVerificationCodeProvider = @Sendable (_ sentViaSMS: Bool) async -> String?

struct RegisteredDeviceLookup: Sendable {
    let udid: String?
    let wasChecked: Bool
}

/// Free Apple ID sign-in: Anisette v3 headers, local RSA/EC keypair + PKCS#10 CSR,
/// device registration, App ID creation, and 7-day development profile signing.
public struct AppleIDIdentityPreparation: Sendable {
    public let credentials: AppleIDDeveloperCredentials
    public let anisetteRecord: AnisetteProvisioningRecord
    public let deviceUDID: String?
    public let deviceListChecked: Bool

    public init(
        credentials: AppleIDDeveloperCredentials,
        anisetteRecord: AnisetteProvisioningRecord,
        deviceUDID: String?,
        deviceListChecked: Bool
    ) {
        self.credentials = credentials
        self.anisetteRecord = anisetteRecord
        self.deviceUDID = deviceUDID
        self.deviceListChecked = deviceListChecked
    }
}

public struct AppleIDSigningService: SigningEngine.Service, Sendable {
    public static let defaultAnisetteURL: URL = {
        if let configured = (Bundle.main.object(forInfoDictionaryKey: "AnisetteServerURL") as? String)
            .flatMap({ URL(string: $0) }),
           configured.scheme?.lowercased() == "https",
           configured.host != nil {
            return configured
        }
        return AnisetteServerCatalog.defaultURL
    }()

    public static let maximumWeeklyAppIDs = 10

    /// User-Agent suffix the Developer Portal expects from the matching Anisette client.
    static let xcodeClientInfoVersion = "27.0 (27A5218g)"
    let certificateSigner: CertificateSigningService

    public init(certificateSigner: CertificateSigningService = CertificateSigningService()) {
        self.certificateSigner = certificateSigner
    }

    public func start() async throws {}

    // MARK: - 1. Anisette v3 Header Generation

    /// Generates Anisette v3 headers through the shared ``AnisetteGenerator`` (with v1 JSON fallback).
    ///
    /// Back-to-back requests for the same server and provisioning record share one recent snapshot
    /// (see ``AnisetteSnapshotCache``) unless `allowSnapshotReuse` is `false`, as it is for live probes.
    public func generateAnisetteHeaders(
        serverURL: URL = Self.defaultAnisetteURL,
        existingRecord: AnisetteProvisioningRecord? = nil,
        requestTimeout: TimeInterval = 30,
        allowSnapshotReuse: Bool = true
    ) async throws -> (bundle: AnisetteHeaderBundle, updatedRecord: AnisetteProvisioningRecord) {
        if allowSnapshotReuse,
           let cached = await AnisetteSnapshotCache.shared.recentSnapshot(
               for: serverURL,
               existingRecord: existingRecord
           ) {
            await recordAppleID(
                operation: "anisette-headers",
                stage: "snapshot-reused",
                severity: .trace,
                summary: "Reusing the current machine authentication snapshot.",
                state: ["host": serverURL.host ?? "unknown"]
            )
            return (cached.bundle, cached.record)
        }
        await recordAppleID(
            operation: "anisette-headers",
            stage: "request-started",
            severity: .trace,
            summary: "Requesting machine authentication headers.",
            state: ["host": serverURL.host ?? "unknown", "scheme": serverURL.scheme ?? "unknown"]
        )
        do {
            let output = try await AnisetteGenerator(requestTimeout: requestTimeout).headers(
                serverURL: serverURL,
                existingRecord: existingRecord
            )
            await AnisetteSnapshotCache.shared.store(
                (output.bundle, output.record),
                for: serverURL,
                existingRecord: existingRecord
            )
            await recordAppleID(
                operation: "anisette-headers",
                stage: "completed",
                severity: .info,
                summary: "Machine authentication headers were generated.",
                state: [
                    "host": serverURL.host ?? "unknown",
                    "protocol": output.record.adiPBBase64 == nil ? "v1" : "v3"
                ]
            )
            return (output.bundle, output.record)
        } catch {
            await recordAppleIDFailure("anisette-headers", stage: "request-failed", error: error)
            throw error
        }
    }

    /// Performs a live request through the configured server and verifies usable machine headers.
    public func checkAnisetteServer(
        serverURL: URL = Self.defaultAnisetteURL,
        existingRecord: AnisetteProvisioningRecord? = nil,
        requestTimeout: TimeInterval = 30
    ) async throws -> (health: AnisetteServerHealth, updatedRecord: AnisetteProvisioningRecord) {
        let output = try await generateAnisetteHeaders(
            serverURL: serverURL,
            existingRecord: existingRecord,
            requestTimeout: requestTimeout,
            allowSnapshotReuse: false
        )
        let hasHeaders = output.bundle.headers["X-Apple-I-MD"] != nil
            && output.bundle.headers["X-Apple-I-MD-M"] != nil
        guard hasHeaders else { throw AnisetteGenerator.GenerationError.machineHeadersMissing }
        let protocolVersion = output.updatedRecord.adiPBBase64 == nil ? "v1" : "v3"
        let health = AnisetteServerHealth(
            serverURL: serverURL,
            protocolVersion: protocolVersion,
            clientInfo: output.bundle.clientInfo,
            userAgent: output.bundle.userAgent,
            hasMachineHeaders: hasHeaders,
            isProvisioned: protocolVersion == "v1" || output.updatedRecord.adiPBBase64 != nil
        )
        return (health, output.updatedRecord)
    }

    // MARK: - 3. Free Apple ID Authentication & Provisioning

    // The portal session and replacement controls stay explicit at this authentication boundary.
    /// Authenticates a Free Apple ID via GrandSlam SRP-6a + Anisette v3, ensures a development
    /// certificate, and registers the current device UDID.
    public func authenticateAndPrepareIdentity(
        appleIDEmail: String,
        password: String,
        deviceUDID: String?,
        deviceName: String = "iPhone",
        currentDeviceModel: String? = nil,
        anisetteServerURL: URL = Self.defaultAnisetteURL,
        existingAnisetteRecord: AnisetteProvisioningRecord? = nil,
        requestTimeout: TimeInterval = 30,
        automaticallyReplaceDevelopmentCertificate automaticallyReplace: Bool = true,
        locallyHeldCertificateSerialNumbers: Set<String> = [],
        progressHandler: AppleIDSignInProgressHandler? = nil,
        anisetteRecordHandler: AppleIDAnisetteRecordHandler? = nil,
        verificationCodeProvider: @escaping AppleIDVerificationCodeProvider
    ) async throws -> AppleIDIdentityPreparation {
        await recordAppleID(
            operation: "apple-id-provisioning",
            stage: "authentication-started",
            severity: .info,
            summary: "Apple ID identity preparation started."
        )
        do {
            let context = try await authenticateAppleID(AppleIDAuthenticationRequest(
                email: appleIDEmail,
                password: password,
                anisetteServerURL: anisetteServerURL,
                existingRecord: existingAnisetteRecord,
                requestTimeout: requestTimeout,
                verificationCodeProvider: verificationCodeProvider,
                progressHandler: progressHandler,
                anisetteRecordHandler: anisetteRecordHandler
            ))
            await recordAppleID(
                operation: "apple-id-authentication",
                stage: "grand-slam-completed",
                severity: .info,
                summary: "Apple ID authentication completed."
            )
            do {
                return try await prepareDeveloperIdentity(
                    context,
                    requestedDeviceUDID: deviceUDID,
                    deviceName: deviceName,
                    currentDeviceModel: currentDeviceModel,
                    anisetteServerURL: anisetteServerURL,
                    automaticallyReplaceCertificate: automaticallyReplace,
                    locallyHeldCertificateSerialNumbers: locallyHeldCertificateSerialNumbers,
                    progressHandler: progressHandler
                )
            } catch {
                guard context.tokens.completedTwoFactor else { throw error }
                throw AppleIDPostVerificationError(stage: "Developer Portal", underlying: error)
            }
        } catch {
            await recordAppleIDFailure("apple-id-provisioning", stage: "failed", error: error)
            throw error
        }
    }

    func registeredDeviceLookup(
        for context: AppleIDAuthenticationContext,
        team: AppleIDDeveloperTeam,
        preferredName: String,
        currentDeviceModel: String? = nil
    ) async -> RegisteredDeviceLookup {
        do {
            let udid = try await registeredDeviceUDID(
                teamID: team.identifier,
                preferredName: preferredName,
                adsid: context.tokens.adsid,
                xcodeToken: context.tokens.xcodeToken,
                anisette: context.anisetteBundle,
                currentDeviceModel: currentDeviceModel
            )
            return RegisteredDeviceLookup(udid: udid, wasChecked: true)
        } catch {
            return RegisteredDeviceLookup(udid: nil, wasChecked: false)
        }
    }

    // MARK: - 4. 7-Day Development Profile Provisioning & Signing

    /// Registers an App ID (`<bundleID>.<teamID>`), downloads a 7-day
    /// `IOS_APP_DEVELOPMENT` `.mobileprovision`, and signs the `.ipa`.
    public func signIPAWithAppleID(
        archiveURL: URL,
        credentials: AppleIDDeveloperCredentials,
        deviceUDID: String,
        deviceName: String = "iPhone",
        configuration: SigningConfiguration = SigningConfiguration(),
        hostOSVersion: String = "18.0",
        existingAnisetteRecord: AnisetteProvisioningRecord? = nil,
        requestTimeout: TimeInterval = 30,
        outputDirectory: URL? = nil
    ) async throws -> SignedArchiveArtifact {
        try await signIPAWithAppleIDAndRecord(
            archiveURL: archiveURL,
            credentials: credentials,
            deviceUDID: deviceUDID,
            deviceName: deviceName,
            configuration: configuration,
            hostOSVersion: hostOSVersion,
            existingAnisetteRecord: existingAnisetteRecord,
            requestTimeout: requestTimeout,
            outputDirectory: outputDirectory
        ).artifact
    }

    /// Signs while returning Anisette state so the caller can persist it in Keychain.
    public func signIPAWithAppleIDAndRecord( // swiftlint:disable:this function_body_length
        archiveURL: URL,
        credentials: AppleIDDeveloperCredentials,
        deviceUDID: String,
        deviceName: String = "iPhone",
        configuration: SigningConfiguration = SigningConfiguration(),
        hostOSVersion: String = "18.0",
        existingAnisetteRecord: AnisetteProvisioningRecord? = nil,
        requestTimeout: TimeInterval = 30,
        outputDirectory: URL? = nil
    ) async throws -> AppleIDSigningResult {
        await recordAppleID(
            operation: "apple-id-signing",
            stage: "started",
            severity: .info,
            summary: "Apple ID signing workflow started."
        )
        let normalizedUDID = UDIDMatcher.normalizeUDID(deviceUDID) ?? ""
        guard !normalizedUDID.isEmpty else {
            throw KagiError.invalidInput(
                "Free Apple ID signing requires your device UDID so Apple can include it "
                    + "in the 7-day development profile."
            )
        }
        let (anisetteBundle, updatedAnisetteRecord) = try await generateAnisetteHeaders(
            serverURL: credentials.summary.anisetteServerURL,
            existingRecord: existingAnisetteRecord,
            requestTimeout: requestTimeout
        )
        await recordAppleID(
            operation: "apple-id-signing",
            stage: "anisette-ready",
            severity: .trace,
            summary: "Machine authentication headers are ready.",
            state: [
                "host": credentials.summary.anisetteServerURL.host ?? "unknown",
                "protocol": updatedAnisetteRecord.adiPBBase64 == nil ? "v1" : "v3"
            ]
        )
        let teamID = credentials.summary.teamIdentifier
        try await ensureDeviceRegistered(
            teamID: teamID,
            deviceUDID: normalizedUDID,
            deviceName: deviceName,
            adsid: credentials.adsid,
            xcodeToken: credentials.xcodeToken,
            anisette: anisetteBundle
        )
        await recordAppleID(
            operation: "device-registration",
            stage: "completed",
            severity: .info,
            summary: "Development device registration check completed."
        )
        let profile = try await prepareSigningProfile(
            archiveURL: archiveURL,
            credentials: credentials,
            configuration: configuration,
            anisette: anisetteBundle
        )
        await recordAppleID(
            operation: "development-profile",
            stage: "created-or-reused",
            severity: .info,
            summary: "Development profile preparation completed."
        )
        var signed = try await certificateSigner.signIPA(
            archiveURL: archiveURL,
            p12Data: credentials.p12Data,
            p12Password: credentials.p12Password,
            mobileProvisionData: profile.data,
            configuration: profile.configuration,
            hostOSVersion: hostOSVersion,
            deviceUDID: normalizedUDID,
            revocationStatus: .valid,
            outputDirectory: outputDirectory
        )
        signed.signedViaAppleID = true
        signed.signingIdentityName = "Apple ID (\(credentials.summary.appleIDEmail))"
        signed.expirationDate = min(signed.expirationDate ?? .distantFuture, Date().addingTimeInterval(7 * 86_400))
        await recordAppleID(
            operation: "apple-id-signing",
            stage: "completed",
            severity: .info,
            summary: "Apple ID signing workflow completed."
        )
        return AppleIDSigningResult(
            artifact: signed,
            anisetteRecord: updatedAnisetteRecord,
            provisioningProfileData: profile.data,
            profileBundleIdentifier: profile.configuration.customBundleIdentifier ?? signed.bundleIdentifier
        )
    }
}
