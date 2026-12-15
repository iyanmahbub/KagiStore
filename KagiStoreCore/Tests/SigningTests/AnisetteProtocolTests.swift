// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import Signing

final class AnisetteProtocolTests: XCTestCase {
    func testMultiFileCredentialPairingIgnoresExtensionCase() throws {
        let identity = URL(fileURLWithPath: "/tmp/dev.P12")
        let profile = URL(fileURLWithPath: "/tmp/dev.MOBILEPROVISION")
        let pair = try CredentialFilePairing.pair(from: [profile, identity])
        XCTAssertEqual(pair.identity, identity)
        XCTAssertEqual(pair.profile, profile)
    }

    func test2026ServerDefaultsAndLegacyEndpointMigrations() {
        let expected = [
            "https://ani.iloader.app",
            "https://mac-ani.jkcoxson.com",
            "https://new.ani.sidestore.io"
        ]
        XCTAssertEqual(AnisetteServerCatalog.defaultURLString, expected[0])
        XCTAssertEqual(AnisetteServerCatalog.serverURLStrings, expected)
        XCTAssertEqual(AnisetteServerCatalog.defaultURL.absoluteString, expected[0])
        XCTAssertEqual(AnisetteGenerator.defaultServerURL.absoluteString, expected[0])
        XCTAssertEqual(AnisetteServerCatalog.resolvedURL(forSelection: nil)?.absoluteString, expected[0])
        XCTAssertEqual(AnisetteServerCatalog.resolvedURL(forSelection: "auto")?.absoluteString, expected[0])
        for selection in [nil, "", " AUTO ", "aUtO"] {
            XCTAssertEqual(
                AnisetteServerCatalog.candidateURLs(forSelection: selection).map(\.absoluteString),
                AnisetteServerCatalog.serverURLStrings
            )
        }
        XCTAssertEqual(AnisetteServerCatalog.resolvedURL(forSelection: "")?.absoluteString, expected[0])
        XCTAssertEqual(AnisetteServerCatalog.resolvedURL(forSelection: "jkcoxson")?.absoluteString, expected[1])
        XCTAssertEqual(
            AnisetteServerCatalog.canonicalServerURL("https://iloader.app")?.absoluteString,
            expected[0]
        )
        XCTAssertEqual(
            AnisetteServerCatalog.canonicalServerURL("https://jkcoxson.com")?.absoluteString,
            expected[1]
        )
        XCTAssertEqual(
            AnisetteServerCatalog.canonicalServerURL("https://sidestore.io")?.absoluteString,
            expected[2]
        )
        XCTAssertEqual(
            AnisetteServerCatalog.canonicalServerURL("  https://iloader.app  ")?.absoluteString,
            expected[0]
        )
        XCTAssertEqual(
            AnisetteServerCatalog.candidateURLs(forSelection: "https://jkcoxson.com"),
            [URL(string: expected[1])].compactMap { $0 }
        )
        XCTAssertEqual(
            AnisetteServerCatalog.canonicalServerURL("https://iloader.app/v3")?.absoluteString,
            "https://ani.iloader.app/v3"
        )
        XCTAssertNil(AnisetteServerCatalog.validatedServerURL("http://iloader.app"))
        XCTAssertNil(AnisetteServerCatalog.validatedServerURL("https:///missing-host"))
    }

    func testMacEndpointCircuitBreakerFailsOverAndReopensAfterSixtySeconds() async throws {
        let breaker = AnisetteServerCircuitBreaker(cooldown: 60)
        let first = try XCTUnwrap(URL(string: AnisetteServerCatalog.defaultURLString))
        let second = try XCTUnwrap(URL(string: AnisetteServerCatalog.jkcoxsonURLString))
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let unavailable = AppleIDAuthenticationError(
            httpStatusCode: 401,
            grandSlamCode: nil,
            reason: "unauthorized"
        )

        await breaker.recordFailure(unavailable, for: first, now: start)

        let firstCoolingDown = await breaker.canAttempt(first, now: start.addingTimeInterval(59))
        let secondAvailable = await breaker.canAttempt(second, now: start)
        let firstRecovered = await breaker.canAttempt(first, now: start.addingTimeInterval(60))
        XCTAssertFalse(firstCoolingDown)
        XCTAssertTrue(secondAvailable)
        XCTAssertTrue(firstRecovered)
        XCTAssertTrue(AnisetteServerCircuitBreaker.isCircuitBreakingFailure(URLError(.timedOut)))
        XCTAssertTrue(AnisetteServerCircuitBreaker.isCircuitBreakingFailure(
            AppleIDAuthenticationError(httpStatusCode: 401, grandSlamCode: nil, reason: nil)
        ))
        XCTAssertFalse(AnisetteServerCircuitBreaker.isCircuitBreakingFailure(
            AppleIDAuthenticationError(httpStatusCode: 500, grandSlamCode: nil, reason: nil)
        ))
        XCTAssertTrue(AnisetteServerCatalog.serverURLStrings.contains("https://new.ani.sidestore.io"))
    }

