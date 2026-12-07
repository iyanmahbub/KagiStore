// Copyright (c) KagiStore. All rights reserved.

import CommonCrypto
import CryptoKit
import Foundation
import KagiStoreDomain

/// Modular Anisette v3 machine-identity generation shared by every Free Apple ID flow.
///
/// The generator owns the machine `identifier`, the provisioned `adi_pb` state, and the
/// per-request one-time password derived from those values, so `AppleIDSigningService`
/// only has to attach the resulting headers to Apple requests.
public enum AnisetteServerCatalog {
    /// The server selected when a user has not configured a custom endpoint.
    public static let defaultURLString = "https://ani.iloader.app"

    /// Known endpoints offered in the account sign-in flow.
    public static let serverURLStrings = [
        defaultURLString,
        "https://jkcoxson.com",
        "https://new.ani.sidestore.io"
    ]

    public static var defaultURL: URL {
        URLComponents(string: defaultURLString)?.url ?? URL(fileURLWithPath: "/")
    }
}

/// Live result of a successful Anisette server probe.
public struct AnisetteServerHealth: Sendable, Equatable {
    public let serverURL: URL
    public let protocolVersion: String
    public let clientInfo: String
    public let userAgent: String
    public let checkedAt: Date
    public let hasMachineHeaders: Bool
    public let isProvisioned: Bool

    public init(
        serverURL: URL,
        protocolVersion: String,
        clientInfo: String,
        userAgent: String,
        checkedAt: Date = .now,
        hasMachineHeaders: Bool,
        isProvisioned: Bool
    ) {
        self.serverURL = serverURL
        self.protocolVersion = protocolVersion
        self.clientInfo = clientInfo
        self.userAgent = userAgent
        self.checkedAt = checkedAt
        self.hasMachineHeaders = hasMachineHeaders
        self.isProvisioned = isProvisioned
    }
}

protocol AnisetteProvisioningSocket: Sendable {
    func provision(
        at socketURL: URL,
        identifierBase64: String,
        startProvisioningData: String,
        finishProvisioning: @escaping @Sendable (String) async throws -> (ptm: String, tk: String)
    ) async throws -> Data
}

private struct URLSessionAnisetteProvisioningSocket: AnisetteProvisioningSocket {
    func provision(
        at socketURL: URL,
        identifierBase64: String,
        startProvisioningData: String,
        finishProvisioning: @escaping @Sendable (String) async throws -> (ptm: String, tk: String)
    ) async throws -> Data {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let socketTask = session.webSocketTask(with: socketURL)
        socketTask.resume()
        defer { socketTask.cancel(with: .normalClosure, reason: nil) }

        while true {
            let message = try await AnisetteGenerator.receiveJSON(from: socketTask)
            switch (message["result"] as? String) ?? "" {
            case "GiveIdentifier":
                try await AnisetteGenerator.sendJSON(["identifier": identifierBase64], to: socketTask)
            case "GiveStartProvisioningData":
                try await AnisetteGenerator.sendJSON(["spim": startProvisioningData], to: socketTask)
            case "GiveEndProvisioningData":
                guard let cpim = message["cpim"] as? String else {
                    throw KagiError.unavailable("Anisette server omitted cpim during provisioning.")
                }
                let result = try await finishProvisioning(cpim)
                try await AnisetteGenerator.sendJSON(["ptm": result.ptm, "tk": result.tk], to: socketTask)
            case "ProvisioningSuccess":
                guard let encoded = message["adi_pb"] as? String,
                      let data = Data(base64Encoded: encoded),
                      !data.isEmpty else {
                    throw AnisetteGenerator.GenerationError.provisioningStateMissing
                }
                return data
            default:
                let detail = (message["message"] as? String) ?? (message["result"] as? String) ?? "unknown"
                throw KagiError.unavailable("Anisette v3 provisioning failed: \(detail)")
            }
        }
    }
}

public struct AnisetteGenerator: Sendable {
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

