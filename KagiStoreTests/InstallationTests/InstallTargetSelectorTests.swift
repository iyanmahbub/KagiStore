//
//  InstallTargetSelectorTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Whether an installation can start, for which device, by which channel.
///
/// The cases pin the two behaviours that keep this honest: an unavailable
/// channel is never reported as available regardless of what else is configured,
/// and an identifier without a pairing record never authorizes a device
/// transport no matter how it reached storage.
final class InstallTargetSelectorTests: XCTestCase {
    private let udid = "00008030-000A1B2C3D4E5F60"

    private var closedBuild: InstallTargetSelector.Facts {
        InstallTargetSelector.Facts(tunnel: .transportNotConfigured, localServerRunning: false)
    }

    private var openBuild: InstallTargetSelector.Facts {
        InstallTargetSelector.Facts(tunnel: .available, localServerRunning: true)
    }

    private func record(
        udid: String? = nil,
        name: String = "Test iPhone",
        identityKind: PairingRecord.IdentityKind = .remotePairingHostIdentifier,
        format: PairingRecord.Format = .remotePairing
    ) -> PairingRecord {
        PairingRecord(
            deviceUDID: udid ?? self.udid,
            deviceName: name,
            identityKind: identityKind,
            format: format,
            payload: Data([0x01, 0x02, 0x03]))
    }

    private func plannedChannel(
        _ plan: InstallTargetPlan, _ channel: InstallRequest.Channel
    ) -> InstallChannelOption? {
        plan.channels.first { $0.channel == channel }
    }

    // MARK: - Channels in a build without a transport

    func testTunnelIsUnavailableAndNeverReportedAsAvailable() {
        let plan = InstallTargetSelector.plan(
            devices: [record()], selectedDeviceID: nil, legacyIdentifier: nil,
            facts: closedBuild)
        let tunnel = plannedChannel(plan, .tunnel)
        XCTAssertEqual(tunnel?.isAvailable, false)
        XCTAssertEqual(tunnel?.unavailability, DirectDeviceInstallAvailability.transportNotConfigured.message)
        XCTAssertEqual(plan.availableChannels, [.ota, .export])
        XCTAssertTrue(plan.canDeliver)
    }

    func testAPerfectDeviceDoesNotMakeAnUnavailableTransportAvailable() {
        let stored = record()
        let plan = InstallTargetSelector.plan(
            devices: [stored], selectedDeviceID: stored.id, legacyIdentifier: nil,
            facts: closedBuild)
        XCTAssertEqual(plannedChannel(plan, .tunnel)?.isAvailable, false)

        let result = InstallTargetSelector.validate(
            channel: .tunnel, deviceID: stored.id,
            devices: plan.devices, facts: closedBuild)
        guard case .failure(let error) = result else {
            return XCTFail("tunnel must not validate without a transport")
        }
        XCTAssertEqual(
            error,
            .channelUnavailable(channel: .tunnel, reason: DirectDeviceInstallAvailability.transportNotConfigured.message))
    }

    func testEveryChannelStatesWhatItRequires() {
        let plan = InstallTargetSelector.plan(
            devices: [], selectedDeviceID: nil, legacyIdentifier: nil, facts: closedBuild)
        for option in plan.channels {
            XCTAssertFalse(option.requirement.isEmpty, "\(option.channel) has no requirement text")
        }
        XCTAssertEqual(plan.channels.map(\.channel), [.tunnel, .ota, .export])
    }

    func testExportIsAlwaysAvailableAndReportsVerification() {
        let plan = InstallTargetSelector.plan(
            devices: [], selectedDeviceID: nil, legacyIdentifier: nil, facts: closedBuild)
        let export = plannedChannel(plan, .export)
        XCTAssertEqual(export?.isAvailable, true)
        XCTAssertTrue(export?.note?.contains("verified") == true)
        guard
            case .success(let target) = InstallTargetSelector.validate(
                channel: .export, deviceID: nil, devices: plan.devices, facts: closedBuild)
        else { return XCTFail("export must validate without a device") }
        XCTAssertNil(target.deviceUDID)
        XCTAssertEqual(target.channel, .export)
    }

    func testOTAIsAvailableAndDoesNotClaimInstallation() {
        let plan = InstallTargetSelector.plan(
            devices: [], selectedDeviceID: nil, legacyIdentifier: nil, facts: closedBuild)
        let ota = plannedChannel(plan, .ota)
        XCTAssertEqual(ota?.isAvailable, true)
        XCTAssertTrue(ota?.requirement.contains("not an installation result") == true)
    }

    // MARK: - Channel preference and substitution

    func testPreselectionSubstitutesOnlyAvailableChannelsAndReportsIt() {
        let plan = InstallTargetSelector.plan(
            devices: [], selectedDeviceID: nil, legacyIdentifier: nil, facts: closedBuild)
        XCTAssertEqual(plan.preselectedChannel(preferring: .tunnel), .ota)
        XCTAssertTrue(plan.didSubstitute(preferring: .tunnel))
        XCTAssertEqual(plan.preselectedChannel(preferring: .export), .export)
        XCTAssertFalse(plan.didSubstitute(preferring: .export))
    }