    func testQRServerURLValidationAllowsLANHTTPButRejectsPublicHTTP() throws {
        XCTAssertEqual(
            AnisetteServerCatalog.validatedServerURL("http://192.168.1.40:8080/anisette")?.absoluteString,
            "http://192.168.1.40:8080/anisette"
        )
        XCTAssertEqual(
            AnisetteServerCatalog.validatedServerURL("http://anisette-box.local:8080")?.host,
            "anisette-box.local"
        )
        XCTAssertNotNil(AnisetteServerCatalog.validatedServerURL("http://[::1]:8080"))
        XCTAssertNil(AnisetteServerCatalog.validatedServerURL("http://public.example.test"))
        XCTAssertNil(AnisetteServerCatalog.validatedServerURL("http://user:pass@192.168.1.40"))
    }

    func testV3UsesServerMatchedClientMetadataAndGetHeadersEndpoint() async throws {
        let transport = AnisetteHTTPFixture(mode: .v3)
        let generator = AnisetteGenerator(transport: { request in
            try await transport.response(for: request)
        })
        let record = AnisetteProvisioningRecord(
            identifierBase64: Data(repeating: 0x31, count: 16).base64EncodedString(),
            adiPBBase64: Data("provisioned-machine".utf8).base64EncodedString()
        )
        let serverURL = try XCTUnwrap(URL(string: "https://anisette.example.test"))

        let output = try await generator.headers(serverURL: serverURL, existingRecord: record)
        let requests = await transport.requests

        XCTAssertEqual(output.bundle.clientInfo, AnisetteHTTPFixture.clientInfo)
        XCTAssertEqual(output.bundle.userAgent, AnisetteHTTPFixture.userAgent)
        XCTAssertEqual(output.bundle.headers["X-Apple-I-MD"], "one-time-password")
        XCTAssertEqual(output.bundle.headers["X-Apple-I-MD-M"], "machine-data")
        XCTAssertEqual(output.record, record)
        XCTAssertEqual(requests.map { $0.url?.path }, ["/v3/client_info", "/v3/get_headers"])
        XCTAssertEqual(requests.last?.httpMethod, "POST")
        let requestBody = try XCTUnwrap(requests.last?.httpBody)
        let payload = try XCTUnwrap(try JSONSerialization.jsonObject(with: requestBody) as? [String: String])
        XCTAssertEqual(payload["identifier"], record.identifierBase64)
        XCTAssertEqual(payload["adi_pb"], record.adiPBBase64)
    }

    func testV3FirstUseRunsAppleProvisioningAndPersistsTheReturnedADIPB() async throws {
        let transport = AnisetteProvisioningHTTPFixture()
        let adiPB = Data("newly-provisioned-machine".utf8)
        let socket = ProvisioningSocketFixture(adiPB: adiPB)
        let generator = AnisetteGenerator(
            transport: { request in try await transport.response(for: request) },
            provisioningSocket: socket
        )
        let identifier = Data(repeating: 0x52, count: 16)
        let existingRecord = AnisetteProvisioningRecord(identifierBase64: identifier.base64EncodedString())
        let serverURL = try XCTUnwrap(URL(string: "https://anisette.example.test"))

        let output = try await generator.headers(serverURL: serverURL, existingRecord: existingRecord)
        let requests = await transport.requests
        let socketCall = await socket.lastCall

        XCTAssertEqual(output.record.identifierBase64, identifier.base64EncodedString())
        XCTAssertEqual(output.record.adiPBBase64, adiPB.base64EncodedString())
        XCTAssertEqual(output.bundle.headers["X-Apple-I-MD"], "provisioned-one-time-password")
        XCTAssertEqual(requests.map { $0.url?.path }, [
            "/v3/client_info",
            "/grandslam/GsService2/lookup",
            "/grandslam/GsService2/midStartProvisioning",
            "/grandslam/GsService2/midFinishProvisioning",
            "/v3/get_headers"
        ])
        let startRequest = try XCTUnwrap(
            requests.first { $0.url?.path == "/grandslam/GsService2/midStartProvisioning" }
        )
        let finishRequestHTTP = try XCTUnwrap(
            requests.first { $0.url?.path == "/grandslam/GsService2/midFinishProvisioning" }
        )
        XCTAssertEqual(startRequest.httpMethod, "POST")
        XCTAssertEqual(finishRequestHTTP.httpMethod, "POST")
        let finishBody = try XCTUnwrap(finishRequestHTTP.httpBody)
        let finishRequest = try XCTUnwrap(AnisetteGenerator.propertyList(from: finishBody)["Request"] as? [String: Any])
        XCTAssertEqual(finishRequest["cpim"] as? String, "client-provisioning-data")
        XCTAssertEqual(socketCall?.url.absoluteString, "wss://anisette.example.test/v3/provisioning_session")
        XCTAssertEqual(socketCall?.identifierBase64, identifier.base64EncodedString())
        XCTAssertEqual(socketCall?.startProvisioningData, "start-provisioning-data")
        XCTAssertEqual(socketCall?.requestTimeout, 30)
        XCTAssertEqual(socketCall?.finishPTM, "finish-provisioning-ptm")
        XCTAssertEqual(socketCall?.finishTK, "finish-provisioning-token")
    }

