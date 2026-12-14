// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation

struct GrandSlamStatusDetails {
    let code: String?
    let message: String?
}

extension AppleGrandSlamResponse {
    /// Text identifiers arrive as strings, but some servers send numeric `dsid` values.
    static func textValue(_ value: Any?) -> String? {
        if let text = value as? String { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    /// Binary fields arrive as plist `<data>`; JSON-style responses carry base64 text instead.
    static func binaryValue(_ value: Any?) -> Data? {
        if let data = value as? Data { return data }
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        return Data(base64Encoded: text, options: .ignoreUnknownCharacters)
    }

    static func statusDetails(in payload: [String: Any]) -> GrandSlamStatusDetails {
        let response = (payload["Response"] as? [String: Any]) ?? payload
        let status = (response["Status"] as? [String: Any])
            ?? (response["status"] as? [String: Any])
            ?? (payload["Status"] as? [String: Any])
            ?? (payload["status"] as? [String: Any])
        let rawCode = status?["ec"]
            ?? status?["errorCode"]
            ?? response["ec"]
            ?? response["errorCode"]
            ?? payload["ec"]
            ?? payload["errorCode"]
        let code = (rawCode as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? (rawCode as? NSNumber)?.stringValue
        let messageValues: [Any?] = [
            status?["em"],
            status?["error"],
            response["em"],
            response["Error"],
            response["error"],
            response["message"],
            payload["em"],
            payload["Error"],
            payload["error"],
            payload["message"]
        ]
        let message = messageValues.lazy.compactMap { $0 as? String }.first
        return GrandSlamStatusDetails(code: code, message: message)
    }

    static func isNonzeroStatusCode(_ code: String?) -> Bool {
        guard let code = code?.trimmingCharacters(in: .whitespacesAndNewlines), !code.isEmpty else {
            return false
        }
        return Int(code).map { $0 != 0 } ?? (code != "0")
    }

    static func safeStatusReason(for code: String?) -> String {
        switch code {
        case "-22406": "Apple rejected the active Apple ID credentials or session. Sign in again."
        case "-21669", "-22421": "Apple rejected the verification code. Request a new code and try again."
        case "-20101": "Apple requires additional account verification. Sign in again to continue."
        case "-20209", "-20751": "Apple reports that this Apple ID is locked. Unlock it, then sign in again."
        case "-22410", "-22411", "-21668", "-20102":
            "Apple is limiting sign-in attempts right now. Wait a few minutes and try again."
        case "-45061":
            "The Anisette server has no provisioned machine for this device. Reset Anisette or choose another server."
        case "-80045", "-80046", "-27952":
            "Apple rejected the Anisette machine identity. Choose a Mac-based server and retry."
        case "bad_request": "Apple rejected the request. Check the Anisette server and try again."
        default: "Apple rejected the GrandSlam request. Sign in again and retry."
        }
    }

    /// Plain-language reason followed by Apple's own `em` text when it is safe to display.
    /// The exact `ec` value travels separately in ``AppleIDAuthenticationError/grandSlamCode``.
    static func rejectionReason(code: String?, message: String?) -> String {
        let reason = safeStatusReason(for: code)
        guard let message = sanitizedServerMessage(message) else { return reason }
        return "\(reason) Apple said: \"\(message)\""
    }

    /// Apple's own status for a rejected verification-code submission, ready to append to an error.
    /// Reads the JSON `service_errors` list (SMS endpoint) or a plist/JSON status (trusted-device endpoint).
    static func verificationRejectionDetails(body: Data, httpStatusCode: Int) -> String {
        let payload = (try? AnisetteGenerator.propertyList(from: body)) ?? [:]
        let serviceError = ((payload["service_errors"] ?? payload["serviceErrors"]) as? [[String: Any]])?.first
        let details = statusDetails(in: payload)
        let code = textValue(serviceError?["code"]) ?? details.code
        let message = (serviceError?["message"] as? String) ?? details.message
        var parts = ["HTTP \(httpStatusCode)"]
        if let code, !code.isEmpty { parts.append("code \(code)") }
        if let readable = sanitizedServerMessage(message) { parts.append(readable) }
        return parts.joined(separator: ": ")
    }

    /// Makes Apple's `em` text safe to show and log: control characters collapse to spaces,
    /// token-like, numeric-identifier and e-mail words are redacted, and the result is length-capped.
    /// Returns `nil` when nothing readable remains.
    static func sanitizedServerMessage(_ message: String?, limit: Int = 160) -> String? {
        guard let message else { return nil }
        let spaced = message.unicodeScalars
            .map { CharacterSet.controlCharacters.contains($0) ? " " : String($0) }
            .joined()
        let text = spaced
            .split(whereSeparator: { $0.isWhitespace })
            .map { redactingSensitiveWord(String($0)) }
            .joined(separator: " ")
        let readable = text
            .replacingOccurrences(of: redactionMarker, with: "")
            .trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespaces))
        guard !readable.isEmpty else { return nil }
        guard text.count > limit else { return text }
        return String(text.prefix(limit)).trimmingCharacters(in: .whitespaces) + "…"
    }

    private static let redactionMarker = "[redacted]"

    private static func redactingSensitiveWord(_ word: String) -> String {
        let core = word.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?()\"'"))
        let isIdentifier = core.count >= 9 && core.allSatisfy { $0.isNumber }
        let isSensitive = core.contains("@") || core.count >= 24 || isIdentifier
        guard isSensitive, !core.isEmpty else { return word }
        return word.replacingOccurrences(of: core, with: redactionMarker)
    }
}

