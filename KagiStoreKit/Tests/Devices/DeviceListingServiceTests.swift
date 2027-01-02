//
//  DeviceListingServiceTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// A link that answers with whatever the test hands it, and counts asks.
private final class StubDeviceLink: DeviceLink, @unchecked Sendable {
    private let lock = NSLock()
    private var storedState: DeviceLinkState
    private var storedListing: DeviceAppListing
    private var asks = 0
    private var diagnosticsValue: DeviceLinkDiagnostics

    init(
        state: DeviceLinkState,
        listing: DeviceAppListing,
        diagnostics: DeviceLinkDiagnostics = .unavailable
    ) {
        self.storedState = state
        self.storedListing = listing
        self.diagnosticsValue = diagnostics
    }

    var state: DeviceLinkState {
        lock.lock()
        defer { lock.unlock() }
        return storedState
    }

    var capabilities: DeviceLinkCapabilities { [.listInstalledApps] }
    var diagnostics: DeviceLinkDiagnostics { diagnosticsValue }

    func connect(pairing: PairingRecord?) async throws {}
    func disconnect() async {}

    func installPackage(at url: URL) async throws {
        throw DeviceLinkError.transportUnavailable
    }

    func installedApps() async -> DeviceAppListing {
        nextListing()
    }

    /// The lock is taken and released inside a synchronous call: Swift 6 refuses
    /// to hold one across an await.
    private func nextListing() -> DeviceAppListing {
        lock.lock()
        defer { lock.unlock() }
        asks += 1
        return storedListing
    }

    func renewProfile(bundleIdentifier: String) async throws -> Date {
        throw DeviceLinkError.transportUnavailable
    }

    func askCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return asks
    }

    func replace(listing: DeviceAppListing) {
        lock.lock()
        storedListing = listing
        lock.unlock()
    }
}

final class DeviceListingServiceTests: XCTestCase {
    private let device = "00008110-000A1B2C3D4E5F6G"

    private func record(
        _ identifier: String = "com.example.app", version: String = "1.4"
    ) -> DeviceAppRecord {
        DeviceAppRecord(bundleIdentifier: identifier, name: "Example", versionString: version)
    }

    private func listed(
        _ apps: [DeviceAppRecord], device: String? = nil, at: Date = Date(),
        complete: Bool = true
    ) -> DeviceAppListing {
        .listed(
            DeviceListingPage(
                provenance: DeviceListingProvenance(
                    deviceUDID: device ?? self.device,
                    retrievedAt: at,
                    completeness: complete
                        ? .complete
                        : .incomplete(reason: "truncated")),
                apps: apps))
    }

    func testTheUnconfiguredLinkReportsUnavailabilityNotAnEmptyList() async {
        let link = NullDeviceLink()
        let listing = await link.installedApps()
        XCTAssertEqual(listing.unavailability, .noSupportedTransport)
        XCTAssertNil(listing.page)
        XCTAssertTrue(listing.apps.isEmpty)
    }

    func testTheReservedTunnelAdapterAlsoRefusesToPretend() async {
        let link = TunnelDeviceLink()
        let listing = await link.installedApps()
        XCTAssertNil(listing.page)
        XCTAssertEqual(listing.unavailability, .unauthenticated)
    }

    func testAnUnavailableRefreshLeavesPresenceUnknown() async {
        let link = StubDeviceLink(
            state: .failed("no transport"),
            listing: .unavailable(.noSupportedTransport, deviceUDID: nil, at: Date()))
        let service = DeviceListingService(link: link)

        let refresh = await service.refresh()
        guard case .unavailable(.noSupportedTransport) = refresh.outcome else {
            return XCTFail("expected a typed unavailability")
        }
        let snapshot = await service.currentSnapshot()
        XCTAssertNil(snapshot.page)
        XCTAssertEqual(
            snapshot.presence(of: "com.example.app"), .unknown(.listingUnavailable))
        XCTAssertFalse(snapshot.canClaimAbsence())
        let fetches = await service.fetchCount()
        XCTAssertEqual(fetches, 1)
    }

    func testAnAuthenticatedCompleteRefreshBecomesTheSnapshot() async {
        let link = StubDeviceLink(
            state: .ready(udid: device), listing: listed([record()]))
        let service = DeviceListingService(link: link)

        let refresh = await service.refresh()
        guard case .applied(let page) = refresh.outcome else {
            return XCTFail("expected an applied page")
        }
        XCTAssertEqual(page.apps.count, 1)
        let snapshot = await service.currentSnapshot()
        XCTAssertEqual(
            snapshot.presence(of: "com.example.app"), .present(version: "1.4"))
        XCTAssertTrue(snapshot.canClaimAbsence())
        XCTAssertEqual(refresh.snapshot, snapshot)
    }

