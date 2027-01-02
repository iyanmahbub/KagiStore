//
//  AnisetteGenerator+Headers.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import Foundation

struct AnisetteV3Context {
    let baseURL: URL
    let clientInfo: AnisetteGenerator.ClientInfo
    let identifier: Data
    let deviceID: String
    let localUserID: String
    let clientTime: String
    let existingRecord: AnisetteProvisioningRecord?
}

extension AnisetteGenerator {
    /// A stable virtual Mac serial used in the Anisette client identity. Recent
    /// Apple GrandSlam checks reject identities that omit a serial number.
    /// Keep this value consistent across the Anisette header and cpd payload.
    static let defaultClientSerialNumber = "C02000000000"

    func headersFromCandidates(
        selection: String,
        deviceName: String?,
        existingRecordsByServer: [String: AnisetteProvisioningRecord] = [:]
    ) async throws -> Output {
        var lastError: (any Error)?
        let breaker = AnisetteServerCircuitBreaker.shared
        var attemptedCandidate = false
        var latestCooldownDeadline: Date?
        let candidates = await rankedServerCandidates(
            forSelection: selection,
            additionalEndpoints: AnisetteServerCatalog.savedUserEndpoints()
        )
        let verifiedCatalog = await AnisetteVerifiedCatalogCache.shared.value()
        for candidate in candidates {
            guard await breaker.canAttempt(candidate) else {
                let remaining = await breaker.cooldownRemaining(for: candidate)
                latestCooldownDeadline = max(latestCooldownDeadline ?? .distantPast, .now.addingTimeInterval(remaining))
                continue
            }
            attemptedCandidate = true
            do {
                let candidateRecord = AnisetteIdentityRecordSelection.record(
                    for: candidate,
                    from: existingRecordsByServer,
                    verifiedCatalog: verifiedCatalog
                )
                let output = try await headers(
                    serverURL: candidate,
                    existingRecord: candidateRecord,
                    deviceName: deviceName
                )
                await breaker.recordSuccess(for: candidate)
                return output
            } catch {
                await breaker.recordFailure(error, for: candidate)
                lastError = error
            }
        }
        if !attemptedCandidate {
            let seconds = max(0, Int(((latestCooldownDeadline ?? .now).timeIntervalSinceNow).rounded(.up)))
            throw AppleIDServiceError.unavailable(
                "Anisette requests are paused. Retry in \(seconds / 60)m \(seconds % 60)s."
            )
        }
        throw lastError ?? GenerationError.invalidServerURL
    }