    // MARK: - Device standing

    func testIdentifierOnlyDeviceCannotAuthorizeATransport() throws {
        let identifierOnly = try XCTUnwrap(
            InstallDeviceTarget.identifierOnly(udid: udid, name: "Unowned iPhone"))
        let plan = InstallTargetSelector.plan(
            devices: [], selectedDeviceID: nil, legacyIdentifier: udid, facts: openBuild)
        XCTAssertEqual(plan.devices.map(\.trust), [.unverifiedIdentifier])

        let result = InstallTargetSelector.validate(
            channel: .tunnel, deviceID: identifierOnly.id,
            devices: plan.devices, facts: openBuild)
        guard case .failure(let error) = result else {
            return XCTFail("an identifier alone must not authorize a session")
        }
        XCTAssertEqual(error, .pairingRequired(deviceName: "Unowned iPhone"))
    }

    func testLockdownRecordCannotOpenADeviceSession() {
        let lockdown = record(identityKind: .deviceIdentifier, format: .lockdown)
        let plan = InstallTargetSelector.plan(
            devices: [lockdown], selectedDeviceID: lockdown.id, legacyIdentifier: nil,
            facts: openBuild)
        XCTAssertEqual(plannedChannel(plan, .tunnel)?.isAvailable, false)

        let result = InstallTargetSelector.validate(
            channel: .tunnel, deviceID: lockdown.id, devices: plan.devices, facts: openBuild)
        guard case .failure(let error) = result else {
            return XCTFail("a lockdown record must not open a device session")
        }
        guard case .unsupportedPairingIdentity = error else {
            return XCTFail("expected an identity reason, got \(error)")
        }
    }

    func testRemotePairingRecordValidatesWhenTheTransportExists() {
        let stored = record()
        let plan = InstallTargetSelector.plan(
            devices: [stored], selectedDeviceID: stored.id, legacyIdentifier: nil,
            facts: openBuild)
        XCTAssertEqual(plannedChannel(plan, .tunnel)?.isAvailable, true)

        guard
            case .success(let target) = InstallTargetSelector.validate(
                channel: .tunnel, deviceID: stored.id, devices: plan.devices, facts: openBuild)
        else { return XCTFail("a paired RemotePairing device must validate") }
        XCTAssertEqual(target.deviceUDID, udid)
        XCTAssertEqual(target.deviceName, "Test iPhone")
        XCTAssertTrue(target.usesPairingCredential)
    }

    func testTunnelWithoutASelectionAsksForOne() {
        let stored = record()
        let plan = InstallTargetSelector.plan(
            devices: [stored], selectedDeviceID: nil, legacyIdentifier: nil, facts: openBuild)
        let result = InstallTargetSelector.validate(
            channel: .tunnel, deviceID: nil, devices: plan.devices, facts: openBuild)
        guard case .failure(let error) = result else {
            return XCTFail("tunnel needs an explicit device")
        }
        XCTAssertEqual(error, .noDeviceSelected)
    }

    func testOTAAndExportCarryTheSelectedDeviceWhenThereIsOne() {
        let stored = record()
        let plan = InstallTargetSelector.plan(
            devices: [stored], selectedDeviceID: stored.id, legacyIdentifier: nil,
            facts: closedBuild)
        for channel in [InstallRequest.Channel.ota, .export] {
            guard
                case .success(let target) = InstallTargetSelector.validate(
                    channel: channel, deviceID: stored.id, devices: plan.devices,
                    facts: closedBuild)
            else { return XCTFail("\(channel) must validate without a transport") }
            XCTAssertEqual(target.deviceUDID, udid)
            XCTAssertTrue(target.usesPairingCredential)
        }
    }

    func testUnknownSelectionIsReportedRatherThanIgnored() {
        let result = InstallTargetSelector.validate(
            channel: .export, deviceID: "missing-record",
            devices: [], facts: closedBuild)
        XCTAssertEqual(result, .failure(.deviceUnknown("missing-record")))
    }

    func testSelectionResolvesToTheNamedDevice() {
        let first = record(udid: "11111111-AAAAAAAAAAAAAAAA", name: "First")
        let second = record(udid: "22222222-BBBBBBBBBBBBBBBB", name: "Second")
        let plan = InstallTargetSelector.plan(
            devices: [first, second], selectedDeviceID: second.id,
            legacyIdentifier: nil, facts: closedBuild)
        XCTAssertEqual(plan.selectedDevice?.name, "Second")
        XCTAssertEqual(plan.devices.count, 2)
    }

    func testNoSelectionLeavesThePlanUnselected() {
        let plan = InstallTargetSelector.plan(
            devices: [record()], selectedDeviceID: nil, legacyIdentifier: nil,
            facts: closedBuild)
        XCTAssertNil(plan.selectedDevice)
    }

