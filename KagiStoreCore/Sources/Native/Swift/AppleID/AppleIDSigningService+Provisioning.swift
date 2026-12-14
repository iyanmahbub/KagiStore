// Copyright (c) KagiStore. All rights reserved.

import CommonCrypto
import CryptoKit
import Foundation
import KagiFoundation
import KagiStoreArchives
import OpenSSL
import Security
import Storage

private struct AppleIDDeveloperCredentialOptions {
    let anisetteServerURL: URL
    let automaticallyReplaceCertificate: Bool
    let locallyHeldCertificateSerialNumbers: Set<String>
    let progressHandler: AppleIDSignInProgressHandler?
}

private struct AppleIDDeviceRegistrationPreparation {
    let team: AppleIDDeveloperTeam
    let lookup: RegisteredDeviceLookup
    let resolvedUDID: String?
}

struct AppleIDAuthenticationContext {
    let normalizedEmail: String
    let anisetteBundle: AnisetteHeaderBundle
    let updatedRecord: AnisetteProvisioningRecord
    let tokens: AppleIDSigningService.GrandSlamTokens
}

struct AppleIDDeveloperTeam {
    let identifier: String
    let name: String
}

struct PreparedAppleIDProfile {
    let data: Data
    let configuration: SigningConfiguration
}

struct AppleIDAuthenticationRequest {
    let email: String
    let password: String
    let anisetteServerURL: URL
    let existingRecord: AnisetteProvisioningRecord?
    let requestTimeout: TimeInterval
    let verificationCodeProvider: AppleIDVerificationCodeProvider
    let progressHandler: AppleIDSignInProgressHandler?
    let anisetteRecordHandler: AppleIDAnisetteRecordHandler?
}

extension AppleIDSigningService {
    func recordAppleID(
        operation: String,
        stage: String,
        severity: DiagnosticSeverity,
        summary: String,
        errorCode: String? = nil,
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
            errorCode: errorCode,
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
        _ request: AppleIDAuthenticationRequest
    ) async throws -> AppleIDAuthenticationContext {
        let normalizedEmail = request.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedEmail.isEmpty, !request.password.isEmpty else {
            throw KagiError.invalidInput("Enter both your Apple ID email and password.")
        }
        await request.progressHandler?(.started(.deviceIdentityVerification))
        let (anisetteBundle, updatedRecord) = try await generateAnisetteHeaders(
            serverURL: request.anisetteServerURL,
            existingRecord: request.existingRecord,
            requestTimeout: request.requestTimeout
        )
        if let anisetteRecordHandler = request.anisetteRecordHandler {
            try await anisetteRecordHandler(updatedRecord)
        }
        await request.progressHandler?(.completed(.deviceIdentityVerification))
        await request.progressHandler?(.started(.appleIDAuthentication))
        let urlBag = try await fetchGrandSlamURLBag(anisette: anisetteBundle)
        guard let serviceURLString = urlBag["gsService"],
              let serviceURL = URL(string: serviceURLString) else {
            throw KagiError.unavailable("Apple GrandSlam service lookup did not return an authentication endpoint.")
        }
        // Anisette machine headers are a one-time snapshot for this authentication session.
        // Re-generating them between SRP, 2FA, and app-token exchange can invalidate Apple's
        // session-bound Anisette values and cause the token's GCM authentication to fail.
        let tokens: GrandSlamTokens
        do {
            tokens = try await performGrandSlamSRP(
                email: normalizedEmail,
                password: request.password,
                gsServiceURL: serviceURL,
                urlBag: urlBag,
                anisette: anisetteBundle,
                verificationCodeProvider: request.verificationCodeProvider,
                progressHandler: request.progressHandler
            )
        } catch {
            await discardAnisetteSnapshotIfRejected(error, serverURL: request.anisetteServerURL)
            throw error
        }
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

    private func createDeveloperCredentials(
        _ context: AppleIDAuthenticationContext,
        team: AppleIDDeveloperTeam,
        options: AppleIDDeveloperCredentialOptions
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
            anisette: context.anisetteBundle,
            automaticallyReplace: options.automaticallyReplaceCertificate,
            locallyHeldCertificateSerialNumbers: options.locallyHeldCertificateSerialNumbers,
            progressHandler: options.progressHandler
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
            // The portal-issued certificate lifetime is authoritative: free teams receive
            // short-lived material while paid teams can receive up to one-year credentials.
            expirationDate: certificateSummary?.notAfter ?? Date().addingTimeInterval(7 * 86_400),
            registeredAppIDCount: appIDs.count,
            maxWeeklyAppIDs: Self.maximumWeeklyAppIDs,
            anisetteServerURL: options.anisetteServerURL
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
            var slimming = updatedConfiguration.slimmingOptions
            slimming.stripWatchApps = true
            updatedConfiguration.slimmingOptions = slimming
        }
        return PreparedAppleIDProfile(data: profileData, configuration: updatedConfiguration)
    }
}

