// Copyright (c) KagiStore. All rights reserved.

import CommonCrypto
import CryptoKit
import Foundation
import KagiStoreArchives
import KagiStoreDomain
import OpenSSL
import Security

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

    public init(artifact: SignedArchiveArtifact, anisetteRecord: AnisetteProvisioningRecord) {
        self.artifact = artifact
        self.anisetteRecord = anisetteRecord
    }
}

/// Two-factor verification callback invoked when Apple challenges a Free Apple ID login.
public typealias AppleIDVerificationCodeProvider = @Sendable (_ sentViaSMS: Bool) async -> String?

/// Free Apple ID sign-in: Anisette v3 headers, local RSA/EC keypair + PKCS#10 CSR,
/// device registration, App ID creation, and 7-day development profile signing.
public struct AppleIDSigningService: Signing.Service, Sendable {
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
    private let certificateSigner: CertificateSigningService

    public init(certificateSigner: CertificateSigningService = CertificateSigningService()) {
        self.certificateSigner = certificateSigner
    }

    public func start() async throws {}

    // MARK: - 1. Anisette v3 Header Generation

    /// Generates Anisette v3 headers through the shared ``AnisetteGenerator`` (with v1 JSON fallback).
    public func generateAnisetteHeaders(
        serverURL: URL = Self.defaultAnisetteURL,
        existingRecord: AnisetteProvisioningRecord? = nil
    ) async throws -> (bundle: AnisetteHeaderBundle, updatedRecord: AnisetteProvisioningRecord) {
        let output = try await AnisetteGenerator().headers(serverURL: serverURL, existingRecord: existingRecord)
        return (output.bundle, output.record)
    }

    /// Performs a live request through the configured server and verifies usable machine headers.
    public func checkAnisetteServer(
        serverURL: URL = Self.defaultAnisetteURL,
        existingRecord: AnisetteProvisioningRecord? = nil
    ) async throws -> (health: AnisetteServerHealth, updatedRecord: AnisetteProvisioningRecord) {
        let output = try await AnisetteGenerator().headers(serverURL: serverURL, existingRecord: existingRecord)
        let hasHeaders = output.bundle.headers["X-Apple-I-MD"] != nil
            && output.bundle.headers["X-Apple-I-MD-M"] != nil
        guard hasHeaders else { throw AnisetteGenerator.GenerationError.machineHeadersMissing }
        let protocolVersion = output.record.adiPBBase64 == nil ? "v1" : "v3"
        let health = AnisetteServerHealth(
            serverURL: serverURL,
            protocolVersion: protocolVersion,
            clientInfo: output.bundle.clientInfo,
            userAgent: output.bundle.userAgent,
            hasMachineHeaders: hasHeaders,
            isProvisioned: protocolVersion == "v1" || output.record.adiPBBase64 != nil
        )
        return (health, output.record)
    }

    // MARK: - 3. Free Apple ID Authentication & Provisioning