    func testConfiguredTimeoutReachesProvisioningHTTPAndSocketRequests() async throws {
        let transport = AnisetteProvisioningHTTPFixture()
        let socket = ProvisioningSocketFixture(adiPB: Data("configured-machine-state".utf8))
        let generator = AnisetteGenerator(
            requestTimeout: 12,
            transport: { request in try await transport.response(for: request) },
            provisioningSocket: socket
        )
        let record = AnisetteProvisioningRecord(
            identifierBase64: Data(repeating: 0x53, count: 16).base64EncodedString()
        )
        let serverURL = try XCTUnwrap(URL(string: "https://anisette.example.test"))

        _ = try await generator.headers(serverURL: serverURL, existingRecord: record)

        let requests = await transport.requests
        let socketCall = await socket.lastCall
        XCTAssertEqual(requests.map(\.timeoutInterval), Array(repeating: 12, count: requests.count))
        XCTAssertEqual(socketCall?.requestTimeout, 12)
    }

    func testInvalidStoredIdentifierDoesNotReuseItsADIPB() async throws {
        let transport = AnisetteProvisioningHTTPFixture()
        let newADIPB = Data("replacement-machine-state".utf8)
        let socket = ProvisioningSocketFixture(adiPB: newADIPB)
        let generator = AnisetteGenerator(
            transport: { request in try await transport.response(for: request) },
            provisioningSocket: socket
        )
        let staleRecord = AnisetteProvisioningRecord(
            identifierBase64: Data("short".utf8).base64EncodedString(),
            adiPBBase64: Data("stale-machine-state".utf8).base64EncodedString()
        )
        let serverURL = try XCTUnwrap(URL(string: "https://anisette.example.test"))

        let output = try await generator.headers(serverURL: serverURL, existingRecord: staleRecord)
        let requests = await transport.requests
        let socketCall = await socket.lastCall

        XCTAssertEqual(output.record.adiPBBase64, newADIPB.base64EncodedString())
        XCTAssertNotEqual(output.record.identifierBase64, staleRecord.identifierBase64)
        XCTAssertEqual(socketCall?.identifierBase64, output.record.identifierBase64)
        XCTAssertTrue(requests.contains { $0.url?.path == "/grandslam/GsService2/midStartProvisioning" })
    }

    func testConfiguredTimeoutIsAppliedToAnisetteRequests() async throws {
        let transport = AnisetteHTTPFixture(mode: .v3)
        let generator = AnisetteGenerator(requestTimeout: 12, transport: { request in
            try await transport.response(for: request)
        })
        let record = AnisetteProvisioningRecord(
            identifierBase64: Data(repeating: 0x44, count: 16).base64EncodedString(),
            adiPBBase64: Data("provisioned-machine".utf8).base64EncodedString()
        )
        let serverURL = try XCTUnwrap(URL(string: "https://anisette.example.test"))

        _ = try await generator.headers(serverURL: serverURL, existingRecord: record)

        let requests = await transport.requests
        XCTAssertEqual(requests.map(\.timeoutInterval), [12, 12])
    }