extension AppleIDSigningService {
    func decryptGrandSlamSessionPayload(_ ciphertext: Data, srpSessionKey: Data) async throws -> Data {
        guard srpSessionKey.count == 32, ciphertext.count >= 16, ciphertext.count.isMultiple(of: 16) else {
            await recordAppleID(
                operation: "grand-slam-complete",
                stage: "session-decryption-parameters-invalid",
                severity: .error,
                summary: "Apple's encrypted sign-in session could not be validated.",
                state: [
                    "srpSessionKeyByteCount": String(srpSessionKey.count),
                    "encryptedPayloadByteCount": String(ciphertext.count)
                ]
            )
            throw KagiError.unavailable("Apple returned invalid sign-in session decryption parameters. Sign in again.")
        }
        let material = GrandSlamAppTokenExchange.sessionPayloadDecryptionMaterial(srpKey: srpSessionKey)
        do {
            return try Self.aesCBCDecrypt(ciphertext: ciphertext, key: material.key, iv: material.iv)
        } catch {
            await recordAppleID(
                operation: "grand-slam-complete",
                stage: "session-decryption-failed",
                severity: .error,
                summary: "Apple's sign-in session payload did not authenticate with the active SRP session.",
                state: [
                    "srpSessionKeyByteCount": String(srpSessionKey.count),
                    "encryptedPayloadByteCount": String(ciphertext.count)
                ]
            )
            throw KagiError.unavailable("Apple's sign-in session did not match the active SRP session. Sign in again.")
        }
    }

    func encryptedGrandSlamSessionPayload(from response: [String: Any]) async throws -> Data {
        let candidate = AppleGrandSlamResponse.binaryValue(response["spd"])
        guard let payload = candidate,
              payload.count >= 16,
              payload.count.isMultiple(of: 16) else {
            await recordAppleID(
                operation: "grand-slam-complete",
                stage: "session-payload-invalid",
                severity: .error,
                summary: "Apple did not return a valid encrypted sign-in session payload.",
                state: ["payloadByteCount": String(candidate?.count ?? 0)]
            )
            throw KagiError.unavailable(
                "Apple did not return valid encrypted sign-in session data. Start a new sign-in."
            )
        }
        return payload
    }

    func validateGrandSlamResponse(
        _ payload: [String: Any],
        requestOperation: String,
        httpStatusCode: Int? = nil,
        sessionHeaders: [String: String] = [:]
    ) async throws {
        let details = AppleGrandSlamResponse.statusDetails(in: payload)
        let badRequest = details.message?.localizedCaseInsensitiveContains("bad_request") == true
        let statusRejected = AppleGrandSlamResponse.isNonzeroStatusCode(details.code) || badRequest
        let isCompleteRequest = requestOperation == "complete"
        let isChallenge = isCompleteRequest && AppleGrandSlamResponse.isTwoFactorChallenge(payload)
        let isContinuation = isCompleteRequest
            && AppleGrandSlamResponse.isPostVerificationContinuation(payload, sessionHeaders: sessionHeaders)
        guard httpStatusCode.map({ !(200..<300).contains($0) }) == true
                || (statusRejected && !isChallenge && !isContinuation) else { return }

        let summary = GrandSlamResponseSummary(payload: payload)
        let httpStatus = httpStatusCode.map { String($0) } ?? "none"
        await recordAppleID(
            operation: "grand-slam-\(requestOperation)",
            stage: "status-rejected",
            severity: .error,
            summary: "Apple rejected a GrandSlam \(requestOperation) request (HTTP \(httpStatus)). "
                + "\(summary.traceDescription).",
            errorCode: details.code,
            state: [
                "request": requestOperation,
                "httpStatus": httpStatus,
                "grandSlamCode": details.code ?? "none",
                "em": summary.message ?? "none",
                "fields": GrandSlamResponseSummary.list(summary.fields)
            ]
        )
        throw AppleIDAuthenticationError(
            httpStatusCode: httpStatusCode,
            grandSlamCode: details.code,
            reason: AppleGrandSlamResponse.rejectionReason(code: details.code, message: details.message)
        )
    }

