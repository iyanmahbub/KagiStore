//
//  SSRFProtectedHTTPClientTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

final class SSRFProtectedHTTPClientTests: XCTestCase {
    func testPublicIPv4AndIPv6AreAccepted() throws {
        XCTAssertTrue(try PinnedIPAddress(numericAddress: "8.8.8.8").isPublicInternetAddress)
        XCTAssertTrue(try PinnedIPAddress(numericAddress: "2606:4700:4700::1111").isPublicInternetAddress)
        XCTAssertTrue(try PinnedIPAddress(numericAddress: "::ffff:8.8.8.8").isPublicInternetAddress)
    }

    func testPrivateLoopbackLinkLocalMulticastAndUnspecifiedRangesAreRejected() throws {
        let prohibited = [
            "0.0.0.0", "10.0.0.1", "100.100.100.200", "127.0.0.1",
            "169.254.169.254", "172.20.0.1", "192.168.1.1", "224.0.0.1",
            "255.255.255.255", "::", "::1", "fe80::1", "fc00::1", "ff02::1",
            "::ffff:127.0.0.1", "::ffff:169.254.169.254", "2001::1", "2001:1::1",
            "2001:db8::1", "3fff::1", "64:ff9b:1::c0a8:1",
        ]
        for raw in prohibited {
            XCTAssertFalse(try PinnedIPAddress(numericAddress: raw).isPublicInternetAddress, raw)
        }
    }

    func testMixedPublicAndPrivateDNSAnswersFailBeforeConnecting() async throws {
        let resolver = TestPublicDNSResolver(answers: [
            "mixed.example": [try ip("8.8.8.8"), try ip("10.1.2.3")]
        ])
        let transactor = RecordingPinnedTransactor(replies: [.ok(Data("should-not-run".utf8))])
        let client = SSRFProtectedHTTPClient(resolver: resolver, transactor: transactor)

        do {
            _ = try await client.data(for: get("https://mixed.example/feed.json"))
            XCTFail("A mixed DNS answer set must fail closed")
        } catch let error as SSRFNetworkError {
            XCTAssertEqual(error, .mixedPublicAndProhibitedAnswers)
        }
        let connectCount = await transactor.callCount
        XCTAssertEqual(connectCount, 0)
    }

    func testDNSAnswerChangeCannotChangeThePinnedConnectionAddress() async throws {
        let resolver = ChangingDNSResolver(
            first: try ip("1.1.1.1"),
            later: try ip("127.0.0.1"))
        let transactor = RecordingPinnedTransactor(replies: [.ok(Data("accepted".utf8))])
        let client = SSRFProtectedHTTPClient(resolver: resolver, transactor: transactor)

        let (body, response) = try await client.data(for: get("https://rebound.example/feed.json"))

        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(body, Data("accepted".utf8))
        let resolutionCount = await resolver.callCount
        let connectedAddresses = await transactor.connectedAddresses
        XCTAssertEqual(resolutionCount, 1, "the connection uses the answer from its single resolution")
        XCTAssertEqual(connectedAddresses, [try ip("1.1.1.1")])
    }

    func testDNSRebindingBetweenRedirectHopsIsRejectedBeforeSecondConnect() async throws {
        let resolver = ChangingDNSResolver(
            first: try ip("1.1.1.1"), later: try ip("127.0.0.1"))
        let transactor = RecordingPinnedTransactor(replies: [
            .redirect("/second"), .ok(Data("should-not-run".utf8)),
        ])
        let client = SSRFProtectedHTTPClient(resolver: resolver, transactor: transactor)

        do {
            _ = try await client.data(for: get("https://rebound.example/first"))
            XCTFail("Each redirect hop must resolve and revalidate the hostname")
        } catch let error as SSRFNetworkError {
            XCTAssertEqual(error, .prohibitedAddress)
        }
        let resolutionCount = await resolver.callCount
        let connectionCount = await transactor.callCount
        XCTAssertEqual(resolutionCount, 2)
        XCTAssertEqual(connectionCount, 1)
    }

    func testAmbiguousNumericHostnameResolvingToPrivateIPIsRejected() async throws {
        let resolver = TestPublicDNSResolver(answers: ["0x7f.1": [try ip("127.0.0.1")]])
        let transactor = RecordingPinnedTransactor(replies: [.ok(Data())])
        let client = SSRFProtectedHTTPClient(resolver: resolver, transactor: transactor)
        do {
            _ = try await client.data(for: get("https://0x7f.1/feed"))
            XCTFail("Noncanonical numeric hostnames must be checked by resolved address")
        } catch let error as SSRFNetworkError {
            XCTAssertEqual(error, .prohibitedAddress)
        }
        let connectionCount = await transactor.callCount
        XCTAssertEqual(connectionCount, 0)
    }