    func clientInfo(for baseURL: URL) async throws -> ClientInfo? {
        guard let url = Self.endpointURL("v3/client_info", under: baseURL) else { return nil }
        let response = try await request(url: url, method: "GET")
        let statusCode = response.response.statusCode
        guard (200..<300).contains(statusCode) else {
            if [404, 405, 501].contains(statusCode) {
                return nil
            }
            let values = Self.jsonObject(from: response.data) ?? [:]
            let code = (values["ec"] as? String) ?? (values["ec"] as? NSNumber)?.stringValue
            let reason =
                (values["error"] as? String)
                ?? (values["Error"] as? String)
                ?? (values["message"] as? String)
                ?? "Anisette v3 endpoint rejected the client-info request."
            throw AppleIDAuthenticationError(
                httpStatusCode: statusCode,
                grandSlamCode: code,
                reason: reason,
                origin: .anisetteServer
            )
        }
        guard let info = Self.jsonObject(from: response.data),
            let clientInfo = info["client_info"] as? String,
            !clientInfo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            let userAgent = info["user_agent"] as? String,
            !userAgent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            throw AnisetteGenerator.GenerationError.machineHeadersMissing
        }
        return ClientInfo(clientInfo: clientInfo, userAgent: userAgent)
    }

    func makeV3Output(_ context: AnisetteV3Context) async throws -> Output {
        let adiPB = try await provisionedState(context)
        let responseHeaders = try await requestV3Headers(
            baseURL: context.baseURL,
            identifier: context.identifier,
            adiPB: adiPB
        )
        let values = Self.v3HeaderValues(
            responseHeaders,
            deviceID: context.deviceID,
            localUserID: context.localUserID,
            clientTime: context.clientTime
        )
        return Output(
            bundle: AnisetteHeaderBundle(
                clientInfo: context.clientInfo.clientInfo,
                userAgent: context.clientInfo.userAgent,
                headers: values,
                serverURL: context.baseURL
            ),
            record: AnisetteProvisioningRecord(
                identifierBase64: context.identifier.base64EncodedString(),
                adiPBBase64: adiPB.base64EncodedString()
            ),
            serverURL: context.baseURL
        )
    }

    func provisionedState(_ context: AnisetteV3Context) async throws -> Data {
        if let existingRecord = context.existingRecord,
            let recordedIdentifier = Data(base64Encoded: existingRecord.identifierBase64),
            recordedIdentifier == context.identifier,
            let encodedADIPB = existingRecord.adiPBBase64,
            let decodedADIPB = Data(base64Encoded: encodedADIPB),
            !decodedADIPB.isEmpty
        {
            return decodedADIPB
        }
        return try await provisionMachine(
            baseURLString: context.baseURL.absoluteString,
            identifier: context.identifier,
            deviceID: context.deviceID,
            localUserID: context.localUserID,
            clientInfo: context.clientInfo.clientInfo,
            userAgent: context.clientInfo.userAgent
        )
    }

    func requestV3Headers(baseURL: URL, identifier: Data, adiPB: Data) async throws -> [String: Any] {
        guard let url = Self.endpointURL("v3/get_headers", under: baseURL) else {
            throw GenerationError.invalidServerURL
        }
        let body: [String: String] = [
            "identifier": identifier.base64EncodedString(),
            "adi_pb": adiPB.base64EncodedString(),
        ]
        let response = try await request(
            url: url,
            method: "POST",
            headers: ["Content-Type": "application/json"],
            body: try JSONSerialization.data(withJSONObject: body)
        )
        try validateAnisetteResponse(response.data, response: response.response)
        guard let values = Self.jsonObject(from: response.data),
            (values["result"] as? String).map({ $0 == "Headers" }) ?? true,
            let oneTimePassword = values["X-Apple-I-MD"] as? String,
            !oneTimePassword.isEmpty,
            let machineID = values["X-Apple-I-MD-M"] as? String,
            !machineID.isEmpty
        else {
            throw GenerationError.machineHeadersMissing
        }
        return values
    }

    static func v3HeaderValues(
        _ response: [String: Any],
        deviceID: String,
        localUserID: String,
        clientTime: String
    ) -> [String: String] {
        [
            "X-Apple-I-MD": response["X-Apple-I-MD"] as? String ?? "",
            "X-Apple-I-MD-M": response["X-Apple-I-MD-M"] as? String ?? "",
            "X-Apple-I-MD-RINFO": routingInfo(from: response),
            "X-Apple-I-MD-LU": localUserID,
            "X-Mme-Device-Id": deviceID,
            "X-Apple-I-Client-Time": clientTime,
            "X-Apple-I-TimeZone": "UTC",
            "X-Apple-Locale": "en_US",
            "X-Apple-I-SRL-NO": defaultClientSerialNumber,
        ]
    }

    func makeLegacyOutput(
        baseURL: URL,
        identifier: Data,
        deviceID: String,
        localUserID: String,
        clientTime: String
    ) async throws -> Output {
        let response = try await request(url: baseURL, method: "GET")
        try validateAnisetteResponse(response.data, response: response.response)
        guard let values = Self.jsonObject(from: response.data),
            let oneTimePassword = values["X-Apple-I-MD"] as? String,
            !oneTimePassword.isEmpty,
            let machineID = values["X-Apple-I-MD-M"] as? String,
            !machineID.isEmpty
        else {
            throw GenerationError.machineHeadersMissing
        }
        let headers = Self.legacyHeaderValues(
            values,
            deviceID: deviceID,
            localUserID: localUserID,
            clientTime: clientTime
        )
        return Output(
            bundle: AnisetteHeaderBundle(
                clientInfo: values["X-MMe-Client-Info"] as? String ?? Self.fallbackClientInfo,
                userAgent: values["User-Agent"] as? String ?? Self.fallbackUserAgent,
                headers: headers,
                serverURL: baseURL
            ),
            record: AnisetteProvisioningRecord(
                identifierBase64: identifier.base64EncodedString(),
                adiPBBase64: nil
            ),
            serverURL: baseURL
        )
    }

    static func legacyHeaderValues(
        _ response: [String: Any],
        deviceID: String,
        localUserID: String,
        clientTime: String
    ) -> [String: String] {
        [
            "X-Apple-I-MD": response["X-Apple-I-MD"] as? String ?? "",
            "X-Apple-I-MD-M": response["X-Apple-I-MD-M"] as? String ?? "",
            "X-Apple-I-MD-RINFO": routingInfo(from: response),
            "X-Apple-I-MD-LU": response["X-Apple-I-MD-LU"] as? String ?? localUserID,
            "X-Mme-Device-Id": response["X-Mme-Device-Id"] as? String ?? deviceID,
            "X-Apple-I-Client-Time": clientTime,
            "X-Apple-I-TimeZone": "UTC",
            "X-Apple-Locale": "en_US",
            "X-Apple-I-SRL-NO": defaultClientSerialNumber,
        ]
    }

    func validateAnisetteResponse(_ data: Data, response: HTTPURLResponse) throws {
        guard (200..<300).contains(response.statusCode) else {
            let values = Self.jsonObject(from: data) ?? [:]
            let code = (values["ec"] as? String) ?? (values["ec"] as? NSNumber)?.stringValue
            let reason =
                (values["error"] as? String)
                ?? (values["Error"] as? String)
                ?? (values["message"] as? String)
                ?? "Anisette server rejected the machine-header request."
            throw AppleIDAuthenticationError(
                httpStatusCode: response.statusCode,
                grandSlamCode: code,
                reason: reason,
                origin: .anisetteServer
            )
        }
    }

}
