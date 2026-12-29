//
//  AnisetteGenerator.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import CommonCrypto
import CryptoKit
import Foundation

/// Modular Anisette v3 machine-identity generation shared by every Free Apple ID flow.
///
/// The generator owns the machine `identifier`, the provisioned `adi_pb` state, and the
/// per-request one-time password derived from those values, so `AppleIDSigningService`
/// only has to attach the resulting headers to Apple requests.
public struct AnisetteGenerator: Sendable {
    /// Header set plus the persisted provisioning record after generation.
    public struct Output: Sendable, Equatable {
        public var bundle: AnisetteHeaderBundle
        public var record: AnisetteProvisioningRecord
        /// The endpoint that actually produced this identity and header bundle.
        /// This differs from the user's "Auto" selection when failover succeeds.
        public var serverURL: URL?

        public init(
            bundle: AnisetteHeaderBundle,
            record: AnisetteProvisioningRecord,
            serverURL: URL? = nil
        ) {
            self.bundle = bundle
            self.record = record
            self.serverURL = serverURL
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

    public static let defaultServerURL = AnisetteServerCatalog.defaultURL
    /// The release catalog URL is owner-configured in the signed app Info.plist.
    /// It is unavailable unless at least one valid owner-pinned Ed25519 key is
    /// also present. No endpoint or trust key is supplied by downloaded data.
    public static let serverManifestInfoPlistKey = "KagiStoreAnisetteCatalogURL"
    public static var serverManifestURL: URL? {
        serverManifestURL(
            from: Bundle.main.infoDictionary,
            trustedPublicKeys: AnisetteCatalogTrust.trustedPublicKeys)
    }

    public static func serverManifestURL(
        from infoDictionary: [String: Any]?,
        trustedPublicKeys: [String: Data]
    ) -> URL? {
        guard !trustedPublicKeys.isEmpty,
            let raw = infoDictionary?[serverManifestInfoPlistKey] as? String,
            let components = URLComponents(string: raw),
            components.scheme?.lowercased() == "https",
            components.host?.isEmpty == false,
            components.user == nil,
            components.password == nil,
            components.query == nil,
            components.fragment == nil
        else { return nil }
        return components.url
    }
    public static let defaultRoutingInfo = "17106176"
    public static let fallbackClientInfo =
        "<MacBookPro13,3> <Mac OS X;10.12.6;16G29> "
        + "<com.apple.AuthKit/1 (com.apple.akd/1.0)>"
    public static let fallbackUserAgent = "akd/1.0 CFNetwork/811.5.4 Darwin/16.7.0"

    let transport: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    private let provisioningSocket: any AnisetteProvisioningSocket
    let requestTimeout: TimeInterval
    let endpointManifestURL: URL?
    let usesDefaultTransport: Bool

    public init(
        requestTimeout: TimeInterval = 30,
        transport: (@Sendable (URLRequest) async throws -> (Data, HTTPURLResponse))? = nil,
        manifestURL: URL? = nil
    ) {
        let boundedTimeout = max(1, requestTimeout)
        self.requestTimeout = boundedTimeout
        endpointManifestURL = manifestURL ?? Self.serverManifestURL
        usesDefaultTransport = transport == nil
        self.transport =
            transport ?? { request in
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    throw AppleIDServiceError.unavailable("The Anisette server returned a non-HTTP response.")
                }
                return (data, http)
            }
        provisioningSocket = URLSessionAnisetteProvisioningSocket()
    }

    init(
        requestTimeout: TimeInterval = 30,
        transport: @escaping @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse),
        provisioningSocket: any AnisetteProvisioningSocket,
        manifestURL: URL? = nil
    ) {
        self.requestTimeout = max(1, requestTimeout)
        endpointManifestURL = manifestURL ?? Self.serverManifestURL
        usesDefaultTransport = false
        self.transport = transport
        self.provisioningSocket = provisioningSocket
    }

    /// Builds the 16-byte machine identifier, reusing a persisted record when possible.
    public func machineIdentifier(from record: AnisetteProvisioningRecord?) -> Data {
        if let record,
            let decoded = Data(base64Encoded: record.identifierBase64),
            decoded.count == 16
        {
            return decoded
        }
        return Self.randomIdentifierBytes()
    }

    struct ClientInfo {
        let clientInfo: String
        let userAgent: String
    }

