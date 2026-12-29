//
//  SigningPipelineRouterFallbackTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

private actor RouterInvocationCounter {
    private var value = 0
    func increment() { value += 1 }
    func count() -> Int { value }
}

private struct RouterTestAdapter: SigningPipelineAdapter {
    enum Mode: Sendable {
        case unclassifiedFailure
        case preExecutionRejection
        case success
    }

    let backend: SigningPipelineIdentifier
    let priority: Int
    let mode: Mode
    let calls: RouterInvocationCounter
    var capabilities: SigningCapabilities { .baseline }

    func sign(_ request: SigningRequest) async throws -> SigningResult {
        await calls.increment()
        switch mode {
        case .unclassifiedFailure:
            throw StoreError.signingFailed("ambiguous backend failure")
        case .preExecutionRejection:
            throw SigningRunFailure(
                attemptedBackends: [],
                failures: ["capability rejected before execution"])
        case .success:
            return SigningResult(
                outputURL: URL(fileURLWithPath: "/tmp/router-test.ipa"),
                bundleIdentifier: "com.example.router",
                signedImageCount: 1,
                profileUUID: "profile",
                duration: 0)
        }
    }
}

final class SigningPipelineRouterFallbackTests: XCTestCase {
    func testUnclassifiedFailureNeverStartsAnotherWriter() async {
        let firstCalls = RouterInvocationCounter()
        let secondCalls = RouterInvocationCounter()
        let router = SigningPipelineRouter(adapters: [
            RouterTestAdapter(
                backend: .native, priority: 2, mode: .unclassifiedFailure, calls: firstCalls),
            RouterTestAdapter(
                backend: .standard, priority: 1, mode: .success, calls: secondCalls),
        ])
        do {
            _ = try await router.sign(
                try Self.requestFixture(), requiring: .baseline, allowFallback: true)
            XCTFail("Unknown execution state must be terminal")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("ambiguous backend failure"))
        }
        let first = await firstCalls.count()
        let second = await secondCalls.count()
        XCTAssertEqual(first, 1)
        XCTAssertEqual(second, 0)
    }

    func testExplicitPreExecutionRejectionMaySelectNextCapableBackend() async throws {
        let firstCalls = RouterInvocationCounter()
        let secondCalls = RouterInvocationCounter()
        let router = SigningPipelineRouter(adapters: [
            RouterTestAdapter(
                backend: .native, priority: 2, mode: .preExecutionRejection, calls: firstCalls),
            RouterTestAdapter(
                backend: .standard, priority: 1, mode: .success, calls: secondCalls),
        ])
        let result = try await router.sign(
            Self.requestFixture(), requiring: .baseline, allowFallback: true)
        XCTAssertEqual(result.bundleIdentifier, "com.example.router")
        let first = await firstCalls.count()
        let second = await secondCalls.count()
        XCTAssertEqual(first, 1)
        XCTAssertEqual(second, 1)
    }

    private static func requestFixture() throws -> SigningRequest {
        let fixtureURL = try TestFixtures.pkcs12URL(in: Bundle(for: Self.self))
        let identity = try PKCS12Identity.importFrom(
            Data(contentsOf: fixtureURL), password: TestFixtures.pkcs12Password)
        let team = identity.teamIdentifier ?? "TEAM123456"
        let entitlements: [String: Any] = [
            "application-identifier": "\(team).com.example.router",
            "com.apple.developer.team-identifier": team,
        ]
        let entitlementsData = try PropertyListSerialization.data(
            fromPropertyList: entitlements, format: .binary, options: 0)
        let profile = ProvisioningProfile(
            name: "Router test profile",
            uuid: "ROUTER-TEST-PROFILE",
            teamName: "Test Team",
            teamIdentifiers: [team],
            applicationIdentifierPrefixes: [team],
            appName: "Router test",
            creationDate: Date(timeIntervalSinceNow: -60),
            expirationDate: Date(timeIntervalSinceNow: 3_600),
            entitlementsData: entitlementsData,
            developerCertificates: [identity.certificateDER],
            provisionedDevices: nil,
            provisionsAllDevices: false,
            rawData: Data("router-test-profile".utf8),
            signatureVerified: true)
        return SigningRequest(
            inputURL: URL(fileURLWithPath: "/tmp/router-input.ipa"),
            outputURL: URL(fileURLWithPath: "/tmp/router-output.ipa"),
            identity: identity,
            profile: profile)
    }
}
