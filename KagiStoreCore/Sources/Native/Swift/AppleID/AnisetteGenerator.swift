// Copyright (c) KagiStore. All rights reserved.

import CommonCrypto
import CryptoKit
import Foundation
import KagiFoundation
import Storage

/// Modular Anisette v3 machine-identity generation shared by every Free Apple ID flow.
///
/// The generator owns the machine `identifier`, the provisioned `adi_pb` state, and the
/// per-request one-time password derived from those values, so `AppleIDSigningService`
/// only has to attach the resulting headers to Apple requests.
public struct AnisetteGenerator: Sendable { // swiftlint:disable:this type_body_length
    /// Header set plus the persisted provisioning record after generation.
    public struct Output: Sendable, Equatable {
        public var bundle: AnisetteHeaderBundle
        public var record: AnisetteProvisioningRecord

        public init(bundle: AnisetteHeaderBundle, record: AnisetteProvisioningRecord) {
            self.bundle = bundle
            self.record = record
        }
    }

    /// Failures surfaced before any Apple request is attempted.
    public enum GenerationError: LocalizedError, Equatable {
        case invalidServerURL
        case machineHeadersMissing
        case provisioningStateMissing
        case serverRejected(statusCode: Int, responseCode: String?)

        public var errorDescription: String? {
            switch self {
            case .invalidServerURL: "The Anisette v3 server URL is invalid."
            case .machineHeadersMissing: "The Anisette v3 server did not return machine headers."
            case .provisioningStateMissing: "The Anisette v3 server returned empty provisioning state."
            case .serverRejected(let statusCode, let responseCode):
                if let responseCode, !responseCode.isEmpty {
                    "The Anisette v3 server rejected the request (HTTP \(statusCode), \(responseCode))."
                } else {
                    "The Anisette v3 server rejected the request (HTTP \(statusCode))."
                }
            }
        }
    }

    public static let defaultRoutingInfo = "17106176"
    public static let fallbackClientInfo =
        "<MacBookPro13,3> <Mac OS X;10.12.6;16G29> "
            + "<com.apple.AuthKit/1 (com.apple.akd/1.0)>"
    public static let fallbackUserAgent = "akd/1.0 CFNetwork/811.5.4 Darwin/16.7.0"

    private let transport: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    private let provisioningSocket: any AnisetteProvisioningSocket
    private let requestTimeout: TimeInterval