    /// Decrypts the `apptokens` response and returns the Xcode developer token. Every failure logs
    /// Apple's own `ec`/`em` and the response field names, and the surfaced error ends with
    /// `(Apple code <ec>: <em or reason>)` so the real cause is never hidden behind a generic message.
    func xcodeDeveloperToken(
        from response: [String: Any],
        sessionKey: Data,
        rootFields: [String]? = nil
    ) async throws -> String {
        try await validateGrandSlamResponse(response, requestOperation: "apptokens")
        let tokenResponse = (response["Response"] as? [String: Any]) ?? response
        let encrypted = AppleGrandSlamResponse.binaryValue(tokenResponse["et"])
        let context = TokenResponseContext(
            summary: GrandSlamResponseSummary(payload: response, rootFields: rootFields),
            keyByteCount: sessionKey.count,
            blobByteCount: encrypted?.count ?? 0
        )
        guard let encryptedToken = encrypted else {
            let kind = GrandSlamResponseSummary.kind(of: tokenResponse["et"])
            throw await rejectTokenResponse(
                stage: "encrypted-token-missing",
                message: "Apple did not return an encrypted Xcode developer token. Sign in again.",
                reason: "the response has no usable encrypted token (et is \(kind))",
                context: context
            )
        }
        let decrypted = try await openTokenEnvelope(encryptedToken, sessionKey: sessionKey, context: context)
        return try await developerToken(fromDecrypted: decrypted, context: context)
    }

    private func openTokenEnvelope(
        _ encryptedToken: Data,
        sessionKey: Data,
        context: TokenResponseContext
    ) async throws -> Data {
        do {
            return try Self.aesGCMTokenDecrypt(blob: encryptedToken, key: sessionKey)
        } catch let failure as GrandSlamTokenDecryptionError {
            let parameters = failure.isParameterFailure
            throw await rejectTokenResponse(
                stage: parameters ? "decryption-parameters-invalid" : "token-authentication-failed",
                message: parameters
                    ? "Apple returned invalid token decryption parameters. Sign in again."
                    : "Apple's Xcode developer token did not match the active login session. Sign in again.",
                reason: failure.reason,
                context: context
            )
        }
    }

    private func developerToken(
        fromDecrypted decrypted: Data,
        context: TokenResponseContext
    ) async throws -> String {
        let payload: [String: Any]
        do {
            payload = try Self.parseApplePlistOrJSON(decrypted)
        } catch {
            throw await rejectTokenResponse(
                stage: "decrypted-payload-unreadable",
                message: "Apple's decrypted Xcode developer token response could not be read. Sign in again.",
                reason: "the decrypted payload is neither a property list nor JSON (\(decrypted.count) bytes)",
                context: context
            )
        }
        let groups = payload["t"] as? [String: Any]
        guard let group = groups?[GrandSlamAppTokenExchange.appIdentifier] as? [String: Any],
              let token = group["token"] as? String,
              !token.isEmpty else {
            let decryptedSummary = GrandSlamResponseSummary(payload: payload)
            var failureContext = context
            if decryptedSummary.code != nil || decryptedSummary.message != nil {
                failureContext.summary = decryptedSummary
            }
            let present = GrandSlamResponseSummary.list(decryptedSummary.fields)
            let tokenGroups = GrandSlamResponseSummary.list(
                groups.map { GrandSlamResponseSummary.fieldNames(in: $0) } ?? []
            )
            let decryptedStatus = AppleGrandSlamResponse.textValue(payload["status-code"])
                .map { "; status-code \($0)" } ?? ""
            throw await rejectTokenResponse(
                stage: "decrypted-token-missing",
                message: "Apple's decrypted response did not contain the Xcode developer token.",
                reason: "the decrypted payload has no token for \(GrandSlamAppTokenExchange.appIdentifier) "
                    + "(decrypted fields: \(present); token groups: \(tokenGroups)\(decryptedStatus))",
                context: failureContext
            )
        }
        return token
    }

    /// Logs why the token response was rejected and returns the error to throw.
    private func rejectTokenResponse(
        stage: String,
        message: String,
        reason: String,
        context: TokenResponseContext
    ) async -> KagiError {
        let summary = context.summary
        await recordAppleID(
            operation: "xcode-token-exchange",
            stage: stage,
            severity: .error,
            summary: "Apple's Xcode developer token response could not be validated: \(reason). "
                + "\(summary.traceDescription).",
            errorCode: summary.code,
            state: [
                "ec": summary.code ?? "none",
                "em": summary.message ?? "none",
                "fields": GrandSlamResponseSummary.list(summary.fields),
                "responseFields": GrandSlamResponseSummary.list(summary.nestedFields),
                "keyByteCount": String(context.keyByteCount),
                "encryptedBlobByteCount": String(context.blobByteCount)
            ]
        )
        return KagiError.unavailable("\(message) (\(summary.appleStatus(reason: reason)))")
    }
}

/// What a token-response failure report needs besides the failure itself.
private struct TokenResponseContext {
    var summary: GrandSlamResponseSummary
    let keyByteCount: Int
    let blobByteCount: Int
}