    /// Authenticates a Free Apple ID via GrandSlam SRP-6a + Anisette v3, ensures a development certificate, and registers the current device UDID.
    public func authenticateAndPrepareIdentity(
        appleIDEmail: String,
        password: String,
        deviceUDID: String?,
        deviceName: String = "iPhone",
        anisetteServerURL: URL = Self.defaultAnisetteURL,
        existingAnisetteRecord: AnisetteProvisioningRecord? = nil,
        verificationCodeProvider: AppleIDVerificationCodeProvider
    ) async throws -> (credentials: AppleIDDeveloperCredentials, anisetteRecord: AnisetteProvisioningRecord) {
        let normalizedEmail = appleIDEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedEmail.isEmpty, !password.isEmpty else {
            throw KagiError.invalidInput("Enter both your Apple ID email and password.")
        }

        let (anisetteBundle, updatedRecord) = try await generateAnisetteHeaders(
            serverURL: anisetteServerURL,
            existingRecord: existingAnisetteRecord
        )

        let urlBag = try await fetchGrandSlamURLBag(anisette: anisetteBundle)
        guard let gsServiceURLString = urlBag["gsService"],
              let gsServiceURL = URL(string: gsServiceURLString) else {
            throw KagiError.unavailable("Apple GrandSlam service lookup did not return an authentication endpoint.")
        }

        let srpAuth = try await performGrandSlamSRP(
            email: normalizedEmail,
            password: password,
            gsServiceURL: gsServiceURL,
            urlBag: urlBag,
            anisette: anisetteBundle,
            verificationCodeProvider: verificationCodeProvider
        )

        // List developer teams
        let teamsResp = try await developerPortalAction(
            endpointPath: "/services/QH65B2/listTeams.action",
            body: [:],
            adsid: srpAuth.adsid,
            xcodeToken: srpAuth.xcodeToken,
            anisette: anisetteBundle
        )
        guard let teams = teamsResp["teams"] as? [[String: Any]],
              let primaryTeam = teams.first,
              let teamID = primaryTeam["teamId"] as? String else {
            throw KagiError.unavailable(
            "No Apple Developer team is associated with \(normalizedEmail). "
                + "Sign in once to accept the free developer terms."
        )
        }
        let teamName = (primaryTeam["name"] as? String) ?? normalizedEmail

        // Register current device UDID if supplied
        if let normalizedUDID = UDIDMatcher.normalizeUDID(deviceUDID), !normalizedUDID.isEmpty {
            try await ensureDeviceRegistered(
                teamID: teamID,
                deviceUDID: normalizedUDID,
                deviceName: deviceName,
                adsid: srpAuth.adsid,
                xcodeToken: srpAuth.xcodeToken,
                anisette: anisetteBundle
            )
        }

        // Generate local RSA-2048 keypair + CSR and submit development certificate
        let keyMaterial = try generateLocalKeypairAndCSR(
            commonName: "iOS Development",
            emailAddress: normalizedEmail,
            kind: .rsa2048
        )
        let certDER = try await submitDevelopmentCSR(
            teamID: teamID,
            csrPEM: keyMaterial.csrPEM,
            adsid: srpAuth.adsid,
            xcodeToken: srpAuth.xcodeToken,
            anisette: anisetteBundle
        )

        let generatedP12Password = UUID().uuidString
        let p12Data = try createPKCS12Archive(
            certificateDER: certDER,
            privateKeyPEM: keyMaterial.privateKeyPEM,
            password: generatedP12Password
        )

        let certSummary = try? OCSPRevocationChecker.parseCertificate(der: certDER)
        let appIDsResp = try? await developerPortalAction(
            endpointPath: "/services/QH65B2/ios/listAppIds.action",
            body: ["teamId": teamID],
            adsid: srpAuth.adsid,
            xcodeToken: srpAuth.xcodeToken,
            anisette: anisetteBundle
        )
        let existingAppIDs = (appIDsResp?["appIds"] as? [[String: Any]]) ?? []

        let summary = AppleIDAccountSummary(
            appleIDEmail: normalizedEmail,
            teamIdentifier: teamID,
            teamName: teamName,
            certificateSerialNumber: certSummary?.serialNumberHex ?? "00",
            expirationDate: Date().addingTimeInterval(7 * 86_400),
            registeredAppIDCount: existingAppIDs.count,
            maxWeeklyAppIDs: Self.maximumWeeklyAppIDs,
            anisetteServerURL: anisetteServerURL
        )

        let credentials = AppleIDDeveloperCredentials(
            summary: summary,
            adsid: srpAuth.adsid,
            xcodeToken: srpAuth.xcodeToken,
            idmsToken: srpAuth.idmsToken,
            p12Data: p12Data,
            p12Password: generatedP12Password
        )
        return (credentials, updatedRecord)
    }

