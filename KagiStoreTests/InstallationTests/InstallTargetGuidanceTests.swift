//
//  InstallTargetGuidanceTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// A refused installation must say what to do next, both when the caller holds
/// the typed error and when only the recorded message survives into the history.
final class InstallTargetGuidanceTests: XCTestCase {
    func testTunnelRefusalOffersTheChannelsThatExist() {
        let error = InstallTargetError.channelUnavailable(
            channel: .tunnel,
            reason: DirectDeviceInstallAvailability.transportNotConfigured.message)
        let guidance = InstallFailureExplainer.guidance(for: error)
        XCTAssertTrue(guidance.contains("Export"))
        XCTAssertTrue(guidance.contains("OTA"))
    }

    func testIdentifierOnlyDeviceGuidanceNamesPairingAndExport() {
        let guidance = InstallFailureExplainer.guidance(
            for: .pairingRequired(deviceName: "Unowned iPhone"))
        XCTAssertTrue(guidance.contains("pairing record"))
        XCTAssertTrue(guidance.contains("export"))
    }

    func testLockdownRecordGuidanceExplainsTheIdentity() {
        let guidance = InstallFailureExplainer.guidance(
            for: .unsupportedPairingIdentity(
                deviceName: "Old iPhone", detail: "a lockdown record cannot authenticate"))
        XCTAssertTrue(guidance.contains("lockdown"))
        XCTAssertTrue(guidance.contains("RemotePairing"))
    }

    func testMissingAndUnknownDeviceGuidancePointAtDeviceCenter() {
        XCTAssertTrue(
            InstallFailureExplainer.guidance(for: .noDeviceSelected).contains("Device Center"))
        XCTAssertTrue(
            InstallFailureExplainer.guidance(for: .deviceUnknown("gone")).contains("Device Center"))
    }

    // MARK: - The same guidance from the recorded message

    func testRecordedTunnelRefusalIsRecognisedWithoutTheTypedError() {
        let message =
            InstallTargetError.channelUnavailable(
                channel: .tunnel,
                reason: DirectDeviceInstallAvailability.transportNotConfigured.message
            ).errorDescription ?? ""
        let guidance = InstallFailureExplainer.guidance(for: message)
        XCTAssertNotNil(guidance)
        XCTAssertTrue(guidance?.contains("OTA") == true)
    }

    func testRecordedPairingRefusalIsRecognisedWithoutTheTypedError() {
        let message =
            InstallTargetError.pairingRequired(deviceName: "Unowned iPhone")
            .errorDescription ?? ""
        XCTAssertNotNil(InstallFailureExplainer.guidance(for: message))
    }

    func testRecordedSelectionRefusalIsRecognisedWithoutTheTypedError() {
        let message = InstallTargetError.noDeviceSelected.errorDescription ?? ""
        XCTAssertNotNil(InstallFailureExplainer.guidance(for: message))
    }

    func testRecordedLockdownRefusalIsRecognisedWithoutTheTypedError() {
        let message =
            InstallTargetError.unsupportedPairingIdentity(
                deviceName: "Old iPhone", detail: "a lockdown record cannot authenticate a session"
            ).errorDescription ?? ""
        XCTAssertNotNil(InstallFailureExplainer.guidance(for: message))
    }

    // MARK: - Unrelated failures are unchanged

    func testExistingGuidanceStillWins() {
        XCTAssertEqual(
            InstallFailureExplainer.guidance(for: "kSecKeychainAccessGroups entitlement missing"),
            "The package requests keychain groups the profile does not grant. Edit the entitlements or pick a wider profile.")
        XCTAssertEqual(
            InstallFailureExplainer.guidance(for: "The install was cancelled."),
            "The install was cancelled.")
    }

    func testUnrecognisedMessageHasNoGuidance() {
        XCTAssertNil(InstallFailureExplainer.guidance(for: "something entirely unexpected"))
    }
}
