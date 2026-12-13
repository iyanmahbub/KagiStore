// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import XCTest
@testable import Signing

/// One sign-in attempt asks the Anisette server for one identity: one generation, made of two
/// requests (the server's client info, then its machine headers), never two generations.
final class AnisetteSingleFetchTests: XCTestCase {
    private let record = AnisetteProvisioningRecord(
        identifierBase64: Data(repeating: 0x31, count: 16).base64EncodedString(),
        adiPBBase64: Data("provisioned-machine".utf8).base64EncodedString()
    )

    override func setUp() async throws {
        await AnisetteSnapshotCache.shared.invalidateAll()
    }

    override func tearDown() async throws {
        await AnisetteSnapshotCache.shared.invalidateAll()
    }

    private func uniqueServerURL() throws -> URL {
        let suffix = UUID().uuidString.prefix(8).lowercased()
        return try XCTUnwrap(URL(string: "https://anisette-\(suffix).example.test"))
    }

    private func service(using server: RecordingAnisetteServer) -> AppleIDSigningService {
        AppleIDSigningService(anisetteGeneratorFactory: { timeout in
            AnisetteGenerator(requestTimeout: timeout, transport: { request in
                try await server.response(for: request)
            })
        })
    }

    func testOneGenerationIsTwoDistinctlyNamedRequests() async throws {
        let server = RecordingAnisetteServer()
        let serverURL = try uniqueServerURL()

        let output = try await service(using: server)
            .generateAnisetteHeaders(serverURL: serverURL, existingRecord: record)

        let paths = await server.paths
        XCTAssertEqual(paths, ["/v3/client_info", "/v3/get_headers"])
        XCTAssertEqual(paths.map(AnisetteGenerator.routeLabel), ["client-info", "get-headers"])
        XCTAssertEqual(output.bundle.headers["X-Apple-I-MD"], "one-time-password")

        let started = await DiagnosticLogger.shared.snapshot().filter {
            $0.operation == "anisette-request" && $0.stage == "started" && $0.state["host"] == serverURL.host
        }
        XCTAssertEqual(started.map(\.humanSummary), [
            "Anisette client-info request started (GET).",
            "Anisette get-headers request started (POST)."
        ])
    }

    func testASecondCallInsideTheSnapshotWindowMakesNoRequest() async throws {
        let server = RecordingAnisetteServer()
        let serverURL = try uniqueServerURL()
        let signer = service(using: server)

        let first = try await signer.generateAnisetteHeaders(serverURL: serverURL, existingRecord: record)
        let second = try await signer.generateAnisetteHeaders(serverURL: serverURL, existingRecord: record)

        let paths = await server.paths
        XCTAssertEqual(paths, ["/v3/client_info", "/v3/get_headers"])
        XCTAssertEqual(second.bundle, first.bundle)
        XCTAssertEqual(second.updatedRecord, first.updatedRecord)
    }

    func testAProbeAlwaysAsksTheServerAgain() async throws {
        let server = RecordingAnisetteServer()
        let serverURL = try uniqueServerURL()
        let signer = service(using: server)

        _ = try await signer.generateAnisetteHeaders(serverURL: serverURL, existingRecord: record)
        _ = try await signer.generateAnisetteHeaders(
            serverURL: serverURL,
            existingRecord: record,
            allowSnapshotReuse: false
        )

        let paths = await server.paths
        XCTAssertEqual(paths.count, 4)
    }

    func testConcurrentCallersShareOneGeneration() async throws {
        let server = RecordingAnisetteServer(headerDelay: .milliseconds(150))
        let serverURL = try uniqueServerURL()
        let signer = service(using: server)
        let record = self.record

        let bundles = try await withThrowingTaskGroup(
            of: AnisetteHeaderBundle.self,
            returning: [AnisetteHeaderBundle].self
        ) { group in
            for _ in 0..<5 {
                group.addTask {
                    try await signer.generateAnisetteHeaders(serverURL: serverURL, existingRecord: record).bundle
                }
            }
            var collected: [AnisetteHeaderBundle] = []
            for try await bundle in group {
                collected.append(bundle)
            }
            return collected
        }

        let paths = await server.paths
        XCTAssertEqual(paths, ["/v3/client_info", "/v3/get_headers"])
        XCTAssertEqual(bundles.count, 5)
        XCTAssertTrue(bundles.allSatisfy { $0 == bundles[0] })
    }

