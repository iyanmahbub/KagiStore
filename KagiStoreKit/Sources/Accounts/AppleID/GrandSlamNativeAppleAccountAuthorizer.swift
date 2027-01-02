//
//  GrandSlamNativeAppleAccountAuthorizer.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CommonCrypto
import CryptoKit
import Foundation

/// Production GrandSlam authorizer. Passwords exist only during the sign-in
/// operation and, for a pending 2FA exchange, in this actor's transient memory;
/// persisted sessions contain only Apple-native session material in Keychain.
public actor GrandSlamNativeAppleAccountAuthorizer: NativeAppleAccountAuthorizing,
    NativeAppleAccountSessionManaging
{
    public nonisolated let capabilities: NativeAppleAccountCapabilities = .requiredForSignIn

    private struct TwoFactorPreparation {
        let sessionHeaders: [String: String]
        let trustedPhoneNumbers: [AppleIDTrustedPhoneNumber]
        let selectedPhoneNumberID: Int?
    }

    private struct PendingSignIn {
        let email: String
        let password: String
        let serviceURL: URL
        let anisette: AnisetteHeaderBundle
        var challenge: NativeAppleTwoFactorChallenge
        let createdAt: Date
        let emailGeneration: UInt64
        let accountGeneration: UInt64
        var state = NativeAppleTwoFactorStateMachine()
        var resendCount = 0
        var isResending = false
    }

    private let sessionVault: AppleIDSessionVault
    private let exchange: AppleIDGrandSlamSRPExchange
    private var pending: [UUID: PendingSignIn] = [:]
    private var expiryTasks: [UUID: Task<Void, Never>] = [:]
    private var activeSignInAttempts = 0
    private let sessionRevocation = AppleIDSessionRevocationManager()

    public init(vault: CredentialVault) {
        self.sessionVault = AppleIDSessionVault(vault: vault)
        self.exchange = AppleIDGrandSlamSRPExchange()
    }

    public func beginSignIn(
        email: String,
        password: String,
        serviceURL: URL,
        anisette: AnisetteHeaderBundle
    ) async throws -> NativeAppleAccountAuthorization {
        pruneExpiredChallenges()
        guard pending.count + activeSignInAttempts < AppleIDTwoFactorChallengePolicy.maximumPendingCount else {
            throw AppleIDServiceError.tooManyPendingVerificationChallenges
        }
        activeSignInAttempts += 1
        defer { activeSignInAttempts -= 1 }
        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard cleanEmail.contains("@"), !password.isEmpty,
            let configuredService = AnisetteGenerator.secureHTTPSURL(serviceURL.absoluteString)
        else {
            throw AppleIDServiceError.invalidInput("Apple ID, password, or GrandSlam service URL is invalid.")
        }
        let emailGeneration = await sessionRevocation.generation(for: "email:" + cleanEmail.lowercased())
        let gsServiceURL: URL
        let urlBag: [String: String]
        do {
            (gsServiceURL, urlBag) = try await loadURLBag(
                serviceURL: configuredService,
                anisette: anisette)
        } catch {
            StoreLog.shared.capture(error, category: "apple-account.network", context: "GrandSlam service discovery")
            throw error
        }
        try Task.checkCancellation()
        let request = GrandSlamSRPRequest(
            email: cleanEmail, password: password,
            serviceURL: gsServiceURL, anisette: anisette)
        let result: GrandSlamSRPExchange
        do {
            result = try await exchange.perform(request)
        } catch {
            StoreLog.shared.capture(error, category: "apple-account.authentication", context: "GrandSlam primary authentication")
            throw error
        }
        try Task.checkCancellation()
        let credentials = try Self.credentials(from: result)
        let accountKey = "account:" + credentials.accountIdentifier.adsid
        let accountGeneration = await sessionRevocation.generation(for: accountKey)

        if result.requiresTwoFactor {
            let delivery: AppleIDTwoFactorDelivery = result.authStatus == "secondaryAuth" ? .sms : .trustedDevice
            let initialChallenge = NativeAppleTwoFactorChallenge(
                email: cleanEmail,
                delivery: delivery,
                serviceURL: gsServiceURL,
                urlBag: urlBag,
                anisette: anisette,
                sessionHeaders: result.sessionHeaders,
                credentials: credentials)
            let preparation: TwoFactorPreparation
            do {
                preparation = try await prepareTwoFactor(initialChallenge)
            } catch {
                StoreLog.shared.capture(error, category: "apple-account.two-factor", context: "Prepare Apple verification challenge")
                throw error
            }
            try Task.checkCancellation()
            try await requireCurrentSession(
                email: cleanEmail, emailGeneration: emailGeneration,
                accountKey: accountKey, accountGeneration: accountGeneration)
            let challenge = NativeAppleTwoFactorChallenge(
                id: initialChallenge.id,
                email: cleanEmail,
                delivery: delivery,
                serviceURL: gsServiceURL,
                urlBag: urlBag,
                anisette: anisette,
                sessionHeaders: preparation.sessionHeaders,
                credentials: credentials,
                trustedPhoneNumbers: preparation.trustedPhoneNumbers,
                selectedPhoneNumberID: preparation.selectedPhoneNumberID)
            pending[challenge.id] = PendingSignIn(
                email: cleanEmail, password: password, serviceURL: gsServiceURL,
                anisette: anisette, challenge: challenge, createdAt: .now,
                emailGeneration: emailGeneration, accountGeneration: accountGeneration)
            scheduleExpiry(for: challenge.id)
            return .verificationRequired(challenge)
        }

        let tokenResult: (credentials: AppleDeveloperPortalCredentials, sessionHeaders: [String: String])
        do {
            tokenResult = try await requestDeveloperToken(
                credentials: credentials, serviceURL: gsServiceURL,
                anisette: anisette, sessionHeaders: result.sessionHeaders)
        } catch {
            StoreLog.shared.capture(error, category: "apple-account.developer-portal", context: "Initial developer token exchange")
            throw error
        }
        try Task.checkCancellation()
        try await requireCurrentSession(
            email: cleanEmail, emailGeneration: emailGeneration,
            accountKey: accountKey, accountGeneration: accountGeneration)
        let session = try AppleIDNativeSession(
            email: cleanEmail, grandSlamCredentials: credentials,
            portalCredentials: tokenResult.credentials, serviceURL: gsServiceURL,
            anisetteServerURL: anisette.serverURL,
            sessionHeaders: tokenResult.sessionHeaders)
        try await requireCurrentSession(
            email: cleanEmail, emailGeneration: emailGeneration,
            accountKey: accountKey, accountGeneration: accountGeneration)
        try await persistIfCurrent(
            session, emailGeneration: emailGeneration,
            accountGeneration: accountGeneration)
        return .authorized(session)
    }

    public func submitVerificationCode(
        _ code: String,
        for challenge: NativeAppleTwoFactorChallenge
    ) async throws -> NativeAppleAccountAuthorization {
        pruneExpiredChallenges()
        guard var context = pending[challenge.id],
            context.challenge.email == challenge.email,
            !context.isResending,
            context.state.beginSubmission()
        else {
            throw AppleIDServiceError.verificationChallengeExpired
        }
        pending[challenge.id] = context
        var verificationAccepted = false
        do {
            var sessionHeaders = try await executeTwoFactor(context.challenge, code: code)
            try Task.checkCancellation()
            try await requireCurrentSession(
                email: context.email,
                emailGeneration: context.emailGeneration,
                accountKey: "account:" + context.challenge.credentials.accountIdentifier.adsid,
                accountGeneration: context.accountGeneration)
            verificationAccepted = true
            _ = context.state.markVerified()
            clearPendingChallenge(challenge.id)
            try Task.checkCancellation()
            let refreshedRequest = GrandSlamSRPRequest(
                email: context.email, password: context.password,
                serviceURL: context.serviceURL, anisette: context.anisette,
                sessionHeaders: sessionHeaders)
            let authenticated: AppleIDGrandSlamCredentials
            do {
                let refreshed = try await exchange.perform(refreshedRequest)
                if refreshed.requiresTwoFactor {
                    authenticated = challenge.credentials
                } else {
                    authenticated = try Self.credentials(from: refreshed)
                    sessionHeaders = AppleGrandSlamResponse.merging(
                        sessionHeaders, with: refreshed.sessionHeaders)
                }
            } catch {
                try Task.checkCancellation()
                // The code has already been accepted. Keep its proven session
                // material rather than prompting the user to spend another code.
                authenticated = challenge.credentials
            }
            let accountKey = "account:" + authenticated.accountIdentifier.adsid
            try await requireCurrentSession(
                email: context.email,
                emailGeneration: context.emailGeneration,
                accountKey: accountKey, accountGeneration: context.accountGeneration)
            let tokenResult = try await requestDeveloperToken(
                credentials: authenticated,
                serviceURL: context.serviceURL,
                anisette: context.anisette,
                sessionHeaders: sessionHeaders)
            try Task.checkCancellation()
            try await requireCurrentSession(
                email: context.email,
                emailGeneration: context.emailGeneration,
                accountKey: accountKey, accountGeneration: context.accountGeneration)
            let session = try AppleIDNativeSession(
                email: context.email, grandSlamCredentials: authenticated,
                portalCredentials: tokenResult.credentials, serviceURL: context.serviceURL,
                anisetteServerURL: context.anisette.serverURL,
                sessionHeaders: tokenResult.sessionHeaders)
            try await requireCurrentSession(
                email: context.email,
                emailGeneration: context.emailGeneration,
                accountKey: accountKey, accountGeneration: context.accountGeneration)
            try await persistIfCurrent(
                session, emailGeneration: context.emailGeneration,
                accountGeneration: context.accountGeneration)
            return .authorized(session)
        } catch {
            StoreLog.shared.capture(
                error, category: "apple-account", context: "Apple two-factor session authorization")
            if let serviceError = error as? AppleIDServiceError,
                case .verificationCompleted = serviceError
            {
                clearPendingChallenge(challenge.id)
                throw error
            }
            if verificationAccepted {
                throw AppleIDServiceError.verificationCompleted(
                    "Apple accepted the verification code, but session authorization could not complete. Start a new sign-in. \(error.localizedDescription)"
                )
            }
            if var retryable = pending[challenge.id] {
                _ = retryable.state.markRejected()
                pending[challenge.id] = retryable
            }
            throw error
        }
    }

    /// Re-sends the currently selected Apple verification challenge.
    /// Resends are bounded to avoid accidental repeated SMS delivery.
    public func resendVerification(
        for challenge: NativeAppleTwoFactorChallenge,
        delivery requestedDelivery: AppleIDTwoFactorDelivery? = nil,
        phoneNumberID requestedPhoneNumberID: Int? = nil
    ) async throws -> NativeAppleTwoFactorChallenge {
        pruneExpiredChallenges()
        guard var context = pending[challenge.id],
            context.challenge.email == challenge.email,
            !context.isResending,
            context.state.phase != .submittingCode,
            context.resendCount < 3
        else {
            throw AppleIDServiceError.verificationChallengeExpired
        }

        let previousChallenge = context.challenge
        let delivery = requestedDelivery ?? previousChallenge.delivery
        let selectedChallenge = NativeAppleTwoFactorChallenge(
            id: context.challenge.id,
            email: context.challenge.email,
            delivery: delivery,
            serviceURL: context.challenge.serviceURL,
            urlBag: context.challenge.urlBag,
            anisette: context.challenge.anisette,
            sessionHeaders: context.challenge.sessionHeaders,
            credentials: context.challenge.credentials,
            trustedPhoneNumbers: context.challenge.trustedPhoneNumbers,
            selectedPhoneNumberID: requestedPhoneNumberID ?? context.challenge.selectedPhoneNumberID)
        context.challenge = selectedChallenge
        context.isResending = true
        pending[challenge.id] = context
        do {
            let preparation = try await prepareTwoFactor(selectedChallenge)
            guard var latest = pending[challenge.id],
                latest.challenge.email == challenge.email
            else {
                throw AppleIDServiceError.verificationChallengeExpired
            }
            latest.challenge = NativeAppleTwoFactorChallenge(
                id: latest.challenge.id,
                email: latest.challenge.email,
                delivery: delivery,
                serviceURL: latest.challenge.serviceURL,
                urlBag: latest.challenge.urlBag,
                anisette: latest.challenge.anisette,
                sessionHeaders: preparation.sessionHeaders,
                credentials: latest.challenge.credentials,
                trustedPhoneNumbers: preparation.trustedPhoneNumbers.isEmpty
                    ? latest.challenge.trustedPhoneNumbers : preparation.trustedPhoneNumbers,
                selectedPhoneNumberID: preparation.selectedPhoneNumberID)
            latest.resendCount += 1
            latest.isResending = false
            pending[challenge.id] = latest
            return latest.challenge
        } catch {
            if var latest = pending[challenge.id] {
                latest.isResending = false
                // Restore the last confirmed delivery after a failed switch.
                latest.challenge = previousChallenge
                pending[challenge.id] = latest
            }
            throw error
        }
    }

    public func cancelVerification(for challenge: NativeAppleTwoFactorChallenge) async {
        clearPendingChallenge(challenge.id)
    }

    /// Persist first, then re-check generations without another suspension
    /// after the final check. If sign-out raced the Keychain write, remove the
    /// just-written record before returning. If sign-out starts after the final
    /// check, this actor cannot process it until this synchronous tail returns,
    /// and the subsequent removal deletes the record normally.
    private func persistIfCurrent(
        _ session: AppleIDNativeSession,
        emailGeneration: UInt64? = nil,
        accountGeneration: UInt64
    ) async throws {
        let accountKey = "account:" + session.grandSlamCredentials.accountIdentifier.adsid
        let emailKey = "email:" + session.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        try sessionVault.save(session)
        let accountIsCurrent = await sessionRevocation.isCurrent(accountGeneration, for: accountKey)
        let emailIsCurrent: Bool
        if let emailGeneration {
            emailIsCurrent = await sessionRevocation.isCurrent(emailGeneration, for: emailKey)
        } else {
            emailIsCurrent = true
        }
        guard accountIsCurrent && emailIsCurrent else {
            try? sessionVault.remove(for: session.grandSlamCredentials.accountIdentifier)
            throw AppleIDServiceError.sessionInvalidated
        }
    }

    private func requireCurrentSession(
        email: String, emailGeneration: UInt64,
        accountKey: String, accountGeneration: UInt64
    ) async throws {
        let emailKey = "email:" + email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard await sessionRevocation.isCurrent(emailGeneration, for: emailKey),
            await sessionRevocation.isCurrent(accountGeneration, for: accountKey)
        else { throw AppleIDServiceError.sessionInvalidated }
    }

    private func clearPendingChallenge(_ identifier: UUID) {
        pending[identifier] = nil
        expiryTasks[identifier]?.cancel()
        expiryTasks[identifier] = nil
    }

    private func scheduleExpiry(for identifier: UUID) {
        expiryTasks[identifier]?.cancel()
        expiryTasks[identifier] = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(AppleIDTwoFactorChallengePolicy.lifetime))
            } catch {
                return
            }
            await self?.expireChallenge(identifier)
        }
    }

    private func expireChallenge(_ identifier: UUID) {
        clearPendingChallenge(identifier)
    }

    private func pruneExpiredChallenges(now: Date = .now) {
        let expired = pending.compactMap { identifier, context in
            AppleIDTwoFactorChallengePolicy.isExpired(
                createdAt: context.createdAt,
                now: now) ? identifier : nil
        }
        for identifier in expired {
            clearPendingChallenge(identifier)
        }
    }

    /// Refreshes the Xcode Developer Portal app token using the still-valid
    /// GrandSlam credentials saved at sign-in. This does not re-authenticate
    /// the Apple ID or renew an expired GrandSlam session; those cases fail and
    /// require an interactive sign-in. The refreshed session is persisted only
    /// after Apple's token response has been fully validated.
    public func refreshSession(
        _ session: AppleIDNativeSession,
        anisette: AnisetteHeaderBundle
    ) async throws -> AppleIDNativeSession {
        guard !session.grandSlamCredentials.idmsToken.isEmpty,
            !session.grandSlamCredentials.sessionCookie.isEmpty,
            session.grandSlamCredentials.sessionKey.count == 32
        else {
            throw AppleIDServiceError.sessionRefreshUnavailable
        }
        // Reuse the Anisette identity that established this Apple session.
        // An unverified endpoint switch could mix ADI state across providers.
        guard let savedAnisetteURL = session.anisetteServerURL,
            let requestedAnisetteURL = anisette.serverURL,
            AnisetteServerCatalog.canReuseIdentity(
                from: savedAnisetteURL, to: requestedAnisetteURL)
        else {
            throw AppleIDServiceError.invalidInput(
                "This Apple session is bound to a different or unknown Anisette identity. Select its original endpoint and try again; the saved session was not changed."
            )
        }
        let accountKey = "account:" + session.grandSlamCredentials.accountIdentifier.adsid
        let generation = await sessionRevocation.generation(for: accountKey)
        let refreshed: (credentials: AppleDeveloperPortalCredentials, sessionHeaders: [String: String])
        do {
            refreshed = try await requestDeveloperToken(
                credentials: session.grandSlamCredentials,
                serviceURL: session.serviceURL,
                anisette: anisette,
                sessionHeaders: session.sessionHeaders)
        } catch {
            StoreLog.shared.capture(error, category: "apple-account.session", context: "Refresh Apple developer session")
            throw error
        }
        try Task.checkCancellation()
        guard await sessionRevocation.isCurrent(generation, for: accountKey) else {
            throw AppleIDServiceError.sessionInvalidated
        }
        guard refreshed.credentials.accountIdentifier == session.grandSlamCredentials.accountIdentifier,
            !refreshed.credentials.developerToken.isEmpty
        else {
            throw AppleIDServiceError.sessionRefreshUnavailable
        }
        let updated = try AppleIDNativeSession(
            email: session.email,
            grandSlamCredentials: session.grandSlamCredentials,
            portalCredentials: refreshed.credentials,
            serviceURL: session.serviceURL,
            anisetteServerURL: session.anisetteServerURL ?? anisette.serverURL,
            sessionHeaders: refreshed.sessionHeaders)
        try await persistIfCurrent(updated, accountGeneration: generation)
        return updated
    }

    /// Local removal deletes the native credentials for this account from
    /// Keychain. This is not a remote Apple account revoke operation.
    public func removeSessionLocally(_ session: AppleIDNativeSession) async throws {
        let emailKey = "email:" + session.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let accountKey = "account:" + session.grandSlamCredentials.accountIdentifier.adsid
        await sessionRevocation.invalidate(emailKey, reason: .accountRemoval)
        await sessionRevocation.invalidate(accountKey, reason: .accountRemoval)
        let expired = pending.compactMap { id, context in
            context.email.caseInsensitiveCompare(session.email) == .orderedSame ? id : nil
        }
        for identifier in expired { clearPendingChallenge(identifier) }
        try sessionVault.remove(for: session.grandSlamCredentials.accountIdentifier)
    }

    public func revokeSessionRemotely(_ session: AppleIDNativeSession) async throws {
        _ = session
        throw AppleIDServiceError.remoteRevocationUnavailable
    }

    // MARK: - Challenge execution

    private func prepareTwoFactor(
        _ challenge: NativeAppleTwoFactorChallenge
    ) async throws -> TwoFactorPreparation {
        var selectedPhoneNumberID = challenge.selectedPhoneNumberID ?? 1
        let plan = try challenge.requestPlan(phoneNumberID: selectedPhoneNumberID)
        var headers = challenge.sessionHeaders
        var trustedNumbers = challenge.trustedPhoneNumbers
        for originalRequest in plan.triggerRequests {
            var response = try await perform(originalRequest, addingSessionHeaders: headers)
            if originalRequest.httpMethod == "GET",
                challenge.delivery == .sms || challenge.delivery == .voiceCall
            {
                if let discovered = Self.trustedPhoneNumbers(from: response.data), !discovered.isEmpty {
                    trustedNumbers = discovered
                }
            }
            // Apple may reject a stale phone ID but return the valid selected
            // destination and the complete trusted-number list. Retry once.
            if response.http.statusCode == 412,
                originalRequest.httpMethod == "PUT",
                challenge.delivery == .sms || challenge.delivery == .voiceCall,
                let recovered = Self.trustedPhoneNumbers(from: response.data),
                let selected = Self.suggestedTrustedPhoneNumberID(from: response.data)
            {
                trustedNumbers = recovered
                selectedPhoneNumberID = selected
                var retry = originalRequest
                retry.httpBody = try JSONSerialization.data(withJSONObject: [
                    "phoneNumber": ["id": selected],
                    "mode": challenge.delivery == .voiceCall ? "voice" : "sms",
                ])
                response = try await perform(retry, addingSessionHeaders: headers)
            }
            guard (200..<300).contains(response.http.statusCode) else {
                throw Self.serviceFailure(response.data, response.http, message: "Apple could not start two-factor verification.")
            }
            try Self.validateSuccessfulPayload(
                response.data, response.http,
                message: "Apple could not start two-factor verification.")
            headers = AppleGrandSlamResponse.merging(
                headers, with: AppleGrandSlamResponse.sessionHeaders(from: response.http))
        }
        return TwoFactorPreparation(
            sessionHeaders: headers,
            trustedPhoneNumbers: trustedNumbers,
            selectedPhoneNumberID: selectedPhoneNumberID)
    }

    private static func trustedPhoneNumbers(from data: Data) -> [AppleIDTrustedPhoneNumber]? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let response = root["Response"] as? [String: Any] ?? root
        guard let numbers = response["trustedPhoneNumbers"] as? [[String: Any]] else {
            return nil
        }
        return numbers.compactMap { item in
            guard let id = (item["id"] as? NSNumber)?.intValue, id > 0,
                let label = (item["numberWithDialCode"] as? String)
                    ?? (item["number"] as? String),
                !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return nil }
            return AppleIDTrustedPhoneNumber(id: id, numberWithDialCode: label)
        }
    }

    private static func suggestedTrustedPhoneNumberID(from data: Data) -> Int? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let response = root["Response"] as? [String: Any] ?? root
        guard let selected = response["trustedPhoneNumber"] as? [String: Any],
            let identifier = (selected["id"] as? NSNumber)?.intValue,
            identifier > 0,
            let numbers = trustedPhoneNumbers(from: data),
            numbers.contains(where: { $0.id == identifier })
        else {
            return nil
        }
        return identifier
    }

    private func executeTwoFactor(
        _ challenge: NativeAppleTwoFactorChallenge,
        code: String
    ) async throws -> [String: String] {
        let plan = try challenge.requestPlan()
        let headers = challenge.sessionHeaders
        let verifyRequest = try challenge.verificationRequest(
            code: code, verificationURL: plan.verificationURL,
            sessionHeaders: headers)
        let response = try await perform(verifyRequest, addingSessionHeaders: headers)
        guard (200..<300).contains(response.http.statusCode) else {
            throw Self.serviceFailure(response.data, response.http, message: "Apple rejected the verification code.")
        }
        try Self.validateSuccessfulPayload(
            response.data, response.http,
            message: "Apple rejected the verification code.")
        let updated = AppleGrandSlamResponse.merging(
            headers, with: AppleGrandSlamResponse.sessionHeaders(from: response.http))
        guard updated["scnt"]?.isEmpty == false,
            updated["Cookie"]?.isEmpty == false
        else {
            throw AppleIDServiceError.verificationCompleted(
                "Apple accepted the verification code but did not return a complete authenticated session. Start a new sign-in.")
        }
        return updated
    }

    private func perform(
        _ original: URLRequest,
        addingSessionHeaders sessionHeaders: [String: String]
    ) async throws -> (data: Data, http: HTTPURLResponse) {
        var request = original
        request.timeoutInterval = 25
        request.httpShouldHandleCookies = false
        for (name, value) in AppleGrandSlamResponse.sessionHeadersOnly(from: sessionHeaders) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AppleIDServiceError.unavailable("Apple two-factor endpoint returned a non-HTTP response.")
        }
        return (data, http)
    }

    // MARK: - Session material and app token

    private static func credentials(from exchange: GrandSlamSRPExchange) throws -> AppleIDGrandSlamCredentials {
        let decodedResponse = try AnisetteGenerator.propertyList(from: exchange.responseData)
        let response = decodedResponse["Response"] as? [String: Any] ?? decodedResponse
        guard let encrypted = AppleGrandSlamResponse.binaryValue(response["spd"]),
            encrypted.count >= 16, encrypted.count.isMultiple(of: 16)
        else {
            throw AppleIDServiceError.unavailable("Apple did not return a valid encrypted sign-in session. Sign in again.")
        }
        let key = Self.hmac(Data("extra data key:".utf8), key: exchange.srpSessionKey)
        let iv = Data(Self.hmac(Data("extra data iv:".utf8), key: exchange.srpSessionKey).prefix(16))
        let decrypted = try Self.aesCBCDecrypt(encrypted, key: key, iv: iv)
        let payload = try AnisetteGenerator.propertyList(from: decrypted)
        let adsid = ["adsid", "dsid", "gsid"].lazy
            .compactMap { AppleGrandSlamResponse.textValue(payload[$0]) }
            .first { !$0.isEmpty }
        let idmsToken = ["GsIdmsToken", "idmsToken"].lazy
            .compactMap { AppleGrandSlamResponse.textValue(payload[$0]) }
            .first { !$0.isEmpty }
        guard let adsid,
            let idmsToken,
            let sessionKey = AppleGrandSlamResponse.binaryValue(payload["sk"]), sessionKey.count == 32,
            let sessionCookie = AppleGrandSlamResponse.binaryValue(payload["c"]), !sessionCookie.isEmpty
        else {
            throw AppleIDServiceError.unavailable("Apple's decrypted sign-in session was incomplete. Sign in again.")
        }
        return try AppleIDGrandSlamCredentials(
            accountIdentifier: AppleIDAccountIdentifier(adsid: adsid),
            idmsToken: idmsToken, sessionKey: sessionKey, sessionCookie: sessionCookie)
    }

    private func requestDeveloperToken(
        credentials: AppleIDGrandSlamCredentials,
        serviceURL: URL,
        anisette: AnisetteHeaderBundle,
        sessionHeaders: [String: String]
    ) async throws -> (credentials: AppleDeveloperPortalCredentials, sessionHeaders: [String: String]) {
        let accountID = credentials.accountIdentifier.adsid
        let app = "com.apple.gs.xcode.auth"
        let checksum = Self.hmac(
            Data(("apptokens" + accountID + app).utf8),
            key: credentials.sessionKey)
        let payload: [String: Any] = [
            "Header": ["Version": "1.0.1"],
            "Request": [
                "app": [app], "c": credentials.sessionCookie,
                "checksum": checksum, "cpd": Self.clientParameters(anisette),
                "o": "apptokens", "t": credentials.idmsToken, "u": accountID,
            ],
        ]
        let body = try PropertyListSerialization.data(fromPropertyList: payload, format: .xml, options: 0)
        var request = URLRequest(url: serviceURL, timeoutInterval: 25)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.httpBody = body
        var headers = anisette.headers
        headers["Content-Type"] = "text/x-xml-plist"
        headers["Accept"] = "text/x-xml-plist"
        headers["User-Agent"] = anisette.userAgent
        headers["X-MMe-Client-Info"] = anisette.clientInfo
        headers["X-Xcode-Version"] = "27.0 (27A5218g)"
        headers["X-Apple-App-Info"] = app
        for (name, value) in AppleGrandSlamResponse.sessionHeadersOnly(from: sessionHeaders) {
            headers[name] = value
        }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (data, rawResponse) = try await URLSession.shared.data(for: request)
        guard let response = rawResponse as? HTTPURLResponse else {
            throw AppleIDServiceError.unavailable("Apple token exchange returned a non-HTTP response.")
        }
        guard (200..<300).contains(response.statusCode) else {
            throw Self.serviceFailure(data, response, message: "Apple rejected the developer-session request.")
        }
        let root = try AnisetteGenerator.propertyList(from: data)
        let tokenEnvelope = (root["Response"] as? [String: Any]) ?? root
        let status = AppleGrandSlamResponse.statusDetails(in: tokenEnvelope)
        guard !AppleGrandSlamResponse.isNonzeroStatusCode(status.code) else {
            throw AppleIDAuthenticationError(
                httpStatusCode: response.statusCode,
                grandSlamCode: status.code,
                reason: AppleGrandSlamResponse.rejectionReason(code: status.code, message: status.message))
        }
        guard let encryptedToken = AppleGrandSlamResponse.binaryValue(tokenEnvelope["et"]) else {
            throw AppleIDServiceError.unavailable("Apple did not return an encrypted Xcode developer token.")
        }
        let decrypted = try GrandSlamTokenEnvelope(blob: encryptedToken).open(using: credentials.sessionKey)
        let tokenPayload = try AnisetteGenerator.propertyList(from: decrypted)
        let groups = tokenPayload["t"] as? [String: Any]
        guard let tokenInfo = groups?[app] as? [String: Any],
            let token = tokenInfo["token"] as? String, !token.isEmpty
        else {
            throw AppleIDServiceError.unavailable("Apple's token response did not contain the Xcode developer token.")
        }
        let updatedHeaders = AppleGrandSlamResponse.merging(
            sessionHeaders, with: AppleGrandSlamResponse.sessionHeaders(from: response))
        let appleExpiry = Self.unsignedInteger(tokenInfo["expiry"])
        let duration = Self.unsignedInteger(tokenInfo["duration"])
        let savedAt = Date()
        let portalCredentials = try AppleDeveloperPortalCredentials(
            accountIdentifier: credentials.accountIdentifier,
            developerToken: token,
            expiresAt: Self.expiration(from: token),
            appleExpiry: appleExpiry,
            duration: duration,
            savedAt: savedAt)
        return (portalCredentials, updatedHeaders)
    }

    private func loadURLBag(serviceURL: URL, anisette: AnisetteHeaderBundle) async throws -> (URL, [String: String]) {
        guard let secure = AnisetteGenerator.secureHTTPSURL(serviceURL.absoluteString),
            secure.host?.lowercased() == "gsa.apple.com"
        else {
            throw AppleIDServiceError.invalidInput("GrandSlam must use Apple's gsa.apple.com HTTPS service.")
        }
        let lookup = secure.appendingPathComponent("lookup")
        var request = URLRequest(url: lookup, timeoutInterval: 25)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        var headers = anisette.headers
        headers["User-Agent"] = anisette.userAgent
        headers["X-MMe-Client-Info"] = anisette.clientInfo
        headers["X-Xcode-Version"] = "27.0 (27A5218g)"
        headers["X-Apple-App-Info"] = "com.apple.gs.xcode.auth"
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw AppleIDServiceError.unavailable("Apple GrandSlam endpoint lookup failed.")
        }
        let root = try AnisetteGenerator.propertyList(from: data)
        guard let entries = root["urls"] as? [String: Any] else {
            throw AppleIDServiceError.unavailable("Apple GrandSlam did not provide a URL bag.")
        }
        let bag = entries.compactMapValues { $0 as? String }
        guard let rawService = bag["gsService"],
            let resolved = AnisetteGenerator.secureHTTPSURL(rawService),
            resolved.host?.lowercased() == "gsa.apple.com"
        else {
            throw AppleIDServiceError.unavailable("Apple GrandSlam URL bag lacks a trusted service URL.")
        }
        return (resolved, bag)
    }

    private static func clientParameters(_ anisette: AnisetteHeaderBundle) -> [String: Any] {
        var result: [String: Any] = [
            "bootstrap": true, "icscrec": true, "pbe": false,
            "prkgen": true, "svct": "iCloud", "loc": "en_US",
        ]
        for (name, value) in anisette.headers { result[name] = value }
        return result
    }

    private static func hmac(_ data: Data, key: Data) -> Data {
        Data(HMAC<CryptoKit.SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key)))
    }

    private static func unsignedInteger(_ value: Any?) -> UInt64? {
        guard let number = value as? NSNumber else { return nil }
        let double = number.doubleValue
        guard double.isFinite, double >= 0, double.rounded(.towardZero) == double,
            double < 18_446_744_073_709_551_616
        else { return nil }
        return number.uint64Value
    }

    static func expiration(from token: String) -> Date? {
        let components = token.split(separator: ".", omittingEmptySubsequences: false)
        guard components.count == 3, components[1].utf8.count <= 65_536 else { return nil }
        var payload = String(components[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload),
            let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let epoch = claims["exp"] as? TimeInterval,
            epoch.isFinite, epoch > 0
        else { return nil }
        return Date(timeIntervalSince1970: epoch)
    }

    private static func aesCBCDecrypt(_ ciphertext: Data, key: Data, iv: Data) throws -> Data {
        guard key.count == kCCKeySizeAES256, iv.count == kCCBlockSizeAES128,
            ciphertext.count >= kCCBlockSizeAES128,
            ciphertext.count.isMultiple(of: kCCBlockSizeAES128)
        else {
            throw AppleIDServiceError.unavailable("Apple session payload has invalid decryption parameters.")
        }
        var output = Data(count: ciphertext.count + kCCBlockSizeAES128)
        var outputLength = 0
        let capacity = output.count
        let status = output.withUnsafeMutableBytes { outputBytes in
            ciphertext.withUnsafeBytes { inputBytes in
                key.withUnsafeBytes { keyBytes in
                    iv.withUnsafeBytes { ivBytes in
                        CCCrypt(
                            CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding), keyBytes.baseAddress, key.count,
                            ivBytes.baseAddress, inputBytes.baseAddress, ciphertext.count,
                            outputBytes.baseAddress, capacity, &outputLength)
                    }
                }
            }
        }
        guard status == kCCSuccess else {
            throw AppleIDServiceError.unavailable("Apple session payload could not be decrypted.")
        }
        output.count = outputLength
        return output
    }

    private static func validateSuccessfulPayload(
        _ data: Data,
        _ response: HTTPURLResponse,
        message: String
    ) throws {
        guard !data.isEmpty else { return }
        guard let root = try? AnisetteGenerator.propertyList(from: data) else {
            throw AppleIDServiceError.unavailable("Apple verification endpoint returned an unreadable response.")
        }
        let payload = (root["Response"] as? [String: Any]) ?? root
        let details = AppleGrandSlamResponse.statusDetails(in: payload)
        guard AppleGrandSlamResponse.isNonzeroStatusCode(details.code) else { return }
        throw AppleIDAuthenticationError(
            httpStatusCode: response.statusCode,
            grandSlamCode: details.code,
            reason: "\(message) \(AppleGrandSlamResponse.rejectionReason(code: details.code, message: details.message))")
    }

    private static func serviceFailure(_ data: Data, _ response: HTTPURLResponse, message: String) -> AppleIDServiceError {
        let payload = (try? AnisetteGenerator.propertyList(from: data)) ?? [:]
        let details = AppleGrandSlamResponse.statusDetails(in: payload)
        return .unavailable("\(message) \(AppleGrandSlamResponse.rejectionReason(code: details.code, message: details.message))")
    }
}

public enum NativeAppleTwoFactorPhase: Equatable, Sendable {
    case awaitingCode
    case submittingCode
    case rejected
    case verified
}

/// Deterministic state transitions shared by the live 2FA actor and unit tests.
public struct NativeAppleTwoFactorStateMachine: Equatable, Sendable {
    public private(set) var phase: NativeAppleTwoFactorPhase = .awaitingCode

    public init() {}

    @discardableResult
    public mutating func beginSubmission() -> Bool {
        guard phase == .awaitingCode || phase == .rejected else { return false }
        phase = .submittingCode
        return true
    }

    @discardableResult
    public mutating func markRejected() -> Bool {
        guard phase == .submittingCode else { return false }
        phase = .rejected
        return true
    }

    @discardableResult
    public mutating func markVerified() -> Bool {
        guard phase == .submittingCode else { return false }
        phase = .verified
        return true
    }
}