        public var errorDescription: String? {
            switch self {
            case .invalidServerURL: "The Anisette v3 server URL is invalid."
            case .machineHeadersMissing: "The Anisette v3 server did not return machine headers."
            case .provisioningStateMissing: "The Anisette v3 server returned empty provisioning state."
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

    public init(transport: (@Sendable (URLRequest) async throws -> (Data, HTTPURLResponse))? = nil) {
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
        transport: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse),
        provisioningSocket: any AnisetteProvisioningSocket
    ) {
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

    /// Requests Anisette v3 headers, provisioning a machine identity on first use.
    public func headers(
        serverURL: URL,
        existingRecord: AnisetteProvisioningRecord? = nil,
        deviceName: String? = nil
    ) async throws -> Output {
        guard let baseURL = Self.normalizedBaseURL(serverURL) else {
            throw GenerationError.invalidServerURL
        }
        let trimmed = baseURL.absoluteString
        let identifier = machineIdentifier(from: existingRecord)
        let deviceID = Self.deviceIdentifier(from: identifier)
        let localUserID = Self.localUserID(from: identifier)
        let clientTime = Self.iso8601UTC(from: .now)

        if let clientInfoURL = URL(string: "\(trimmed)/v3/client_info"),
           let infoResponse = try? await request(url: clientInfoURL, method: "GET"),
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
            guard (200..<300).contains(headerResponse.response.statusCode),
                  let headers = Self.jsonObject(from: headerResponse.data),
                  (headers["result"] as? String).map({ $0 == "Headers" }) ?? true,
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
                bundle: AnisetteHeaderBundle(clientInfo: reportedClientInfo, userAgent: reportedUserAgent, headers: values),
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

    /// Convenience wrapper over ``headers(serverURL:existingRecord:deviceName:)``.
    public func makeHeaders(
        serverURL: URL,
        existingRecord: AnisetteProvisioningRecord?
    ) async throws -> (bundle: AnisetteHeaderBundle, updatedRecord: AnisetteProvisioningRecord) {
        let output = try await headers(serverURL: serverURL, existingRecord: existingRecord)
        return (output.bundle, output.record)
    }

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
            startProvisioningData: spim
        ) { cpim in
            let finishBody = try PropertyListSerialization.data(
                fromPropertyList: ["Header": [String: Any](), "Request": ["cpim": cpim]],
                format: .xml,
                options: 0
            )
            let finish = try await self.request(
                url: finishURL,
                method: "POST",
                headers: provisionHeaders,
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

    private func request(
        url: URL,
        method: String,
        headers: [String: String] = [:],
        body: Data? = nil
    ) async throws -> (data: Data, response: HTTPURLResponse) {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpMethod = method
        request.httpShouldHandleCookies = false
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.httpBody = body
        let (data, response) = try await transport(request)
        return (data, response)
    }

    // MARK: - Deterministic helpers

    private static func normalizedBaseURL(_ url: URL) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              scheme == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil else {
            return nil
        }
        components.scheme = scheme
        components.host = host.lowercased()
        let path = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        components.path = path.isEmpty ? "" : "/\(path)"
        return components.url
    }

    private static func secureHTTPSURL(_ value: String) -> URL? {
        guard let url = URL(string: value),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              let host = components.host?.lowercased(),
              host == "apple.com" || host.hasSuffix(".apple.com"),
              components.port == nil || components.port == 443,
              components.user == nil,
              components.password == nil else {
            return nil
        }
        return url
    }

    /// 16-byte identifier used as the machine's Anisette identity.
    public static func randomIdentifierBytes() -> Data {
        var bytes = [UInt8](repeating: 0, count: 16)
        for index in 0..<16 {
            bytes[index] = UInt8.random(in: 0...255)
        }
        return Data(bytes)
    }

    /// Formats the identifier as an uppercase UUID-shaped device identifier.
    public static func deviceIdentifier(from identifier: Data) -> String {
        let bytes = [UInt8](identifier)
        guard bytes.count >= 16 else { return UUID().uuidString }
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        )).uuidString.lowercased()
    }

    /// SHA-256 of the identifier, rendered as lowercase hex for `X-Apple-I-MD-LU`.
    public static func localUserID(from identifier: Data) -> String {
        SHA256.hash(data: identifier).map { String(format: "%02x", $0) }.joined()
    }

    /// RFC 3339 timestamp used in `X-Apple-I-Client-Time`.
    public static func iso8601UTC(from date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }

    /// Normalizes the routing info field, which v3 servers send as a number.
    public static func routingInfo(from values: [String: Any]) -> String {
        (values["X-Apple-I-MD-RINFO"] as? String)
            ?? (values["X-Apple-I-MD-RINFO"] as? NSNumber)?.stringValue
            ?? defaultRoutingInfo
    }

    static func jsonObject(from data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func propertyList(from data: Data) throws -> [String: Any] {
        let trimmed = String(decoding: data.prefix(64), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        var candidate = data
        if trimmed.hasPrefix("<dict") {
            var wrapped = Data("<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\">".utf8)
            wrapped.append(data)
            wrapped.append(Data("</plist>".utf8))
            candidate = wrapped
        }
        if let plist = try? PropertyListSerialization.propertyList(from: candidate, format: nil) as? [String: Any] {
            return plist
        }
        if let json = jsonObject(from: data) {
            return json
        }
        throw KagiError.unavailable("Received an unreadable response payload from Apple.")
    }

    static func sendJSON(_ values: [String: String], to task: URLSessionWebSocketTask) async throws {
        let data = try JSONSerialization.data(withJSONObject: values)
        guard let text = String(data: data, encoding: .utf8) else {
            throw KagiError.invalidInput("Unable to serialize WebSocket JSON frame.")
        }
        try await task.send(.string(text))
    }

    static func receiveJSON(from task: URLSessionWebSocketTask) async throws -> [String: Any] {
        let message = try await task.receive()
        let data: Data
        switch message {
        case .string(let text):
            data = Data(text.utf8)
        case .data(let raw):
            data = raw
        @unknown default:
            data = Data()
        }
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw KagiError.unavailable("Received malformed JSON from the Anisette WebSocket.")
        }
        return json
    }
}
