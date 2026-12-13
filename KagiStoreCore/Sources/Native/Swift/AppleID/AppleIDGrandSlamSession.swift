// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation
import KagiFoundation
import Storage

/// The authenticated GrandSlam session that feeds the app-token request.
struct GrandSlamAuthenticatedSession {
    let material: AppleIDSigningService.GrandSlamSessionMaterial
    let sessionHeaders: [String: String]
    let completedTwoFactor: Bool
}

extension AppleIDSigningService {
    /// Verifies Apple's server proof (unless Apple continues an already verified session) and
    /// decrypts the session payload of an exchange into validated session material.
    func authenticatedSession(
        from exchange: GrandSlamSRPExchange,
        completedTwoFactor: Bool
    ) async throws -> GrandSlamAuthenticatedSession {
        let isContinuation = AppleGrandSlamResponse.isPostVerificationContinuation(
            exchange.response,
            sessionHeaders: exchange.sessionHeaders
        )
        if !isContinuation {
            guard let serverProof = exchange.response["M2"] as? Data else {
                throw KagiError.unavailable("Apple GrandSlam server proof (M2) was missing.")
            }
            let expectedProof = Data(SHA256.hash(
                data: exchange.clientPublicKey + exchange.clientProof + exchange.srpSessionKey
            ))
            guard serverProof == expectedProof else {
                throw KagiError.unavailable("Apple GrandSlam server proof (M2) was invalid.")
            }
        }
        let material = try await decryptedSessionMaterial(from: exchange)
        return GrandSlamAuthenticatedSession(
            material: material,
            sessionHeaders: exchange.sessionHeaders,
            completedTwoFactor: completedTwoFactor
        )
    }

    func decryptedSessionMaterial(from exchange: GrandSlamSRPExchange) async throws -> GrandSlamSessionMaterial {
        let encrypted = try await encryptedGrandSlamSessionPayload(from: exchange.response)
        let decrypted = try await decryptGrandSlamSessionPayload(encrypted, srpSessionKey: exchange.srpSessionKey)
        return try Self.grandSlamSessionMaterial(from: Self.parseApplePlistOrJSON(decrypted))
    }

    /// Completes Apple's two-factor challenge, then prefers a fresh post-verification SRP session.
    /// When Apple keeps challenging or the exchange fails, the verified challenge session is used
    /// instead, so the user is never asked for a second code.
    func resolveTwoFactorSession(
        challenge: GrandSlamSRPExchange,
        request: GrandSlamSRPRequest,
        urlBag: [String: String],
        codeProvider: AppleIDVerificationCodeProvider,
        progressHandler: AppleIDSignInProgressHandler?
    ) async throws -> GrandSlamAuthenticatedSession {
        await progressHandler?(.completed(.appleIDAuthentication))
        await progressHandler?(.started(.twoFactorSecurityCheck))
        let challengeMaterial = try await decryptedSessionMaterial(from: challenge)
        let verifiedHeaders = try await completeTwoFactorChallenge(
            adsid: challengeMaterial.adsid,
            idmsToken: challengeMaterial.idmsToken,
            sentViaSMS: challenge.authStatus == "secondaryAuth",
            urlBag: urlBag,
            anisette: request.anisette,
            sessionHeaders: challenge.sessionHeaders,
            codeProvider: codeProvider
        )
        let reauthenticated = try await reauthenticatedSession(
            request: request,
            verifiedHeaders: verifiedHeaders
        ) { try await performGrandSlamSRPExchange($0) }
        await progressHandler?(.completed(.twoFactorSecurityCheck))
        return reauthenticated ?? GrandSlamAuthenticatedSession(
            material: challengeMaterial,
            sessionHeaders: verifiedHeaders,
            completedTwoFactor: true
        )
    }