    func testAFailedGenerationHandsTheTurnToTheNextCaller() async throws {
        let server = RecordingAnisetteServer(failingHeaderRequests: 1)
        let serverURL = try uniqueServerURL()
        let signer = service(using: server)

        do {
            _ = try await signer.generateAnisetteHeaders(serverURL: serverURL, existingRecord: record)
            XCTFail("The first generation must fail.")
        } catch {
            XCTAssertTrue(error is AppleIDAuthenticationError, "\(error)")
        }
        let output = try await signer.generateAnisetteHeaders(serverURL: serverURL, existingRecord: record)

        let paths = await server.paths
        XCTAssertEqual(paths, ["/v3/client_info", "/v3/get_headers", "/v3/client_info", "/v3/get_headers"])
        XCTAssertEqual(output.bundle.headers["X-Apple-I-MD"], "one-time-password")
    }

    func testRouteLabelsNameEachStepOfAGeneration() {
        let expected: [(path: String, label: String)] = [
            ("/v3/client_info", "client-info"),
            ("/v3/get_headers", "get-headers"),
            ("/v3/anything-else", "v3"),
            ("/grandslam/GsService2/lookup", "provisioning-lookup"),
            ("/grandslam/GsService2/midStartProvisioning", "provisioning-start"),
            ("/grandslam/GsService2/midFinishProvisioning", "provisioning-finish"),
            ("/grandslam/MidService/startMachineProvisioning", "provisioning-start"),
            ("/grandslam/MidService/finishMachineProvisioning", "provisioning-finish"),
            ("/", "legacy"),
            ("", "legacy")
        ]

        for entry in expected {
            XCTAssertEqual(AnisetteGenerator.routeLabel(entry.path), entry.label, entry.path)
        }
    }
}

/// A stand-in Anisette v3 server that records the path of every request it receives.
private actor RecordingAnisetteServer {
    private(set) var paths: [String] = []
    private let headerDelay: Duration
    private var failingHeaderRequests: Int

    init(headerDelay: Duration = .zero, failingHeaderRequests: Int = 0) {
        self.headerDelay = headerDelay
        self.failingHeaderRequests = failingHeaderRequests
    }

    func response(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = try XCTUnwrap(request.url)
        paths.append(url.path)
        var statusCode = 200
        var payload: [String: Any] = [:]
        switch url.path {
        case "/v3/client_info":
            payload = [
                "client_info": "<MacBookPro18,3> <Mac OS X;15.1;24B83> <com.apple.AuthKit/1 (com.apple.dt.Xcode/27.0)>",
                "user_agent": "Xcode/27.0 CFNetwork/3860.500.111.2.2 Darwin/25.2.0"
            ]
        case "/v3/get_headers":
            if headerDelay > .zero {
                try await Task.sleep(for: headerDelay)
            }
            if failingHeaderRequests > 0 {
                failingHeaderRequests -= 1
                statusCode = 500
                payload = ["error": "temporary failure"]
            } else {
                payload = [
                    "result": "Headers",
                    "X-Apple-I-MD": "one-time-password",
                    "X-Apple-I-MD-M": "machine-data",
                    "X-Apple-I-MD-RINFO": 17_106_176
                ]
            }
        default:
            statusCode = 404
        }
        let data = try JSONSerialization.data(withJSONObject: payload)
        guard let response = HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        ) else {
            throw NSError(domain: "RecordingAnisetteServer", code: 1)
        }
        return (data, response)
    }
}