    func testAPageForAnotherDeviceIsRefusedBeforeItIsApplied() async {
        let link = StubDeviceLink(
            state: .ready(udid: device),
            listing: listed([record()], device: "SOME-OTHER-DEVICE"))
        let service = DeviceListingService(link: link)

        let refresh = await service.refresh()
        guard case .unavailable(.deviceRejected) = refresh.outcome else {
            return XCTFail("a page naming another device must not be applied")
        }
        let snapshot = await service.currentSnapshot()
        XCTAssertNil(snapshot.page)
        XCTAssertEqual(
            snapshot.presence(of: "com.example.app"), .unknown(.listingUnavailable))
    }

    func testAStalePageIsRejectedByTheExpectation() async {
        let link = StubDeviceLink(
            state: .ready(udid: device),
            listing: listed([record()], at: Date().addingTimeInterval(-900)))
        let service = DeviceListingService(link: link)

        let refresh = await service.refresh(
            expectation: DeviceListingExpectation(maximumAge: 60))
        guard case .rejected(let rejection) = refresh.outcome else {
            return XCTFail("an expired page must be refused")
        }
        XCTAssertEqual(rejection.reason, .stale)
        let snapshot = await service.currentSnapshot()
        XCTAssertNil(snapshot.page)
        XCTAssertFalse(snapshot.canClaimAbsence())
    }

    func testOneRefreshIsOneQuery() async {
        let link = StubDeviceLink(
            state: .ready(udid: device), listing: listed([record()]))
        let service = DeviceListingService(link: link)
        _ = await service.refresh()
        _ = await service.refresh()
        let fetches = await service.fetchCount()
        XCTAssertEqual(fetches, 2)
        XCTAssertEqual(link.askCount(), 2, "each refresh asks the device exactly once")
    }

    func testTwoConsumersReadingOneRefreshSeeTheSamePage() async {
        let link = StubDeviceLink(
            state: .ready(udid: device), listing: listed([record()]))
        let service = DeviceListingService(link: link)
        let refresh = await service.refresh()

        // The Library reconciles from the outcome of this refresh; the queue takes
        // the very same listing value and derives evidence from it.
        guard let libraryPage = refresh.outcome.acceptedPage else {
            return XCTFail("the refresh produced no page")
        }
        let queuePage = try? refresh.listing.accepted().get()
        XCTAssertEqual(queuePage, libraryPage, "both consumers must see one page")
        XCTAssertEqual(libraryPage.apps.count, 1)
        let evidence = queuePage.map { DeviceInstallEvidence.evidence(in: $0) }
        XCTAssertNotNil(evidence?["com.example.app"])
        let fetches = await service.fetchCount()
        XCTAssertEqual(fetches, 1)
    }

    func testAnEmptyCompletePageEstablishesAbsenceWithoutSuccess() async {
        let link = StubDeviceLink(state: .ready(udid: device), listing: listed([]))
        let service = DeviceListingService(link: link)
        let refresh = await service.refresh()

        let snapshot = await service.currentSnapshot()
        XCTAssertEqual(
            snapshot.presence(of: "com.example.app"), .absent)
        XCTAssertTrue(snapshot.canClaimAbsence())
        guard let page = refresh.outcome.acceptedPage else {
            return XCTFail("an empty page is still a page")
        }
        XCTAssertTrue(DeviceInstallEvidence.evidence(in: page).isEmpty)
        XCTAssertFalse(
            DeviceInstallEvidence.report(for: "com.example.app", in: page).isInstalled)
    }

    func testAPartialPageNeverSupportsAnAbsenceClaim() async {
        let link = StubDeviceLink(
            state: .ready(udid: device), listing: listed([], complete: false))
        let service = DeviceListingService(link: link)
        _ = await service.refresh()
        let snapshot = await service.currentSnapshot()
        XCTAssertEqual(
            snapshot.presence(of: "com.example.app"), .unknown(.listingIncomplete))
        XCTAssertFalse(snapshot.canClaimAbsence())
        let second = await service.refresh()
        XCTAssertFalse(DeviceInstallEvidence.canClaimAbsence(from: second.listing))
    }

    func testTheLinkDiagnosticsAreAvailableToTheScreen() async {
        let diagnostic = DeviceLinkDiagnostics(
            stage: .tunnel, summary: "No transport.", recovery: "Use export.")
        let link = StubDeviceLink(
            state: .failed("no transport"),
            listing: .unavailable(.noSupportedTransport, deviceUDID: nil, at: Date()),
            diagnostics: diagnostic)
        let service = DeviceListingService(link: link)
        let reported = await service.linkDiagnostics()
        XCTAssertEqual(reported, diagnostic)
    }
}
