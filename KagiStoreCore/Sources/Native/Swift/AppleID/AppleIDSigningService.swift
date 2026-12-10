// Copyright (c) KagiStore. All rights reserved.

import CommonCrypto
import CryptoKit
import Foundation
import KagiFoundation
import KagiStoreArchives
import OpenSSL
import Security
import Storage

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
    private let certificateSigner: CertificateSigningService

    public init(certificateSigner: CertificateSigningService = CertificateSigningService()) {
        self.certificateSigner = certificateSigner
    }

    public func start() async throws {}

    // MARK: - 1. Anisette v3 Header Generation

    /// Generates Anisette v3 headers through the shared ``AnisetteGenerator`` (with v1 JSON fallback).
    public func generateAnisetteHeaders(
        serverURL: URL = Self.defaultAnisetteURL,
        existingRecord: AnisetteProvisioningRecord? = nil,
        requestTimeout: TimeInterval = 30
    ) async throws -> (bundle: AnisetteHeaderBundle, updatedRecord: AnisetteProvisioningRecord) {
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
            requestTimeout: requestTimeout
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

    /// Authenticates a Free Apple ID via GrandSlam SRP-6a + Anisette v3, ensures a development
    /// certificate, and registers the current device UDID.
    public func authenticateAndPrepareIdentity(
        appleIDEmail: String,
        password: String,
        deviceUDID: String?,
        deviceName: String = "iPhone",
        anisetteServerURL: URL = Self.defaultAnisetteURL,
        existingAnisetteRecord: AnisetteProvisioningRecord? = nil,
        requestTimeout: TimeInterval = 30,
        verificationCodeProvider: AppleIDVerificationCodeProvider
    ) async throws -> (credentials: AppleIDDeveloperCredentials, anisetteRecord: AnisetteProvisioningRecord) {
        await recordAppleID(
            operation: "apple-id-provisioning",
            stage: "authentication-started",
            severity: .info,
            summary: "Apple ID identity preparation started."
        )
        do {
            let context = try await authenticateAppleID(
                email: appleIDEmail,
                password: password,
                anisetteServerURL: anisetteServerURL,
                existingRecord: existingAnisetteRecord,
                requestTimeout: requestTimeout,
                verificationCodeProvider: verificationCodeProvider
            )
            await recordAppleID(
                operation: "apple-id-authentication",
                stage: "grand-slam-completed",
                severity: .info,
                summary: "Apple ID authentication completed."
            )
            let team = try await primaryDeveloperTeam(using: context)
            await recordAppleID(
                operation: "developer-team-lookup",
                stage: "completed",
                severity: .info,
                summary: "Developer team lookup completed."
            )
            try await registerDeviceIfNeeded(
                deviceUDID,
                team: team,
                context: context,
                deviceName: deviceName
            )
            await recordAppleID(
                operation: "device-registration",
                stage: "completed",
                severity: .info,
                summary: "Device registration step completed."
            )
            let credentials = try await createDeveloperCredentials(
                context,
                team: team,
                anisetteServerURL: anisetteServerURL
            )
            await recordAppleID(
                operation: "credential-provisioning",
                stage: "completed",
                severity: .info,
                summary: "Development signing credentials were provisioned."
            )
            return (credentials, context.updatedRecord)
        } catch {
            await recordAppleIDFailure("apple-id-provisioning", stage: "failed", error: error)
            throw error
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
    public func signIPAWithAppleIDAndRecord(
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
        return AppleIDSigningResult(artifact: signed, anisetteRecord: updatedAnisetteRecord)
    }
}

private struct AppleIDAuthenticationContext {
    let normalizedEmail: String
    let anisetteBundle: AnisetteHeaderBundle
    let updatedRecord: AnisetteProvisioningRecord
    let tokens: AppleIDSigningService.GrandSlamTokens
}

private struct AppleIDDeveloperTeam {
    let identifier: String
    let name: String
}

private struct PreparedAppleIDProfile {
    let data: Data
    let configuration: SigningConfiguration
}

private extension AppleIDSigningService {
    func recordAppleID(
        operation: String,
        stage: String,
        severity: DiagnosticSeverity,
        summary: String,
        state: [String: String] = [:],
        file: String = #fileID,
        function: String = #function,
        line: UInt = #line
    ) async {
        await DiagnosticLogger.shared.record(
            domain: .certificates,
            operation: operation,
            stage: stage,
            severity: severity,
            engineUsed: "Native",
            humanSummary: summary,
            state: state,
            file: file,
            function: function,
            line: line
        )
    }

    func recordAppleIDFailure(_ operation: String, stage: String, error: any Error) async {
        let nsError = error as NSError
        await DiagnosticLogger.shared.record(
            domain: .certificates,
            operation: operation,
            stage: stage,
            severity: .error,
            engineUsed: "Native",
            errorCode: "\(nsError.domain):\(nsError.code)",
            humanSummary: "Apple ID signing operation failed.",
            technicalDetail: error.localizedDescription
        )
    }

    func authenticateAppleID(
        email: String,
        password: String,
        anisetteServerURL: URL,
        existingRecord: AnisetteProvisioningRecord?,
        requestTimeout: TimeInterval,
        verificationCodeProvider: AppleIDVerificationCodeProvider
    ) async throws -> AppleIDAuthenticationContext {
        let normalizedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedEmail.isEmpty, !password.isEmpty else {
            throw KagiError.invalidInput("Enter both your Apple ID email and password.")
        }
        let (anisetteBundle, updatedRecord) = try await generateAnisetteHeaders(
            serverURL: anisetteServerURL,
            existingRecord: existingRecord,
            requestTimeout: requestTimeout
        )
        let urlBag = try await fetchGrandSlamURLBag(anisette: anisetteBundle)
        guard let serviceURLString = urlBag["gsService"],
              let serviceURL = URL(string: serviceURLString) else {
            throw KagiError.unavailable("Apple GrandSlam service lookup did not return an authentication endpoint.")
        }
        let tokens = try await performGrandSlamSRP(
            email: normalizedEmail,
            password: password,
            gsServiceURL: serviceURL,
            urlBag: urlBag,
            anisette: anisetteBundle,
            verificationCodeProvider: verificationCodeProvider
        )
        return AppleIDAuthenticationContext(
            normalizedEmail: normalizedEmail,
            anisetteBundle: anisetteBundle,
            updatedRecord: updatedRecord,
            tokens: tokens
        )
    }

    func primaryDeveloperTeam(using context: AppleIDAuthenticationContext) async throws -> AppleIDDeveloperTeam {
        let response = try await developerPortalAction(
            endpointPath: "/services/QH65B2/listTeams.action",
            body: [:],
            adsid: context.tokens.adsid,
            xcodeToken: context.tokens.xcodeToken,
            anisette: context.anisetteBundle
        )
        guard let teams = response["teams"] as? [[String: Any]],
              let primaryTeam = teams.first,
              let identifier = primaryTeam["teamId"] as? String else {
            throw KagiError.unavailable(
                "No Apple Developer team is associated with \(context.normalizedEmail). "
                    + "Sign in once to accept the free developer terms."
            )
        }
        return AppleIDDeveloperTeam(
            identifier: identifier,
            name: primaryTeam["name"] as? String ?? context.normalizedEmail
        )
    }

    func registerDeviceIfNeeded(
        _ deviceUDID: String?,
        team: AppleIDDeveloperTeam,
        context: AppleIDAuthenticationContext,
        deviceName: String
    ) async throws {
        guard let normalizedUDID = UDIDMatcher.normalizeUDID(deviceUDID), !normalizedUDID.isEmpty else {
            return
        }
        try await ensureDeviceRegistered(
            teamID: team.identifier,
            deviceUDID: normalizedUDID,
            deviceName: deviceName,
            adsid: context.tokens.adsid,
            xcodeToken: context.tokens.xcodeToken,
            anisette: context.anisetteBundle
        )
    }

    func createDeveloperCredentials(
        _ context: AppleIDAuthenticationContext,
        team: AppleIDDeveloperTeam,
        anisetteServerURL: URL
    ) async throws -> AppleIDDeveloperCredentials {
        let keyMaterial = try generateLocalKeypairAndCSR(
            commonName: "iOS Development",
            emailAddress: context.normalizedEmail,
            kind: .rsa2048
        )
        let certificateDER = try await submitDevelopmentCSR(
            teamID: team.identifier,
            csrPEM: keyMaterial.csrPEM,
            adsid: context.tokens.adsid,
            xcodeToken: context.tokens.xcodeToken,
            anisette: context.anisetteBundle
        )
        let p12Password = UUID().uuidString
        let p12Data = try createPKCS12Archive(
            certificateDER: certificateDER,
            privateKeyPEM: keyMaterial.privateKeyPEM,
            password: p12Password
        )
        let certificateSummary = try? OCSPRevocationChecker.parseCertificate(der: certificateDER)
        let appIDsResponse = try? await developerPortalAction(
            endpointPath: "/services/QH65B2/ios/listAppIds.action",
            body: ["teamId": team.identifier],
            adsid: context.tokens.adsid,
            xcodeToken: context.tokens.xcodeToken,
            anisette: context.anisetteBundle
        )
        let appIDs = appIDsResponse?["appIds"] as? [[String: Any]] ?? []
        let summary = AppleIDAccountSummary(
            appleIDEmail: context.normalizedEmail,
            teamIdentifier: team.identifier,
            teamName: team.name,
            certificateSerialNumber: certificateSummary?.serialNumberHex ?? "00",
            expirationDate: Date().addingTimeInterval(7 * 86_400),
            registeredAppIDCount: appIDs.count,
            maxWeeklyAppIDs: Self.maximumWeeklyAppIDs,
            anisetteServerURL: anisetteServerURL
        )
        return AppleIDDeveloperCredentials(
            summary: summary,
            adsid: context.tokens.adsid,
            xcodeToken: context.tokens.xcodeToken,
            idmsToken: context.tokens.idmsToken,
            p12Data: p12Data,
            p12Password: p12Password
        )
    }

    func prepareSigningProfile(
        archiveURL: URL,
        credentials: AppleIDDeveloperCredentials,
        configuration: SigningConfiguration,
        anisette: AnisetteHeaderBundle
    ) async throws -> PreparedAppleIDProfile {
        let originalInfo = try Self.inspectMainAppInfoPlist(inIPA: archiveURL)
        let baseBundleID = configuration.customBundleIdentifier
            ?? (originalInfo["CFBundleIdentifier"] as? String)
            ?? (Bundle.main.bundleIdentifier ?? "app.sideloaded")
        let appName = configuration.customDisplayName
            ?? (originalInfo["CFBundleDisplayName"] as? String)
            ?? (originalInfo["CFBundleName"] as? String)
            ?? "App"
        let teamID = credentials.summary.teamIdentifier
        let teamSuffix = ".\(teamID.lowercased())"
        let scopedBundleID = baseBundleID.lowercased().hasSuffix(teamSuffix)
            ? baseBundleID
            : "\(baseBundleID)\(teamSuffix)"
        let profileData = try await ensureAppIDAndDownloadDevelopmentProfile(
            teamID: teamID,
            bundleIdentifier: scopedBundleID,
            appName: appName,
            adsid: credentials.adsid,
            xcodeToken: credentials.xcodeToken,
            anisette: anisette
        )
        var updatedConfiguration = configuration
        updatedConfiguration.customBundleIdentifier = scopedBundleID
        if updatedConfiguration.extensionProfiles.isEmpty {
            updatedConfiguration.removeUncoveredExtensions = true
        }
        return PreparedAppleIDProfile(data: profileData, configuration: updatedConfiguration)
    }
}