    func testRedirectToPrivateResolutionIsRejectedAtThatHop() async throws {
        let resolver = TestPublicDNSResolver(answers: [
            "public.example": [try ip("8.8.4.4")],
            "metadata.example": [try ip("169.254.169.254")],
        ])
        let transactor = RecordingPinnedTransactor(replies: [
            .redirect("https://metadata.example/latest/meta-data/")
        ])
        let client = SSRFProtectedHTTPClient(resolver: resolver, transactor: transactor)

        do {
            _ = try await client.data(for: get("https://public.example/feed.json"))
            XCTFail("Redirect target DNS must be independently checked")
        } catch let error as SSRFNetworkError {
            XCTAssertEqual(error, .prohibitedAddress)
        }
        let connectionCount = await transactor.callCount
        let resolutionCount = await resolver.callCount
        XCTAssertEqual(connectionCount, 1)
        XCTAssertEqual(resolutionCount, 2)
    }

    func testRedirectLoopAndHTTPSDowngradeAreRejected() async throws {
        let loopResolver = TestPublicDNSResolver(answers: ["loop.example": [try ip("8.8.8.8")]])
        let loopTransport = RecordingPinnedTransactor(replies: [.redirect("/feed.json")])
        let loopClient = SSRFProtectedHTTPClient(resolver: loopResolver, transactor: loopTransport)
        do {
            _ = try await loopClient.data(for: get("https://loop.example/feed.json"))
            XCTFail("Redirect loops must fail")
        } catch let error as SSRFNetworkError {
            XCTAssertEqual(error, .redirectLoop)
        }
        let loopCallCount = await loopTransport.callCount
        XCTAssertEqual(loopCallCount, 1)

        let downgradeResolver = TestPublicDNSResolver(answers: ["secure.example": [try ip("8.8.8.8")]])
        let downgradeTransport = RecordingPinnedTransactor(replies: [.redirect("http://secure.example/plain")])
        let downgradeClient = SSRFProtectedHTTPClient(resolver: downgradeResolver, transactor: downgradeTransport)
        do {
            _ = try await downgradeClient.data(for: get("https://secure.example/start"))
            XCTFail("HTTPS downgrade must fail")
        } catch let error as SSRFNetworkError {
            XCTAssertEqual(error, .redirectRejected)
        }
    }