extension AppleIDSigningService {
    func recordDeviceRegistrationStarted() async {
        await recordAppleID(
            operation: "device-registration",
            stage: "started",
            severity: .info,
            summary: "Checking Apple developer device registration."
        )
    }

    // Team lookup and UDID registration form one visible stage before CSR submission.
    // swiftlint:disable:next function_parameter_count
    func prepareDeveloperIdentity(
        _ context: AppleIDAuthenticationContext,
        requestedDeviceUDID: String?,
        deviceName: String,
        currentDeviceModel: String?,
        anisetteServerURL: URL,
        automaticallyReplaceCertificate: Bool,
        locallyHeldCertificateSerialNumbers: Set<String>,
        progressHandler: AppleIDSignInProgressHandler?
    ) async throws -> AppleIDIdentityPreparation {
        let deviceRegistration = try await registerPreparationDevice(
            context,
            requestedDeviceUDID: requestedDeviceUDID,
            deviceName: deviceName,
            currentDeviceModel: currentDeviceModel,
            progressHandler: progressHandler
        )
        await progressHandler?(.started(.signingCertificateSetup))
        await recordAppleID(
            operation: "credential-provisioning",
            stage: "started",
            severity: .info,
            summary: "Creating a development certificate and signing identity."
        )
        let credentials = try await createDeveloperCredentials(
            context,
            team: deviceRegistration.team,
            options: AppleIDDeveloperCredentialOptions(
                anisetteServerURL: anisetteServerURL,
                automaticallyReplaceCertificate: automaticallyReplaceCertificate,
                locallyHeldCertificateSerialNumbers: locallyHeldCertificateSerialNumbers,
                progressHandler: progressHandler
            )
        )
        await recordAppleID(
            operation: "credential-provisioning",
            stage: "completed",
            severity: .info,
            summary: "Development signing credentials were provisioned."
        )
        return AppleIDIdentityPreparation(
            credentials: credentials,
            anisetteRecord: context.updatedRecord,
            deviceUDID: deviceRegistration.resolvedUDID,
            deviceListChecked: deviceRegistration.lookup.wasChecked
        )
    }

    private func registerPreparationDevice(
        _ context: AppleIDAuthenticationContext,
        requestedDeviceUDID: String?,
        deviceName: String,
        currentDeviceModel: String?,
        progressHandler: AppleIDSignInProgressHandler?
    ) async throws -> AppleIDDeviceRegistrationPreparation {
        await progressHandler?(.started(.deviceUDIDRegistration))
        await recordDeviceRegistrationStarted()
        let team = try await primaryDeveloperTeam(using: context)
        await recordAppleID(
            operation: "developer-team-lookup",
            stage: "completed",
            severity: .info,
            summary: "Developer team lookup completed."
        )
        let lookup = await registeredDeviceLookup(
            for: context,
            team: team,
            preferredName: deviceName,
            currentDeviceModel: currentDeviceModel
        )
        let resolvedUDID = AppleIDDeviceUDIDResolver.resolve(
            requestedUDID: requestedDeviceUDID,
            registeredUDID: lookup.udid
        )
        try await registerDeviceIfNeeded(resolvedUDID, team: team, context: context, deviceName: deviceName)
        await recordAppleID(
            operation: "device-registration",
            stage: "completed",
            severity: .info,
            summary: "Device registration step completed."
        )
        await progressHandler?(.completed(.deviceUDIDRegistration))
        return AppleIDDeviceRegistrationPreparation(team: team, lookup: lookup, resolvedUDID: resolvedUDID)
    }
}
