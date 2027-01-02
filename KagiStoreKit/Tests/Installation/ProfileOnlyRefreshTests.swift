//
//  ProfileOnlyRefreshTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// The cheap path is chosen only when it is actually cheaper, and a renewal is
/// only reported when the device said so.
final class ProfileOnlyRefreshTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let bundle = "com.example.app"

    private func identity(
        notAfter: Date? = nil, consented: Bool = true
    ) -> SigningIdentityCandidate {
        SigningIdentityCandidate(
            identifier: "identity",
            certificateFingerprint: Data([1, 2, 3]),
            teamIdentifier: "TEAM123456",
            notAfter: notAfter ?? now.addingTimeInterval(86_400 * 200),
            isConsented: consented)
    }

    private func evidence(
        installed: Bool = true,
        expiry: Date? = nil,
        expiryReadable: Bool = true,
        identity: SigningIdentityCandidate? = nil,
        revoked: Bool = false,
        consented: Bool = true,
        installedVersion: String? = "1.0",
        libraryVersion: String? = "1.0",
        capabilities: DeviceLinkCapabilities = [.renewProvisioningProfile],
        state: DeviceLinkState = .ready(udid: "device")
    ) -> ProfileOnlyRefreshPlan.Evidence {
        ProfileOnlyRefreshPlan.Evidence(
            isInstalled: installed,
            installedProfileExpiry: installed && expiryReadable
                ? (expiry ?? now.addingTimeInterval(3_600)) : nil,
            identity: identity ?? self.identity(consented: consented),
            identityIsRevoked: revoked,
            installedVersion: installedVersion,
            libraryVersion: libraryVersion,
            capabilities: capabilities,
            linkState: state)
    }

    // MARK: - Plan

    func testAnExpiredProfileIsRenewedInPlace() {
        let plan = ProfileOnlyRefreshPlan.decide(
            evidence(expiry: now.addingTimeInterval(-60)), now: now)
        XCTAssertEqual(plan, .renewProfileOnly(.profileExpired))
        XCTAssertTrue(plan.isProfileOnly)
        XCTAssertNil(plan.blocker)
    }

    func testAProfileInsideTheWindowIsRenewedInPlace() {
        let plan = ProfileOnlyRefreshPlan.decide(
            evidence(expiry: now.addingTimeInterval(1_800)), now: now)
        XCTAssertEqual(plan, .renewProfileOnly(.profileNearingExpiry))
    }

    func testAnUnreadableExpiryAsksTheDevice() {
        let plan = ProfileOnlyRefreshPlan.decide(evidence(expiryReadable: false), now: now)
        XCTAssertEqual(plan, .renewProfileOnly(.profileExpiryUnknown))
    }

    func testAHealthyProfileIsLeftAlone() {
        let expiry = now.addingTimeInterval(86_400 * 30)
        let plan = ProfileOnlyRefreshPlan.decide(
            evidence(expiry: expiry), now: now)
        XCTAssertEqual(plan, .refuse(.profileHealthy(until: expiry)))
        XCTAssertFalse(plan.isProfileOnly)
    }

    func testAnUninstalledAppHasNothingToRenew() {
        let plan = ProfileOnlyRefreshPlan.decide(evidence(installed: false), now: now)
        XCTAssertEqual(plan, .refuse(.notInstalled))
    }

    func testADisconnectedSessionIsRefusedBeforeAnythingElse() {
        let plan = ProfileOnlyRefreshPlan.decide(
            evidence(state: .disconnected), now: now)
        XCTAssertEqual(plan, .refuse(.sessionNotAuthenticated))
    }

    func testAMissingCapabilityIsRefused() {
        let plan = ProfileOnlyRefreshPlan.decide(
            evidence(capabilities: [.installPackage]), now: now)
        XCTAssertEqual(plan, .refuse(.capabilityNotNegotiated))
    }

    func testADifferentLibraryVersionNeedsAFullResign() {
        let plan = ProfileOnlyRefreshPlan.decide(
            evidence(installedVersion: "1.0", libraryVersion: "2.0"), now: now)
        XCTAssertEqual(
            plan, .fullResign(.versionChanged(installed: "1.0", available: "2.0")))
        XCTAssertFalse(plan.isProfileOnly)
    }

    func testARevokedIdentityNeedsAFullResign() {
        let plan = ProfileOnlyRefreshPlan.decide(evidence(revoked: true), now: now)
        XCTAssertEqual(plan, .fullResign(.identityRevoked))
    }

    func testAnExpiredIdentityNeedsAFullResign() {
        let expired = identity(notAfter: now.addingTimeInterval(-1))
        let plan = ProfileOnlyRefreshPlan.decide(evidence(identity: expired), now: now)
        guard case .fullResign(.identityExpired) = plan else {
            return XCTFail("an expired identity is not a profile problem: \(plan)")
        }
    }

    func testAnUnknownIdentityNeedsAFullResign() {
        let plan = ProfileOnlyRefreshPlan.decide(
            evidence(identity: nil), now: now)
        XCTAssertEqual(plan, .fullResign(.identityUnknown))
    }

    func testEveryBlockerExplainsAndRecovers() {
        for blocker in [
            ProfileOnlyRefreshPlan.Blocker.notInstalled,
            .sessionNotAuthenticated,
            .capabilityNotNegotiated,
            .identityRevoked,
            .identityExpired(notAfter: now),
            .identityUnknown,
            .versionChanged(installed: "1", available: "2"),
            .profileHealthy(until: now),
        ] {
            XCTAssertFalse(blocker.title.isEmpty)
            XCTAssertFalse(blocker.recovery.isEmpty)
        }
    }

    // MARK: - Service

    private final class FakeLink: DeviceLink, @unchecked Sendable {
        private let linkState: DeviceLinkState
        private let negotiated: DeviceLinkCapabilities
        private let renewal: Result<Date, Error>
        private let lock = NSLock()
        private var calls: [String] = []

        init(
            state: DeviceLinkState = .ready(udid: "device"),
            capabilities: DeviceLinkCapabilities = [.renewProvisioningProfile],
            renewal: Result<Date, Error> = .success(Date())
        ) {
            self.linkState = state
            self.negotiated = capabilities
            self.renewal = renewal
        }

        var state: DeviceLinkState { linkState }
        var capabilities: DeviceLinkCapabilities { negotiated }
        var diagnostics: DeviceLinkDiagnostics { .unavailable }

        var renewedBundles: [String] {
            lock.lock()
            defer { lock.unlock() }
            return calls
        }

        func connect(pairing: PairingRecord?) async throws {}
        func disconnect() async {}
        func installPackage(at url: URL) async throws {}
        func installedApps() async -> DeviceAppListing {
            .unavailable(.noSupportedTransport, deviceUDID: nil, at: Date())
        }
        func renewProfile(bundleIdentifier: String) async throws -> Date {
            lock.lock()
            calls.append(bundleIdentifier)
            lock.unlock()
            return try renewal.get()
        }
    }

    func testARenewalReportsTheDateTheDeviceReturned() async {
        let until = now.addingTimeInterval(86_400 * 7)
        let link = FakeLink(renewal: .success(until))
        let service = ProfileOnlyRefreshService(link: link)
        let outcome = await service.refresh(
            bundleIdentifier: bundle, evidence: evidence(), now: now)
        XCTAssertEqual(outcome, .renewed(until: until))
        XCTAssertEqual(outcome.renewedUntil, until)
        XCTAssertEqual(link.renewedBundles, [bundle])
    }

    func testAnUnavailableTransportIsNeverReportedAsRenewed() async {
        let link = FakeLink(renewal: .failure(DeviceLinkError.transportUnavailable))
        let service = ProfileOnlyRefreshService(link: link)
        let outcome = await service.refresh(
            bundleIdentifier: bundle, evidence: evidence(), now: now)
        guard case .failed(.noSupportedTransport, let detail) = outcome else {
            return XCTFail("a missing transport is not a renewal: \(outcome)")
        }
        XCTAssertNil(outcome.renewedUntil)
        XCTAssertTrue(detail.contains("not renewed"), detail)
        XCTAssertEqual(link.renewedBundles, [bundle], "the link was asked, and refused")
    }

    func testAHealthyProfileNeverCallsTheLink() async {
        let link = FakeLink()
        let service = ProfileOnlyRefreshService(link: link)
        let outcome = await service.refresh(
            bundleIdentifier: bundle,
            evidence: evidence(expiry: now.addingTimeInterval(86_400 * 30)),
            now: now)
        guard case .refused(.profileHealthy) = outcome else {
            return XCTFail("a healthy profile is not renewed: \(outcome)")
        }
        XCTAssertTrue(link.renewedBundles.isEmpty)
    }

    func testASessionThatDroppedBetweenPlanAndCallIsRefused() async {
        let link = FakeLink(state: .disconnected)
        let service = ProfileOnlyRefreshService(link: link)
        let outcome = await service.refresh(
            bundleIdentifier: bundle,
            evidence: evidence(state: .ready(udid: "device")),
            now: now)
        XCTAssertEqual(outcome, .refused(.sessionNotAuthenticated))
        XCTAssertTrue(link.renewedBundles.isEmpty)
    }

    func testACapabilityThatVanishedIsRefused() async {
        let link = FakeLink(capabilities: [.installPackage])
        let service = ProfileOnlyRefreshService(link: link)
        let outcome = await service.refresh(
            bundleIdentifier: bundle, evidence: evidence(), now: now)
        XCTAssertEqual(outcome, .refused(.capabilityNotNegotiated))
        XCTAssertTrue(link.renewedBundles.isEmpty)
    }

    func testADeviceRefusalIsReportedWithItsReason() async {
        let link = FakeLink(renewal: .failure(DeviceLinkError.deviceRejected("expired identity")))
        let service = ProfileOnlyRefreshService(link: link)
        let outcome = await service.refresh(
            bundleIdentifier: bundle, evidence: evidence(), now: now)
        XCTAssertEqual(outcome, .failed(reason: .deviceRejected, detail: "expired identity"))
    }

    func testAnEmptyBundleIdentifierIsNotAttempted() async {
        let link = FakeLink()
        let service = ProfileOnlyRefreshService(link: link)
        let outcome = await service.refresh(
            bundleIdentifier: "   ", evidence: evidence(), now: now)
        XCTAssertEqual(outcome, .requiresFullSign(.identityUnknown))
        XCTAssertTrue(link.renewedBundles.isEmpty)
    }

    func testANonRevocationErrorIsTypedAsUnknown() async {
        struct Boom: Error {}
        let link = FakeLink(renewal: .failure(Boom()))
        let service = ProfileOnlyRefreshService(link: link)
        let outcome = await service.refresh(
            bundleIdentifier: bundle, evidence: evidence(), now: now)
        guard case .failed(.unknown, _) = outcome else {
            return XCTFail("an untyped error must keep its own bucket: \(outcome)")
        }
    }

}