    func testCrossOriginRedirectStripsCredentials() async throws {
        let resolver = TestPublicDNSResolver(answers: [
            "source.example": [try ip("8.8.8.8")],
            "cdn.example": [try ip("1.1.1.1")],
        ])
        let transactor = RecordingPinnedTransactor(replies: [
            .redirect("https://cdn.example/package.ipa"),
            .ok(Data("package".utf8)),
        ])
        let client = SSRFProtectedHTTPClient(resolver: resolver, transactor: transactor)
        var request = get("https://source.example/download")
        request.setValue("Bearer test", forHTTPHeaderField: "Authorization")
        request.setValue("session=test", forHTTPHeaderField: "Cookie")
        request.setValue("https://source.example/private", forHTTPHeaderField: "Referer")

        _ = try await client.data(for: request)

        let requests = await transactor.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "Authorization"), "Bearer test")
        XCTAssertNil(requests[1].value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(requests[1].value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(requests[1].value(forHTTPHeaderField: "Referer"))
    }

    func testResolverFailureTimeoutAndCancellationFailClosed() async throws {
        let failureResolver = TestPublicDNSResolver(failure: .resolverFailure)
        let client = SSRFProtectedHTTPClient(
            resolver: failureResolver,
            transactor: RecordingPinnedTransactor(replies: []))
        do {
            _ = try await client.data(for: get("https://failure.example/feed"))
            XCTFail("Resolver failures must fail closed")
        } catch let error as SSRFNetworkError {
            XCTAssertEqual(error, .resolverFailure)
        }

        let timeoutResolver = TestPublicDNSResolver(answers: [:], delay: .seconds(2))
        let timeoutClient = SSRFProtectedHTTPClient(
            resolver: timeoutResolver,
            transactor: RecordingPinnedTransactor(replies: []),
            timeout: .milliseconds(20))
        do {
            _ = try await timeoutClient.data(for: get("https://timeout.example/feed"))
            XCTFail("Resolver timeout must fail closed")
        } catch let error as SSRFNetworkError {
            XCTAssertEqual(error, .connectionTimedOut)
        }

        let slowTransactor = RecordingPinnedTransactor(
            replies: [.ok(Data())], delay: .seconds(3))
        let connectTimeoutClient = SSRFProtectedHTTPClient(
            resolver: TestPublicDNSResolver(answers: ["connect-timeout.example": [try ip("8.8.8.8")]]),
            transactor: slowTransactor,
            timeout: .milliseconds(25))
        do {
            _ = try await connectTimeoutClient.data(for: get("https://connect-timeout.example/feed"))
            XCTFail("A stalled connection must time out")
        } catch let error as SSRFNetworkError {
            XCTAssertEqual(error, .connectionTimedOut)
        }
        let timedOutConnectionCancelled = await slowTransactor.cancellationObserved
        XCTAssertTrue(timedOutConnectionCancelled)

        let cancelTransactor = RecordingPinnedTransactor(
            replies: [.ok(Data())], delay: .seconds(3))
        let cancelClient = SSRFProtectedHTTPClient(
            resolver: TestPublicDNSResolver(answers: ["cancel.example": [try ip("8.8.8.8")]]),
            transactor: cancelTransactor)
        // The request is built first: `get` is a method on the test case, and a
        // task's closure may only capture values that can cross an isolation
        // boundary, which the test case itself cannot.
        let cancellableRequest = get("https://cancel.example/feed")
        let pending = Task { try await cancelClient.data(for: cancellableRequest) }
        for _ in 0..<100 {
            if await cancelTransactor.callCount > 0 { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        let connectionStarted = await cancelTransactor.callCount > 0
        XCTAssertTrue(connectionStarted)
        pending.cancel()
        do {
            _ = try await pending.value
            XCTFail("Cancellation must close the pinned connection")
        } catch {
            XCTAssertTrue(error is CancellationError || error as? SSRFNetworkError == .cancelled)
        }
        let cancelledConnectionObserved = await cancelTransactor.cancellationObserved
        XCTAssertTrue(cancelledConnectionObserved)
    }

    private func get(_ rawURL: String) -> URLRequest {
        URLRequest(url: URL(string: rawURL)!)
    }

    private func ip(_ rawAddress: String) throws -> PinnedIPAddress {
        try PinnedIPAddress(numericAddress: rawAddress)
    }
}

private actor TestPublicDNSResolver: PublicDNSResolving {
    private let answers: [String: [PinnedIPAddress]]
    private let failure: SSRFNetworkError?
    private let delay: Duration
    private(set) var callCount = 0

    init(
        answers: [String: [PinnedIPAddress]] = [:],
        failure: SSRFNetworkError? = nil,
        delay: Duration = .zero
    ) {
        self.answers = answers
        self.failure = failure
        self.delay = delay
    }

    func resolve(host: String) async throws -> [PinnedIPAddress] {
        callCount += 1
        if delay > .zero { try await Task.sleep(for: delay) }
        if let failure { throw failure }
        return answers[host] ?? []
    }
}

private actor ChangingDNSResolver: PublicDNSResolving {
    private let first: PinnedIPAddress
    private let later: PinnedIPAddress
    private(set) var callCount = 0

    init(first: PinnedIPAddress, later: PinnedIPAddress) {
        self.first = first
        self.later = later
    }

    func resolve(host: String) async throws -> [PinnedIPAddress] {
        callCount += 1
        return [callCount == 1 ? first : later]
    }
}

private actor RecordingPinnedTransactor: PinnedHTTPRequestTransacting {
    struct Reply: Sendable {
        let status: Int
        let headers: [String: String]
        let body: Data

        static func ok(_ body: Data) -> Reply {
            Reply(status: 200, headers: ["Content-Length": String(body.count)], body: body)
        }

        static func redirect(_ location: String) -> Reply {
            Reply(status: 302, headers: ["Location": location, "Content-Length": "0"], body: Data())
        }
    }

    private var replies: [Reply]
    private let delay: Duration
    private(set) var requests: [URLRequest] = []
    private(set) var connectedAddresses: [PinnedIPAddress] = []
    private(set) var cancellationObserved = false

    var callCount: Int { requests.count }

    init(replies: [Reply], delay: Duration = .zero) {
        self.replies = replies
        self.delay = delay
    }

    func execute(
        request: URLRequest,
        address: PinnedIPAddress,
        maximumSize: Int64?,
        requireSuccessStatus: Bool,
        onBodyChunk: @escaping @Sendable (Data, Int64, Int64?) -> Void
    ) async throws -> HTTPURLResponse {
        requests.append(request)
        connectedAddresses.append(address)
        if delay > .zero {
            do {
                try await Task.sleep(for: delay)
            } catch is CancellationError {
                cancellationObserved = true
                throw CancellationError()
            }
        }
        guard !replies.isEmpty, let url = request.url else {
            throw SSRFNetworkError.connectionFailure
        }
        let reply = replies.removeFirst()
        if !reply.body.isEmpty,
            !requireSuccessStatus || (200..<300).contains(reply.status) || reply.status == 206
        {
            onBodyChunk(reply.body, Int64(reply.body.count), Int64(reply.body.count))
        }
        return HTTPURLResponse(
            url: url, statusCode: reply.status, httpVersion: "HTTP/1.1",
            headerFields: reply.headers)!
    }
}