    /// Runs one more SRP exchange with the same Anisette snapshot and the verified session headers.
    /// Returns `nil` when Apple still challenges or the exchange fails, so the caller falls back to
    /// the verified challenge session. Only cancellation is rethrown, and this step can never ask
    /// the user for another verification code.
    func reauthenticatedSession(
        request: GrandSlamSRPRequest,
        verifiedHeaders: [String: String],
        exchange: (GrandSlamSRPRequest) async throws -> GrandSlamSRPExchange
    ) async throws -> GrandSlamAuthenticatedSession? {
        var reauthentication = request
        reauthentication.sessionHeaders = verifiedHeaders
        do {
            let result = try await exchange(reauthentication)
            guard !AppleGrandSlamResponse.isTwoFactorChallenge(result.response) else {
                await recordAppleID(
                    operation: "grand-slam-reauthentication",
                    stage: "still-challenged",
                    severity: .warning,
                    summary: "Apple still challenged the session; using the verified challenge session."
                )
                return nil
            }
            let session = try await authenticatedSession(from: result, completedTwoFactor: true)
            await recordAppleID(
                operation: "grand-slam-reauthentication",
                stage: "completed",
                severity: .info,
                summary: "Apple issued a fresh post-verification session."
            )
            return session
        } catch {
            try Task.checkCancellation()
            await recordAppleIDFailure("grand-slam-reauthentication", stage: "failed", error: error)
            return nil
        }
    }

    func exchangeXcodeToken(
        for session: GrandSlamAuthenticatedSession,
        request: GrandSlamSRPRequest,
        progressHandler: AppleIDSignInProgressHandler?
    ) async throws -> GrandSlamTokens {
        await progressHandler?(.started(.developerSessionAuthorization))
        await recordAppleID(
            operation: "xcode-token-exchange",
            stage: "started",
            severity: .info,
            summary: "Requesting the Xcode developer token from Apple GrandSlam."
        )
        do {
            let xcodeToken = try await requestXcodeToken(for: session, request: request)
            await progressHandler?(.completed(.developerSessionAuthorization))
            await recordAppleID(
                operation: "xcode-token-exchange",
                stage: "completed",
                severity: .info,
                summary: "Apple issued the Xcode developer token."
            )
            await recordAppleID(
                operation: "grand-slam-srp",
                stage: "completed",
                severity: .info,
                summary: "Apple GrandSlam authentication completed."
            )
            return GrandSlamTokens(
                adsid: session.material.adsid,
                idmsToken: session.material.idmsToken,
                xcodeToken: xcodeToken,
                completedTwoFactor: session.completedTwoFactor
            )
        } catch {
            await recordAppleIDFailure("xcode-token-exchange", stage: "failed", error: error)
            guard session.completedTwoFactor else { throw error }
            throw AppleIDPostVerificationError(stage: "GrandSlam token exchange", underlying: error)
        }
    }

    /// Requests the `com.apple.gs.xcode.auth` token with the exact Anisette snapshot that created the
    /// SRP session: fetching new one-time passwords midway makes the request disagree with that session.
    private func requestXcodeToken(
        for session: GrandSlamAuthenticatedSession,
        request: GrandSlamSRPRequest
    ) async throws -> String {
        let material = session.material
        let anisette = GrandSlamAppTokenExchange.developerServiceAnisette(from: request.anisette)
        let payload: [String: Any] = [
            "Header": ["Version": "1.0.1"],
            "Request": GrandSlamAppTokenExchange.requestPayload(
                adsid: material.adsid,
                idmsToken: material.idmsToken,
                sessionKey: material.sessionKey,
                sessionCookie: material.sessionCookie,
                clientParameters: Self.grandSlamClientParameters(anisette: anisette)
            )
        ]
        let response = try await sendGrandSlamRequest(
            url: request.serviceURL,
            payload: payload,
            anisette: anisette,
            sessionHeaders: session.sessionHeaders
        )
        // `sk` came from this session's decrypted SPD; it is never loaded from Keychain.
        let tokenKey = GrandSlamAppTokenExchange.tokenDecryptionKey(sessionKey: material.sessionKey)
        return try await xcodeDeveloperToken(
            from: response.payload,
            sessionKey: tokenKey,
            rootFields: response.rootFields
        )
    }
}
