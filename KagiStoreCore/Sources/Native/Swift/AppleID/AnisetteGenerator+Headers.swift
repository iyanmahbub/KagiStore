// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation

extension AnisetteGenerator {
    func headersFromCandidates(
        selection: String,
        existingRecord: AnisetteProvisioningRecord?,
        deviceName: String?
    ) async throws -> Output {
        var lastError: (any Error)?
        for candidate in AnisetteServerCatalog.candidateURLs(forSelection: selection) {
            do {
                return try await headers(
                    serverURL: candidate,
                    existingRecord: existingRecord,
                    deviceName: deviceName
                )
            } catch {
                lastError = error
            }
        }
        throw lastError ?? GenerationError.invalidServerURL
    }

    func clientInfo(for baseURL: URL) async -> ClientInfo? {
        guard let url = URL(string: "\(baseURL.absoluteString)/v3/client_info"),
              let response = try? await request(url: url, method: "GET"),
              (200..<300).contains(response.response.statusCode),
              let info = Self.jsonObject(from: response.data),
              let clientInfo = info["client_info"] as? String,
              !clientInfo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let userAgent = info["user_agent"] as? String,
              !userAgent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return ClientInfo(clientInfo: clientInfo, userAgent: userAgent)
    }

    func makeV3Output(
        baseURL: URL,
        clientInfo: ClientInfo,
        identifier: Data,
        deviceID: String,
        localUserID: String,
        clientTime: String,
        existingRecord: AnisetteProvisioningRecord?
    ) async throws -> Output {
        let adiPB = try await provisionedState(
            baseURL: baseURL,
            clientInfo: clientInfo,
            identifier: identifier,
            deviceID: deviceID,
            localUserID: localUserID,
            existingRecord: existingRecord
        )
        let responseHeaders = try await requestV3Headers(
            baseURL: baseURL,
            identifier: identifier,
            adiPB: adiPB
        )
        let values = Self.v3HeaderValues(
            responseHeaders,
            deviceID: deviceID,
            localUserID: localUserID,
            clientTime: clientTime
        )
        return Output(
            bundle: AnisetteHeaderBundle(
                clientInfo: clientInfo.clientInfo,
                userAgent: clientInfo.userAgent,
                headers: values
            ),
            record: AnisetteProvisioningRecord(
                identifierBase64: identifier.base64EncodedString(),
                adiPBBase64: adiPB.base64EncodedString()
            )
        )
    }

    func provisionedState(
        baseURL: URL,
        clientInfo: ClientInfo,
        identifier: Data,
        deviceID: String,
        localUserID: String,
        existingRecord: AnisetteProvisioningRecord?
    ) async throws -> Data {
        if let existingRecord,
           let recordedIdentifier = Data(base64Encoded: existingRecord.identifierBase64),
           recordedIdentifier == identifier,
           let encodedADIPB = existingRecord.adiPBBase64,
           let decodedADIPB = Data(base64Encoded: encodedADIPB),
           !decodedADIPB.isEmpty {
            return decodedADIPB
        }
        return try await provisionMachine(
            baseURLString: baseURL.absoluteString,
            identifier: identifier,
            deviceID: deviceID,
            localUserID: localUserID,
            clientInfo: clientInfo.clientInfo,
            userAgent: clientInfo.userAgent
        )
    }

    func requestV3Headers(baseURL: URL, identifier: Data, adiPB: Data) async throws -> [String: Any] {
        guard let url = URL(string: "\(baseURL.absoluteString)/v3/get_headers") else {
            throw GenerationError.invalidServerURL
        }
        let body: [String: String] = [
            "identifier": identifier.base64EncodedString(),
            "adi_pb": adiPB.base64EncodedString()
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
              !machineID.isEmpty else {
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
            "X-Apple-I-SRL-NO": "0"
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
              !machineID.isEmpty else {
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
                headers: headers
            ),
            record: AnisetteProvisioningRecord(
                identifierBase64: identifier.base64EncodedString(),
                adiPBBase64: nil
            )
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
            "X-Apple-I-SRL-NO": "0"
        ]
    }

    func validateAnisetteResponse(_ data: Data, response: HTTPURLResponse) throws {
        guard (200..<300).contains(response.statusCode) else {
            let values = Self.jsonObject(from: data) ?? [:]
            let code = (values["ec"] as? String) ?? (values["ec"] as? NSNumber)?.stringValue
            let reason = (values["error"] as? String)
                ?? (values["Error"] as? String)
                ?? (values["message"] as? String)
                ?? "Anisette server rejected the machine-header request."
            throw AppleIDAuthenticationError(
                httpStatusCode: response.statusCode,
                grandSlamCode: code,
                reason: reason
            )
        }
    }

}