    /// Requests Anisette v3 headers, provisioning a machine identity on first use.
    public func headers(
        serverURL: URL,
        existingRecord: AnisetteProvisioningRecord? = nil,
        deviceName: String? = nil,
        existingRecordsByServer: [String: AnisetteProvisioningRecord] = [:]
    ) async throws -> Output {
        let selection = serverURL.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines)
        let endpoint = AnisetteServerCatalog.canonicalServerURL(selection) ?? serverURL
        if ["", "auto", "default"].contains(selection.lowercased()) {
            return try await headersFromCandidates(
                selection: selection,
                deviceName: deviceName,
                existingRecordsByServer: existingRecordsByServer
            )
        }
        guard let baseURL = Self.normalizedBaseURL(endpoint) else {
            throw GenerationError.invalidServerURL
        }
        let identifier = machineIdentifier(from: existingRecord)
        let deviceID = Self.deviceIdentifier(from: identifier)
        let localUserID = Self.localUserID(from: identifier)
        let clientTime = Self.iso8601UTC(from: .now)
        if let clientInfo = try await clientInfo(for: baseURL) {
            let context = AnisetteV3Context(
                baseURL: baseURL,
                clientInfo: clientInfo,
                identifier: identifier,
                deviceID: deviceID,
                localUserID: localUserID,
                clientTime: clientTime,
                existingRecord: existingRecord
            )
            return try await makeV3Output(context)
        }
        return try await makeLegacyOutput(
            baseURL: baseURL,
            identifier: identifier,
            deviceID: deviceID,
            localUserID: localUserID,
            clientTime: clientTime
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

    // The Apple two-phase machine provisioning handshake is intentionally kept cohesive.
    // swiftlint:disable function_body_length
    // These explicit inputs mirror the two provisioning endpoints and socket exchange.
    // swiftlint:disable:next function_parameter_count
    func provisionMachine(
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
            "X-Apple-I-TimeZone": "UTC",
        ]
        guard let lookupURL = URL(string: "https://gsa.apple.com/grandslam/GsService2/lookup") else {
            throw GenerationError.invalidServerURL
        }
        let bag = try await request(url: lookupURL, method: "GET", headers: lookupHeaders)
        guard (200..<300).contains(bag.response.statusCode) else {
            throw AppleIDServiceError.unavailable("Apple GrandSlam lookup returned HTTP \(bag.response.statusCode).")
        }
        let bagPlist = try Self.propertyList(from: bag.data)
        guard let urls = bagPlist["urls"] as? [String: String],
            let startURLString = urls["midStartProvisioning"],
            let finishURLString = urls["midFinishProvisioning"],
            let startURL = Self.secureHTTPSURL(startURLString),
            let finishURL = Self.secureHTTPSURL(finishURLString)
        else {
            throw AppleIDServiceError.unavailable("Apple provisioning endpoints were missing from GrandSlam lookup.")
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
            throw AppleIDServiceError.unavailable("Apple midStartProvisioning returned HTTP \(start.response.statusCode).")
        }
        let startPlist = try Self.propertyList(from: start.data)
        guard let startResponse = startPlist["Response"] as? [String: Any],
            let spim = startResponse["spim"] as? String,
            !spim.isEmpty
        else {
            throw AppleIDServiceError.unavailable("Apple midStartProvisioning did not return a provisioning challenge.")
        }

        guard let baseURL = URL(string: baseURLString),
            var components = Self.endpointURL("v3/provisioning_session", under: baseURL)
                .flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false) })
        else {
            throw GenerationError.invalidServerURL
        }
        components.scheme = baseURL.scheme?.lowercased() == "http" ? "ws" : "wss"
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
                throw AppleIDServiceError.unavailable("Apple midFinishProvisioning returned HTTP \(finish.response.statusCode).")
            }
            let finishPlist = try Self.propertyList(from: finish.data)
            guard let finishResponse = finishPlist["Response"] as? [String: Any],
                let ptm = finishResponse["ptm"] as? String,
                !ptm.isEmpty,
                let tk = finishResponse["tk"] as? String,
                !tk.isEmpty
            else {
                throw AppleIDServiceError.unavailable("Apple midFinishProvisioning rejected the provisioning session.")
            }
            return (ptm, tk)
        }
        guard !adiPB.isEmpty else { throw GenerationError.provisioningStateMissing }
        return adiPB
    }
    // swiftlint:enable function_body_length

    /// Names the step of a header generation that a request belongs to. One generation makes two
    /// requests (the server's client info, then its machine headers) and the live console prints
    /// only the summary text, so every step carries its own name.
    static func routeLabel(_ path: String) -> String {
        let normalized = path.lowercased()
        if normalized.hasSuffix("/v3/client_info") { return "client-info" }
        if normalized.hasSuffix("/v3/get_headers") { return "get-headers" }
        if normalized.contains("/v3/") { return "v3" }
        if normalized.hasSuffix("/lookup") { return "provisioning-lookup" }
        if normalized.contains("provision") {
            if normalized.contains("start") { return "provisioning-start" }
            if normalized.contains("finish") { return "provisioning-finish" }
            return "provisioning"
        }
        return "legacy"
    }

    static func isAppleServiceHost(_ host: String) -> Bool {
        let normalized = host.lowercased()
        return normalized == "apple.com" || normalized.hasSuffix(".apple.com")
    }

    func request(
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
        let route = Self.routeLabel(url.path)
        let host = url.host ?? "unknown"
        NSLog("Anisette \(route) request started (\(method)) for \(host).")
        do {
            let (data, response) = try await transport(request)
            if (200..<300).contains(response.statusCode) {
                NSLog("Anisette \(route) request returned HTTP \(response.statusCode) (\(data.count) bytes).")
            } else {
                NSLog("Anisette \(route) request returned HTTP \(response.statusCode).")
            }
            return (data, response)
        } catch {
            let nsError = error as NSError
            NSLog("Anisette \(route) request failed: \(nsError.domain) (\(nsError.code)).")
            if let urlError = error as? URLError,
                !Self.isAppleServiceHost(host)
            {
                throw AnisetteServerTransportError(urlErrorCode: urlError.code.rawValue)
            }
            throw error
        }
    }
}