    func testV1FallbackKeepsItsMatchingClientInfoAndUserAgent() async throws {
        let transport = AnisetteHTTPFixture(mode: .v1)
        let generator = AnisetteGenerator(transport: { request in
            try await transport.response(for: request)
        })
        let serverURL = try XCTUnwrap(URL(string: "https://legacy.example.test/"))

        let output = try await generator.headers(serverURL: serverURL)
        let requests = await transport.requests

        XCTAssertEqual(output.bundle.clientInfo, AnisetteHTTPFixture.legacyClientInfo)
        XCTAssertEqual(output.bundle.userAgent, AnisetteHTTPFixture.legacyUserAgent)
        XCTAssertEqual(output.bundle.headers["X-Apple-I-MD"], "legacy-password")
        XCTAssertEqual(output.bundle.headers["X-Apple-I-MD-M"], "legacy-machine")
        XCTAssertNil(output.record.adiPBBase64)
        XCTAssertEqual(
            requests.map { request in
                guard let path = request.url?.path, !path.isEmpty else { return "/" }
                return path
            },
            ["/v3/client_info", "/"]
        )
    }

    func testClientInfoFallbackOccursOnlyWhenV3EndpointIsUnsupported() async throws {
        for statusCode in [401, 500, 503] {
            let transport = AnisetteFailureHTTPFixture(statusCode: statusCode)
            let generator = AnisetteGenerator(transport: { request in
                try await transport.response(for: request)
            })
            let server = try XCTUnwrap(URL(string: "https://status-\(statusCode).example.test"))

            do {
                _ = try await generator.headers(serverURL: server)
                XCTFail("Expected HTTP \(statusCode) to fail rather than fall back to v1.")
            } catch let error as AppleIDAuthenticationError {
                XCTAssertEqual(error.httpStatusCode, Optional(statusCode))
            }
            let requests = await transport.requests
            XCTAssertEqual(requests.map { $0.url?.path }, ["/v3/client_info"])
        }
    }

    func testLocalLANHTTPServerCanGenerateV3Headers() async throws {
        let transport = AnisetteHTTPFixture(mode: .v3)
        let generator = AnisetteGenerator(transport: { request in
            try await transport.response(for: request)
        })
        let server = try XCTUnwrap(URL(string: "http://192.168.1.20:8080/anisette"))
        let record = AnisetteProvisioningRecord(
            identifierBase64: Data(repeating: 0x33, count: 16).base64EncodedString(),
            adiPBBase64: Data("local-machine".utf8).base64EncodedString()
        )

        _ = try await generator.headers(serverURL: server, existingRecord: record)

        let requests = await transport.requests
        XCTAssertEqual(requests.map { $0.url?.scheme }, ["http", "http"])
        XCTAssertEqual(requests.map { $0.url?.path }, ["/anisette/v3/client_info", "/anisette/v3/get_headers"])
    }

    func testRejectsNonHTTPSAnisetteURLsBeforeSendingRequests() async throws {
        let transport = AnisetteHTTPFixture(mode: .v3)
        let generator = AnisetteGenerator(transport: { request in
            try await transport.response(for: request)
        })
        let invalidURLs = [
            URL(fileURLWithPath: "/tmp/anisette"),
            try XCTUnwrap(URL(string: "http://anisette.example.test"))
        ]

        for url in invalidURLs {
            do {
                _ = try await generator.headers(serverURL: url)
                XCTFail("Only HTTPS Anisette server URLs are accepted.")
            } catch {
                XCTAssertEqual(error as? AnisetteGenerator.GenerationError, .invalidServerURL)
            }
        }
        let requests = await transport.requests
        XCTAssertTrue(requests.isEmpty)
    }
}

private struct ProvisioningSocketCall: Sendable {
    let url: URL
    let identifierBase64: String
    let startProvisioningData: String
    let requestTimeout: TimeInterval
    let finishPTM: String
    let finishTK: String
}

private actor ProvisioningSocketFixture: AnisetteProvisioningSocket {
    private let adiPB: Data
    private(set) var lastCall: ProvisioningSocketCall?

    init(adiPB: Data) {
        self.adiPB = adiPB
    }

    func provision(
        at socketURL: URL,
        identifierBase64: String,
        startProvisioningData: String,
        requestTimeout: TimeInterval,
        finishProvisioning: @escaping @Sendable (String) async throws -> (ptm: String, tk: String)
    ) async throws -> Data {
        let finish = try await finishProvisioning("client-provisioning-data")
        lastCall = ProvisioningSocketCall(
            url: socketURL,
            identifierBase64: identifierBase64,
            startProvisioningData: startProvisioningData,
            requestTimeout: requestTimeout,
            finishPTM: finish.ptm,
            finishTK: finish.tk
        )
        return adiPB
    }
}