    public init(
        requestTimeout: TimeInterval = 30,
        transport: (@Sendable (URLRequest) async throws -> (Data, HTTPURLResponse))? = nil
    ) {
        let boundedTimeout = max(1, requestTimeout)
        self.requestTimeout = boundedTimeout
        self.transport = transport ?? { request in
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw KagiError.unavailable("The Anisette server returned a non-HTTP response.")
            }
            return (data, http)
        }
        provisioningSocket = URLSessionAnisetteProvisioningSocket()
    }

    init(
        requestTimeout: TimeInterval = 30,
        transport: @escaping @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse),
        provisioningSocket: any AnisetteProvisioningSocket
    ) {
        self.requestTimeout = max(1, requestTimeout)
        self.transport = transport
        self.provisioningSocket = provisioningSocket
    }

    /// Builds the 16-byte machine identifier, reusing a persisted record when possible.
    public func machineIdentifier(from record: AnisetteProvisioningRecord?) -> Data {
        if let record,
           let decoded = Data(base64Encoded: record.identifierBase64),
           decoded.count == 16 {
            return decoded
        }
        return Self.randomIdentifierBytes()
    }

    // This protocol flow intentionally keeps provisioning and legacy fallback together.
    // swiftlint:disable function_body_length
    // swiftlint:disable cyclomatic_complexity
    /// Requests Anisette v3 headers, provisioning a machine identity on first use.
    public func headers(
        serverURL: URL,
        existingRecord: AnisetteProvisioningRecord? = nil,
        deviceName: String? = nil
    ) async throws -> Output {
        let selection = serverURL.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidateServers = AnisetteServerCatalog.serverURLs(forSelection: selection)
        guard !candidateServers.isEmpty else { throw GenerationError.invalidServerURL }
        if ["", "auto", "default"].contains(selection.lowercased()) {
            var lastError: (any Error)?
            for (index, candidate) in candidateServers.enumerated() {
                let record: AnisetteProvisioningRecord?
                if index == 0 {
                    record = existingRecord
                } else if let existingRecord {
                    record = AnisetteProvisioningRecord(identifierBase64: existingRecord.identifierBase64)
                } else {
                    record = nil
                }
                do {
                    return try await headers(
                        serverURL: candidate,
                        existingRecord: record,
                        deviceName: deviceName
                    )
                } catch {
                    lastError = error
                }
            }
            throw lastError ?? GenerationError.invalidServerURL
        }
        guard let baseURL = Self.normalizedBaseURL(candidateServers[0]) else {
            throw GenerationError.invalidServerURL
        }
        let trimmed = baseURL.absoluteString
        let identifier = machineIdentifier(from: existingRecord)
        let deviceID = Self.deviceIdentifier(from: identifier)
        let localUserID = Self.localUserID(from: identifier)
        let clientTime = Self.iso8601UTC(from: .now)

        guard let clientInfoURL = URL(string: "\(trimmed)/v3/client_info") else {
            throw GenerationError.invalidServerURL
        }
        let clientInfoResponse = try? await request(url: clientInfoURL, method: "GET")
        if let response = clientInfoResponse?.response,
           response.statusCode != 404,
           !(200..<300).contains(response.statusCode) {
            throw GenerationError.serverRejected(statusCode: response.statusCode, responseCode: nil)
        }
        if let infoResponse = clientInfoResponse,
           (200..<300).contains(infoResponse.response.statusCode),
           let info = Self.jsonObject(from: infoResponse.data),
           let reportedClientInfo = info["client_info"] as? String,
           !reportedClientInfo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let reportedUserAgent = info["user_agent"] as? String,
           !reportedUserAgent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            var adiPB: Data?
            if let existingRecord,
               let recordedIdentifier = Data(base64Encoded: existingRecord.identifierBase64),
               recordedIdentifier == identifier,
               let encodedADIPB = existingRecord.adiPBBase64,
               let decodedADIPB = Data(base64Encoded: encodedADIPB),
               !decodedADIPB.isEmpty {
                adiPB = decodedADIPB
            }
            if adiPB == nil {
                adiPB = try await provisionMachine(
                    baseURLString: trimmed,
                    identifier: identifier,
                    deviceID: deviceID,
                    localUserID: localUserID,
                    clientInfo: reportedClientInfo,
                    userAgent: reportedUserAgent
                )
            }
            guard let headerURL = URL(string: "\(trimmed)/v3/get_headers") else {
                throw GenerationError.invalidServerURL
            }
            let body: [String: String] = [
                "identifier": identifier.base64EncodedString(),
                "adi_pb": adiPB?.base64EncodedString() ?? ""
            ]
            let headerResponse = try await request(
                url: headerURL,
                method: "POST",
                headers: ["Content-Type": "application/json"],
                body: try JSONSerialization.data(withJSONObject: body)
            )
            let parsedHeaders = Self.jsonObject(from: headerResponse.data)
            let responseCode: String? = {
                if let code = parsedHeaders?["ec"] as? String { return code }
                if let code = parsedHeaders?["code"] as? String { return code }
                if let code = parsedHeaders?["error"] as? String { return code }
                if let code = parsedHeaders?["ec"] as? NSNumber { return code.stringValue }
                return nil
            }()
            let responseResult = (parsedHeaders?["result"] as? String)?.lowercased() ?? ""
            guard (200..<300).contains(headerResponse.response.statusCode) else {
                throw GenerationError.serverRejected(
                    statusCode: headerResponse.response.statusCode,
                    responseCode: responseCode
                )
            }
            if responseResult.contains("bad_request")
                || responseCode.map({ $0 == "-27952" || $0 == "-80045" || $0 == "bad_request" }) == true {
                throw GenerationError.serverRejected(
                    statusCode: headerResponse.response.statusCode,
                    responseCode: responseCode ?? responseResult
                )
            }
            guard let headers = parsedHeaders,
                  responseResult.isEmpty || responseResult == "headers",
                  let oneTimePassword = headers["X-Apple-I-MD"] as? String,
                  !oneTimePassword.isEmpty,
                  let machineID = headers["X-Apple-I-MD-M"] as? String,
                  !machineID.isEmpty else {
                throw GenerationError.machineHeadersMissing
            }
            let routingInfo = Self.routingInfo(from: headers)
            let values: [String: String] = [
                "X-Apple-I-MD": oneTimePassword,
                "X-Apple-I-MD-M": machineID,
                "X-Apple-I-MD-RINFO": routingInfo,
                "X-Apple-I-MD-LU": localUserID,
                "X-Mme-Device-Id": deviceID,
                "X-Apple-I-Client-Time": clientTime,
                "X-Apple-I-TimeZone": "UTC",
                "X-Apple-Locale": "en_US",
                "X-Apple-I-SRL-NO": "0"
            ]
            let record = AnisetteProvisioningRecord(
                identifierBase64: identifier.base64EncodedString(),
                adiPBBase64: adiPB?.base64EncodedString()
            )
            return Output(
                bundle: AnisetteHeaderBundle(
                    clientInfo: reportedClientInfo,
                    userAgent: reportedUserAgent,
                    headers: values
                ),
                record: record
            )
        }

        // Legacy Anisette v1 JSON servers answer GET with machine headers directly.
        let legacy = try await request(url: baseURL, method: "GET")
        guard (200..<300).contains(legacy.response.statusCode),
              let values = Self.jsonObject(from: legacy.data),
              let oneTimePassword = values["X-Apple-I-MD"] as? String,
              !oneTimePassword.isEmpty,
              let machineID = values["X-Apple-I-MD-M"] as? String,
              !machineID.isEmpty else {
            throw GenerationError.machineHeadersMissing
        }
        let clientInfo = (values["X-MMe-Client-Info"] as? String) ?? Self.fallbackClientInfo
        let userAgent = (values["User-Agent"] as? String) ?? Self.fallbackUserAgent
        let headers: [String: String] = [
            "X-Apple-I-MD": oneTimePassword,
            "X-Apple-I-MD-M": machineID,
            "X-Apple-I-MD-RINFO": Self.routingInfo(from: values),
            "X-Apple-I-MD-LU": (values["X-Apple-I-MD-LU"] as? String) ?? localUserID,
            "X-Mme-Device-Id": (values["X-Mme-Device-Id"] as? String) ?? deviceID,
            "X-Apple-I-Client-Time": clientTime,
            "X-Apple-I-TimeZone": "UTC",
            "X-Apple-Locale": "en_US",
            "X-Apple-I-SRL-NO": "0"
        ]
        return Output(
            bundle: AnisetteHeaderBundle(clientInfo: clientInfo, userAgent: userAgent, headers: headers),
            record: AnisetteProvisioningRecord(identifierBase64: identifier.base64EncodedString(), adiPBBase64: nil)
        )
    }
    // swiftlint:enable function_body_length
    // swiftlint:enable cyclomatic_complexity

    /// Convenience wrapper over ``headers(serverURL:existingRecord:deviceName:)``.
    public func makeHeaders(
        serverURL: URL,
        existingRecord: AnisetteProvisioningRecord?
    ) async throws -> (bundle: AnisetteHeaderBundle, updatedRecord: AnisetteProvisioningRecord) {
        let output = try await headers(serverURL: serverURL, existingRecord: existingRecord)
        return (output.bundle, output.record)
    }

    // The Apple two-phase machine provisioning handshake is intentionally kept cohesive.
    // swiftlint:disable function_body_length
    // These explicit inputs mirror the two provisioning endpoints and socket exchange.
    // swiftlint:disable:next function_parameter_count
    private func provisionMachine(
        baseURLString: String,
        identifier: Data,
        deviceID: String,
        localUserID: String,
        clientInfo: String,
        userAgent: String
    ) async throws -> Data {
        let lookupHeaders: [String: String] = [
            "User-Agent": userAgent,
            "X-MMe-Client-Info": clientInfo,
            "X-Mme-Device-Id": deviceID,
            "X-Apple-I-Locale": "en_US",
            "X-Apple-I-TimeZone": "UTC"
        ]
        guard let lookupURL = URL(string: "https://gsa.apple.com/grandslam/GsService2/lookup") else {
            throw GenerationError.invalidServerURL
        }
        let bag = try await request(url: lookupURL, method: "GET", headers: lookupHeaders)
        guard (200..<300).contains(bag.response.statusCode) else {
            throw KagiError.unavailable("Apple GrandSlam lookup returned HTTP \(bag.response.statusCode).")
        }
        let bagPlist = try Self.propertyList(from: bag.data)
        guard let urls = bagPlist["urls"] as? [String: String],
              let startURLString = urls["midStartProvisioning"],
              let finishURLString = urls["midFinishProvisioning"],
              let startURL = Self.secureHTTPSURL(startURLString),
              let finishURL = Self.secureHTTPSURL(finishURLString) else {
            throw KagiError.unavailable("Apple provisioning endpoints were missing from GrandSlam lookup.")
        }

        let startBody = try PropertyListSerialization.data(
            fromPropertyList: ["Header": [String: Any](), "Request": [String: Any]()],
            format: .xml,
            options: 0
        )
        var provisionHeaders = lookupHeaders
        provisionHeaders["Content-Type"] = "text/x-xml-plist"
        provisionHeaders["X-Apple-I-MD-LU"] = localUserID
        let finishHeaders = provisionHeaders
        let start = try await request(url: startURL, method: "POST", headers: provisionHeaders, body: startBody)
        guard (200..<300).contains(start.response.statusCode) else {
            throw KagiError.unavailable("Apple midStartProvisioning returned HTTP \(start.response.statusCode).")
        }
        let startPlist = try Self.propertyList(from: start.data)
        guard let startResponse = startPlist["Response"] as? [String: Any],
              let spim = startResponse["spim"] as? String,
              !spim.isEmpty else {
            throw KagiError.unavailable("Apple midStartProvisioning did not return a provisioning challenge.")
        }

        guard let httpWebSocketURL = URL(string: "\(baseURLString)/v3/provisioning_session"),
              var components = URLComponents(url: httpWebSocketURL, resolvingAgainstBaseURL: false) else {
            throw GenerationError.invalidServerURL
        }
        components.scheme = "wss"
        guard let socketURL = components.url else { throw GenerationError.invalidServerURL }

        let adiPB = try await provisioningSocket.provision(
            at: socketURL,
            identifierBase64: identifier.base64EncodedString(),
            startProvisioningData: spim,
            requestTimeout: requestTimeout
        ) { cpim in
            let finishBody = try PropertyListSerialization.data(
                fromPropertyList: ["Header": [String: Any](), "Request": ["cpim": cpim]],
                format: .xml,
                options: 0
            )
            let finish = try await self.request(
                url: finishURL,
                method: "POST",
                headers: finishHeaders,
                body: finishBody
            )
            guard (200..<300).contains(finish.response.statusCode) else {
                throw KagiError.unavailable("Apple midFinishProvisioning returned HTTP \(finish.response.statusCode).")
            }
            let finishPlist = try Self.propertyList(from: finish.data)
            guard let finishResponse = finishPlist["Response"] as? [String: Any],
                  let ptm = finishResponse["ptm"] as? String,
                  !ptm.isEmpty,
                  let tk = finishResponse["tk"] as? String,
                  !tk.isEmpty else {
                throw KagiError.unavailable("Apple midFinishProvisioning rejected the provisioning session.")
            }
            return (ptm, tk)
        }
        guard !adiPB.isEmpty else { throw GenerationError.provisioningStateMissing }
        return adiPB
    }
    // swiftlint:enable function_body_length

    private static func endpointCategory(_ path: String) -> String {
        let normalized = path.lowercased()
        if normalized.contains("/v3/") { return "v3" }
        if normalized.contains("provision") { return "provisioning" }
        return "legacy"
    }

    private func request(
        url: URL,
        method: String,
        headers: [String: String] = [:],
        body: Data? = nil
    ) async throws -> (data: Data, response: HTTPURLResponse) {
        var request = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: requestTimeout
        )
        request.httpMethod = method
        request.httpShouldHandleCookies = false
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.httpBody = body
        await DiagnosticLogger.shared.record(
            domain: .network,
            operation: "anisette-request",
            stage: "started",
            severity: .trace,
            humanSummary: "Anisette service request started.",
            state: ["host": url.host ?? "unknown", "route": Self.endpointCategory(url.path), "method": method]
        )
        do {
            let (data, response) = try await transport(request)
            await DiagnosticLogger.shared.record(
                domain: .network,
                operation: "anisette-request",
                stage: "http-response",
                severity: (200..<300).contains(response.statusCode) ? .trace : .warning,
                errorCode: (200..<300).contains(response.statusCode) ? nil : String(response.statusCode),
                humanSummary: "Anisette service returned an HTTP response.",
                state: [
                    "host": url.host ?? "unknown",
                    "route": Self.endpointCategory(url.path),
                    "httpStatus": String(response.statusCode),
                    "byteCount": String(data.count)
                ]
            )
            return (data, response)
        } catch {
            let nsError = error as NSError
            await DiagnosticLogger.shared.record(
                domain: .network,
                operation: "anisette-request",
                stage: "transport-failed",
                severity: .error,
                errorCode: "\(nsError.domain):\(nsError.code)",
                humanSummary: "Anisette service request failed.",
                technicalDetail: error.localizedDescription,
                state: ["host": url.host ?? "unknown", "route": Self.endpointCategory(url.path), "method": method]
            )
            throw error
        }
    }
}
