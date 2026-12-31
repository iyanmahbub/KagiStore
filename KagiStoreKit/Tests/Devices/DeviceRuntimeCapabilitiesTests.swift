//
//  DeviceRuntimeCapabilitiesTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class DeviceRuntimeCapabilitiesTests: XCTestCase {
    func testCoreFallbackTierStartsAtIOS17() {
        XCTAssertTrue(
            DeviceRuntimeCapabilities(platform: .ios, osMajorVersion: 17)
                .supportsCoreDeviceFallbacks)
        XCTAssertTrue(
            DeviceRuntimeCapabilities(platform: .ios, osMajorVersion: 26)
                .supportsCoreDeviceFallbacks)
        XCTAssertFalse(
            DeviceRuntimeCapabilities(platform: .other, osMajorVersion: 27)
                .supportsCoreDeviceFallbacks)
    }

    func testOSVersionDoesNotImplyDirectTransportAvailability() {
        for version in [17, 26, 27] {
            XCTAssertEqual(
                DeviceRuntimeCapabilities(platform: .ios, osMajorVersion: version)
                    .directDeviceInstallAvailability(transportConfigured: false),
                .transportNotConfigured)
        }
    }

    func testDirectInstallRequiresAuthenticatedSessionAndNegotiatedCapability() {
        let runtime = DeviceRuntimeCapabilities(platform: .ios, osMajorVersion: 17)
        XCTAssertEqual(
            runtime.directDeviceInstallAvailability(transportConfigured: true),
            .sessionNotAuthenticated)
        XCTAssertEqual(
            runtime.directDeviceInstallAvailability(
                transportConfigured: true,
                sessionAuthenticated: true),
            .installCapabilityNotNegotiated)
        XCTAssertEqual(
            runtime.directDeviceInstallAvailability(
                transportConfigured: true,
                sessionAuthenticated: true,
                installCapabilityNegotiated: true),
            .available)
    }

    func testDiscoveryAndStoredCredentialNeverEstablishIdentityOrAuthorization() {
        let assessment = DeviceCapabilityAssessment(
            runtime: DeviceRuntimeCapabilities(platform: .ios, osMajorVersion: 17),
            evidence: DeviceCapabilityEvidence(
                endpointDiscovered: true,
                pairingRecordAvailable: true,
                transportConfigured: false))

        XCTAssertEqual(assessment.discovery.title, "Unverified advertisement")
        XCTAssertTrue(assessment.discovery.detail.contains("unverified"))
        XCTAssertFalse(assessment.identity.title == "Ready")
        XCTAssertEqual(assessment.pairingRecord.title, "Credential stored")
        XCTAssertTrue(assessment.pairingRecord.detail.contains("not been checked"))
        XCTAssertEqual(assessment.authenticatedSession.title, "Unavailable")
        XCTAssertEqual(assessment.deviceAuthorization.title, "Requires authorization")
        XCTAssertEqual(assessment.installation.title, "Unavailable")
        XCTAssertFalse(assessment.installation.title == "Ready")
    }

    func testInstallationReadinessRequiresPairingAuthenticationAuthorizationAndCapability() {
        let runtime = DeviceRuntimeCapabilities(platform: .ios, osMajorVersion: 17)
        let impossibleSession = DeviceCapabilityAssessment(
            runtime: runtime,
            evidence: DeviceCapabilityEvidence(
                endpointDiscovered: true, pairingRecordAvailable: true,
                transportConfigured: false, peerIdentityVerified: true,
                sessionAuthenticated: true, deviceAuthorized: true,
                installCapabilityNegotiated: true))
        XCTAssertNotEqual(impossibleSession.identity.title, "Ready")
        XCTAssertNotEqual(impossibleSession.authenticatedSession.title, "Ready")
        XCTAssertNotEqual(impossibleSession.deviceAuthorization.title, "Ready")
        XCTAssertNotEqual(impossibleSession.installation.title, "Ready")

        let discovered = DeviceCapabilityEvidence(
            endpointDiscovered: true, transportConfigured: true)
        XCTAssertEqual(
            DeviceCapabilityAssessment(runtime: runtime, evidence: discovered).installation.title,
            "Requires pairing")

        let paired = DeviceCapabilityEvidence(
            endpointDiscovered: true, pairingRecordAvailable: true,
            transportConfigured: true)
        XCTAssertEqual(
            DeviceCapabilityAssessment(runtime: runtime, evidence: paired).installation.title,
            "Requires authorization")

        let authenticated = DeviceCapabilityEvidence(
            endpointDiscovered: true, pairingRecordAvailable: true,
            transportConfigured: true, peerIdentityVerified: true,
            sessionAuthenticated: true, deviceAuthorized: true)
        XCTAssertEqual(
            DeviceCapabilityAssessment(runtime: runtime, evidence: authenticated).installation.title,
            "Unavailable", "An authenticated session without a negotiated capability is not ready")
        XCTAssertEqual(
            DeviceCapabilityAssessment(
                runtime: runtime,
                evidence: DeviceCapabilityEvidence(
                    endpointDiscovered: true, pairingRecordAvailable: true,
                    transportConfigured: true, peerIdentityVerified: true,
                    sessionAuthenticated: true, deviceAuthorized: true,
                    installCapabilityNegotiated: false)
            ).installation.title,
            "Unsupported")
        let simulatedPositiveEvidence = DeviceCapabilityAssessment(
            runtime: runtime,
            evidence: DeviceCapabilityEvidence(
                endpointDiscovered: true, pairingRecordAvailable: true,
                transportConfigured: true, peerIdentityVerified: true,
                sessionAuthenticated: true, deviceAuthorized: true,
                installCapabilityNegotiated: true))
        XCTAssertEqual(simulatedPositiveEvidence.installation.title, "Ready")
        XCTAssertTrue(simulatedPositiveEvidence.installation.detail.contains("InstallationProxy receipt"))
    }

    func testUnsupportedRuntimeDoesNotEnableInstallationEvenWithPositiveEvidence() {
        let assessment = DeviceCapabilityAssessment(
            runtime: DeviceRuntimeCapabilities(platform: .other, osMajorVersion: 27),
            evidence: DeviceCapabilityEvidence(
                endpointDiscovered: true, pairingRecordAvailable: true,
                transportConfigured: true, peerIdentityVerified: true,
                sessionAuthenticated: true, deviceAuthorized: true,
                installCapabilityNegotiated: true))
        XCTAssertEqual(assessment.installation.title, "Unsupported")
    }

    func testTemporaryFailureAndRecoveryRemainExplicitStates() {
        let runtime = DeviceRuntimeCapabilities(platform: .ios, osMajorVersion: 17)
        let temporary = DeviceCapabilityAssessment(
            runtime: runtime,
            evidence: DeviceCapabilityEvidence(
                temporaryIssue: "The device is temporarily offline."))
        XCTAssertEqual(temporary.installation.title, "Temporarily unavailable")
        let failed = DeviceCapabilityAssessment(
            runtime: runtime,
            evidence: DeviceCapabilityEvidence(
                failureSummary: "Pair verification failed.",
                failureRecovery: "Replace the stale pairing record."))
        XCTAssertEqual(failed.installation.title, "Failed")
        XCTAssertTrue(failed.installation.detail.contains("Replace the stale pairing record"))
    }

    func testNonIOSRuntimeCannotUseDirectDeviceAdapter() {
        XCTAssertEqual(
            DeviceRuntimeCapabilities(platform: .other, osMajorVersion: 27)
                .directDeviceInstallAvailability(
                    transportConfigured: true,
                    sessionAuthenticated: true,
                    installCapabilityNegotiated: true),
            .requiresIOSPlatform)
    }
}
