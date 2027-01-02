//
//  NativeAppleAccountReadinessTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class NativeAppleAccountReadinessTests: XCTestCase {
    func testMissingNativeImplementationBlocksEvenWithConfiguredServer() throws {
        let server = try XCTUnwrap(URL(string: "https://anisette.example.test"))
        let readiness = NativeAppleAccountReadiness.evaluate(
            authorizer: nil,
            anisetteServerURL: server)
        XCTAssertEqual(readiness, .nativeAuthorizerUnavailable)
        XCTAssertFalse(readiness.isReady)
        XCTAssertTrue(readiness.userMessage?.contains("No password") == true)
    }

    func testReadinessRequiresAValidatedAnisetteEndpoint() {
        let authorizer = ReadinessOnlyAuthorizer(capabilities: .requiredForSignIn)
        XCTAssertEqual(
            NativeAppleAccountReadiness.evaluate(
                authorizer: authorizer,
                anisetteServerURL: nil),
            .anisetteEndpointMissing)
        XCTAssertEqual(
            NativeAppleAccountReadiness.evaluate(
                authorizer: authorizer,
                anisetteServerURL: URL(string: "http://public.example.test")),
            .anisetteEndpointMissing)
    }

    func testProductionGrandSlamAuthorizerAdvertisesImplementedRuntime() throws {
        let authorizer = GrandSlamNativeAppleAccountAuthorizer(vault: InMemoryCredentialVault())
        let endpoint = try XCTUnwrap(URL(string: "https://anisette.example.test"))
        XCTAssertEqual(authorizer.capabilities, .requiredForSignIn)
        XCTAssertEqual(
            NativeAppleAccountReadiness.evaluate(authorizer: authorizer, anisetteServerURL: endpoint),
            .ready)
    }

    func testAutomaticReadinessRequiresAtLeastOneValidatedSavedEndpoint() throws {
        let authorizer = ReadinessOnlyAuthorizer(capabilities: .requiredForSignIn)
        let automatic = try XCTUnwrap(URL(string: "auto"))
        let validEndpoint = try XCTUnwrap(URL(string: "https://anisette.example.test"))
        let invalidEndpoint = try XCTUnwrap(URL(string: "http://public.example.test"))

        XCTAssertEqual(
            NativeAppleAccountReadiness.evaluate(
                authorizer: authorizer,
                anisetteServerURL: automatic,
                savedAnisetteEndpoints: []),
            .anisetteEndpointMissing)
        XCTAssertEqual(
            NativeAppleAccountReadiness.evaluate(
                authorizer: authorizer,
                anisetteServerURL: nil,
                savedAnisetteEndpoints: [invalidEndpoint]),
            .anisetteEndpointMissing)
        XCTAssertEqual(
            NativeAppleAccountReadiness.evaluate(
                authorizer: authorizer,
                anisetteServerURL: automatic,
                savedAnisetteEndpoints: [validEndpoint]),
            .ready)
        XCTAssertEqual(
            NativeAppleAccountReadiness.evaluate(
                authorizer: authorizer,
                anisetteServerURL: nil,
                savedAnisetteEndpoints: [validEndpoint]),
            .ready)
    }

    func testReadinessRequiresEveryNativeAndAccountStoreCapability() throws {
        let server = try XCTUnwrap(URL(string: "http://192.168.1.15:9000"))
        let complete = ReadinessOnlyAuthorizer(capabilities: .requiredForSignIn)
        XCTAssertEqual(
            NativeAppleAccountReadiness.evaluate(authorizer: complete, anisetteServerURL: server),
            .ready)

        let missingStoreBridge = ReadinessOnlyAuthorizer(
            capabilities: NativeAppleAccountCapabilities.requiredForSignIn
                .subtracting(.accountStoreIntegration))
        XCTAssertEqual(
            NativeAppleAccountReadiness.evaluate(authorizer: missingStoreBridge, anisetteServerURL: server),
            .nativeAuthorizerUnavailable)
    }
}

/// This test double is only a capabilities probe; authentication methods
/// intentionally fail if a readiness test accidentally tries to use them.
private struct ReadinessOnlyAuthorizer: NativeAppleAccountAuthorizing {
    let capabilities: NativeAppleAccountCapabilities

    func beginSignIn(
        email: String,
        password: String,
        serviceURL: URL,
        anisette: AnisetteHeaderBundle
    ) async throws -> NativeAppleAccountAuthorization {
        throw AppleIDServiceError.unavailable("Readiness-only test probe.")
    }

    func submitVerificationCode(
        _ code: String,
        for challenge: NativeAppleTwoFactorChallenge
    ) async throws -> NativeAppleAccountAuthorization {
        throw AppleIDServiceError.unavailable("Readiness-only test probe.")
    }

    func cancelVerification(for challenge: NativeAppleTwoFactorChallenge) async {}
}