    // MARK: - Legacy identifier migration

    func testLegacyIdentifierMigratesToAnIdentifierOnlyDevice() {
        let result = LegacyDeviceIdentifierMigration.migrate(
            legacyIdentifier: udid, existing: [])
        XCTAssertEqual(result.outcome, .migrated)
        XCTAssertEqual(result.device?.udid, udid)
        XCTAssertEqual(result.device?.trust, .unverifiedIdentifier)
        XCTAssertNil(result.device?.identityKind)
    }

    func testMigrationIsIdempotentAndCaseInsensitive() {
        let existing =
            InstallDeviceTarget.identifierOnly(udid: udid.uppercased())
            .map { [$0] } ?? []
        let result = LegacyDeviceIdentifierMigration.migrate(
            legacyIdentifier: udid, existing: existing)
        XCTAssertEqual(result.outcome, .alreadyTracked)
        XCTAssertNil(result.device)
        XCTAssertEqual(existing.count, 1)
    }

    func testMigrationDoesNotDuplicateADeviceThatAlreadyHasAPairingRecord() {
        let stored = record()
        let result = LegacyDeviceIdentifierMigration.migrate(
            legacyIdentifier: udid, existing: [InstallDeviceTarget.from(record: stored)])
        XCTAssertEqual(result.outcome, .alreadyTracked)
        XCTAssertNil(result.device)
    }

    func testMigrationNeverFabricatesAPairingRecord() {
        let result = LegacyDeviceIdentifierMigration.migrate(
            legacyIdentifier: udid, existing: [])
        XCTAssertEqual(result.device?.hasPairingCredential, false)
        XCTAssertNil(result.device?.pairingFormat)
    }

    func testAbsentLegacyIdentifierIsNotAnError() {
        XCTAssertEqual(
            LegacyDeviceIdentifierMigration.migrate(legacyIdentifier: nil, existing: []).outcome,
            .absent)
        XCTAssertEqual(
            LegacyDeviceIdentifierMigration.migrate(legacyIdentifier: "   ", existing: []).outcome,
            .absent)
    }

    func testMalformedLegacyIdentifierIsRejectedAndDropped() {
        for value in ["not a udid", "00008030_000A1B2C", String(repeating: "A", count: 70), "abc$"] {
            let result = LegacyDeviceIdentifierMigration.migrate(
                legacyIdentifier: value, existing: [])
            XCTAssertEqual(result.outcome, .invalidIdentifier, value)
            XCTAssertNil(result.device, value)
        }
    }

    // MARK: - Identifier policy

    func testIdentifierPolicyAcceptsAppleShapedIdentifiers() {
        XCTAssertTrue(DeviceIdentifierPolicy.isValidUDID("00008030-000A1B2C3D4E5F60"))
        XCTAssertTrue(DeviceIdentifierPolicy.isValidUDID("A1B2C3D4-E5F6"))
        XCTAssertTrue(DeviceIdentifierPolicy.isValidUDID("abc123"))
    }

    func testIdentifierPolicyRejectsUnusableValues() {
        XCTAssertFalse(DeviceIdentifierPolicy.isValidUDID(""))
        XCTAssertFalse(DeviceIdentifierPolicy.isValidUDID("   "))
        XCTAssertFalse(DeviceIdentifierPolicy.isValidUDID("00008030 000A1B2C"))
        XCTAssertFalse(DeviceIdentifierPolicy.isValidUDID("00008030-000A1B2C;rm"))
        XCTAssertFalse(DeviceIdentifierPolicy.isValidUDID(String(repeating: "A", count: 65)))
    }

    func testNormalizationTrimsAndDropsInvalidValues() {
        XCTAssertEqual(
            DeviceIdentifierPolicy.normalized("  00008030-000A1B2C3D4E5F60  "),
            "00008030-000A1B2C3D4E5F60")
        XCTAssertNil(DeviceIdentifierPolicy.normalized(nil))
        XCTAssertNil(DeviceIdentifierPolicy.normalized("bad value"))
    }

    // MARK: - Target projection

    func testRecordProjectionKeepsTrustAndIdentity() {
        let stored = record(identityKind: .remotePairingHostIdentifier, format: .remotePairing)
        let target = InstallDeviceTarget.from(record: stored)
        XCTAssertEqual(target.id, stored.id)
        XCTAssertEqual(target.trust, .pairedRecord)
        XCTAssertTrue(target.hasPairingCredential)
        XCTAssertEqual(target.identityKind, .remotePairingHostIdentifier)
        XCTAssertEqual(target.pairingFormat, .remotePairing)
    }

    func testIdentifierOnlyProjectionRejectsAnInvalidIdentifier() {
        XCTAssertNil(InstallDeviceTarget.identifierOnly(udid: "not a udid"))
    }
}