private actor AnisetteProvisioningHTTPFixture {
    private(set) var requests: [URLRequest] = []

    func response(for request: URLRequest) throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let path = request.url?.path ?? ""
        let statusCode: Int
        let responseData: Data
        switch path {
        case "/v3/client_info":
            statusCode = 200
            responseData = try JSONSerialization.data(withJSONObject: [
                "client_info": AnisetteHTTPFixture.clientInfo,
                "user_agent": AnisetteHTTPFixture.userAgent
            ])
        case "/grandslam/GsService2/lookup":
            statusCode = 200
            responseData = try plist([
                "urls": [
                    "midStartProvisioning": "https://gsa.apple.com/grandslam/GsService2/midStartProvisioning",
                    "midFinishProvisioning": "https://gsa.apple.com/grandslam/GsService2/midFinishProvisioning"
                ]
            ])
        case "/grandslam/GsService2/midStartProvisioning":
            statusCode = 200
            responseData = try plist(["Response": ["spim": "start-provisioning-data"]])
        case "/grandslam/GsService2/midFinishProvisioning":
            statusCode = 200
            responseData = try plist(["Response": [
                "ptm": "finish-provisioning-ptm",
                "tk": "finish-provisioning-token"
            ]])
        case "/v3/get_headers":
            statusCode = 200
            responseData = try JSONSerialization.data(withJSONObject: [
                "result": "Headers",
                "X-Apple-I-MD": "provisioned-one-time-password",
                "X-Apple-I-MD-M": "provisioned-machine-data"
            ])
        default:
            statusCode = 404
            responseData = try JSONSerialization.data(withJSONObject: ["error": "unexpected path"])
        }
        guard let url = request.url,
              let response = HTTPURLResponse(
                url: url,
                statusCode: statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/xml"]
              ) else {
            throw NSError(domain: "AnisetteProvisioningHTTPFixture", code: 1)
        }
        return (responseData, response)
    }

    private func plist(_ value: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0)
    }
}

private actor AnisetteFailureHTTPFixture {
    let statusCode: Int
    private(set) var requests: [URLRequest] = []

    init(statusCode: Int) {
        self.statusCode = statusCode
    }

    func response(for request: URLRequest) throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let body = try JSONSerialization.data(withJSONObject: ["error": "server failure"])
        guard let url = request.url,
              let response = HTTPURLResponse(
                url: url,
                statusCode: statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
              ) else {
            throw NSError(domain: "AnisetteFailureHTTPFixture", code: 1)
        }
        return (body, response)
    }
}

private enum AnisetteHTTPFixtureMode {
    case v1
    case v3
}

private actor AnisetteHTTPFixture {
    static let clientInfo = "<MacBookPro18,3> <Mac OS X;15.1;24B83> <com.apple.AuthKit/1 (com.apple.dt.Xcode/27.0)>"
    static let userAgent = "Xcode/27.0 CFNetwork/3860.500.111.2.2 Darwin/25.2.0"
    static let legacyClientInfo = "<MacBookPro13,3> <Mac OS X;10.12.6;16G29> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"
    static let legacyUserAgent = "akd/1.0 CFNetwork/811.5.4 Darwin/16.7.0"

    private let mode: AnisetteHTTPFixtureMode
    private(set) var requests: [URLRequest] = []

    init(mode: AnisetteHTTPFixtureMode) {
        self.mode = mode
    }

    func response(for request: URLRequest) throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let rawPath = request.url?.path ?? ""
        let v3Route = ["/v3/client_info", "/v3/get_headers"].first(where: rawPath.hasSuffix)
        let path = v3Route ?? (rawPath.isEmpty ? "/" : rawPath)
        let statusCode: Int
        let payload: [String: Any]
        switch (mode, path) {
        case (.v3, "/v3/client_info"):
            statusCode = 200
            payload = ["client_info": Self.clientInfo, "user_agent": Self.userAgent]
        case (.v3, "/v3/get_headers"):
            statusCode = 200
            payload = [
                "result": "Headers",
                "X-Apple-I-MD": "one-time-password",
                "X-Apple-I-MD-M": "machine-data",
                "X-Apple-I-MD-RINFO": 17_106_176
            ]
        case (.v1, "/v3/client_info"):
            statusCode = 404
            payload = ["error": "unknown route"]
        case (.v1, "/"):
            statusCode = 200
            payload = [
                "X-Apple-I-MD": "legacy-password",
                "X-Apple-I-MD-M": "legacy-machine",
                "X-MMe-Client-Info": Self.legacyClientInfo,
                "User-Agent": Self.legacyUserAgent
            ]
        default:
            statusCode = 404
            payload = ["error": "unexpected path"]
        }
        let data = try JSONSerialization.data(withJSONObject: payload)
        guard let response = HTTPURLResponse(
            url: try XCTUnwrap(request.url),
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        ) else {
            throw NSError(domain: "AnisetteHTTPFixture", code: 1)
        }
        return (data, response)
    }
}