    // MARK: - 4. 7-Day Development Profile Provisioning & Signing

    /// Registers an App ID (`<bundleID>.<teamID>`), downloads a 7-day `IOS_APP_DEVELOPMENT` `.mobileprovision`, and signs the `.ipa`.
    public func signIPAWithAppleID(
        archiveURL: URL,
        credentials: AppleIDDeveloperCredentials,
        deviceUDID: String,
        deviceName: String = "iPhone",
        configuration: SigningConfiguration = SigningConfiguration(),
        hostOSVersion: String = "18.0",
        existingAnisetteRecord: AnisetteProvisioningRecord? = nil,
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
            outputDirectory: outputDirectory
        ).artifact
    }

    /// Signs while returning Anisette state so the caller can persist it in Keychain.
    public func signIPAWithAppleIDAndRecord(
        archiveURL: URL,
        credentials: AppleIDDeveloperCredentials,
        deviceUDID: String,
        deviceName: String = "iPhone",
        configuration: SigningConfiguration = SigningConfiguration(),
        hostOSVersion: String = "18.0",
        existingAnisetteRecord: AnisetteProvisioningRecord? = nil,
        outputDirectory: URL? = nil
    ) async throws -> AppleIDSigningResult {
        let normalizedUDID = UDIDMatcher.normalizeUDID(deviceUDID) ?? ""
        guard !normalizedUDID.isEmpty else {
            throw KagiError.invalidInput("Free Apple ID signing requires your device UDID so Apple can include it in the 7-day development profile.")
        }

        let (anisetteBundle, updatedAnisetteRecord) = try await generateAnisetteHeaders(
            serverURL: credentials.summary.anisetteServerURL,
            existingRecord: existingAnisetteRecord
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

        // Inspect original bundle ID from archive so we register a unique team-scoped App ID
        let originalInfo = try Self.inspectMainAppInfoPlist(inIPA: archiveURL)
        let baseBundleID = configuration.customBundleIdentifier
            ?? (originalInfo["CFBundleIdentifier"] as? String)
            ?? (Bundle.main.bundleIdentifier ?? "app.sideloaded")
        let appDisplayName = configuration.customDisplayName
            ?? (originalInfo["CFBundleDisplayName"] as? String)
            ?? (originalInfo["CFBundleName"] as? String)
            ?? "App"

        let scopedBundleID = baseBundleID.lowercased().hasSuffix(".\(teamID.lowercased())")
            ? baseBundleID
            : "\(baseBundleID).\(teamID.lowercased())"

        let profileData = try await ensureAppIDAndDownloadDevelopmentProfile(
            teamID: teamID,
            bundleIdentifier: scopedBundleID,
            appName: appDisplayName,
            adsid: credentials.adsid,
            xcodeToken: credentials.xcodeToken,
            anisette: anisetteBundle
        )

        var updatedConfig = configuration
        updatedConfig.customBundleIdentifier = scopedBundleID
        // Free accounts usually lack wildcard extension App IDs unless explicitly provisioned
        if updatedConfig.extensionProfiles.isEmpty {
            updatedConfig.removeUncoveredExtensions = true
        }

        var signed = try await certificateSigner.signIPA(
            archiveURL: archiveURL,
            p12Data: credentials.p12Data,
            p12Password: credentials.p12Password,
            mobileProvisionData: profileData,
            configuration: updatedConfig,
            hostOSVersion: hostOSVersion,
            deviceUDID: normalizedUDID,
            revocationStatus: .valid,
            outputDirectory: outputDirectory
        )
        signed.signedViaAppleID = true
        signed.signingIdentityName = "Apple ID (\(credentials.summary.appleIDEmail))"
        signed.expirationDate = min(signed.expirationDate ?? .distantFuture, Date().addingTimeInterval(7 * 86_400))
        return AppleIDSigningResult(artifact: signed, anisetteRecord: updatedAnisetteRecord)
    }
}
