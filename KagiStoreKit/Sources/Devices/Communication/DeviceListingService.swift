//
//  DeviceListingService.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// One place that asks a device what it has installed, and one place that
/// decides whether the answer may be used.
///
/// Every consumer receives the same `DeviceListingApply` and the same snapshot,
/// so the Library and the installation queue can never reconcile two different
/// pages. The service performs no protocol work of its own: it asks the
/// `DeviceLink` it was given and accepts only a page tied to the authenticated
/// session's device identity.
/// One refresh: the listing that was retrieved, what applying it did, and the
/// snapshot every consumer now shares.
public struct DeviceListingRefresh: Sendable, Equatable {
    public let listing: DeviceAppListing
    public let outcome: DeviceListingApply
    public let snapshot: DevicePresenceSnapshot

    public init(
        listing: DeviceAppListing, outcome: DeviceListingApply,
        snapshot: DevicePresenceSnapshot
    ) {
        self.listing = listing
        self.outcome = outcome
        self.snapshot = snapshot
    }
}

public actor DeviceListingService {
    private let link: any DeviceLink
    private var snapshot = DevicePresenceSnapshot.empty
    /// How many times the link was asked. One refresh, one page.
    private var fetches = 0

    public init(link: any DeviceLink) {
        self.link = link
    }

    /// The current presence the app stands behind.
    public func currentSnapshot() -> DevicePresenceSnapshot { snapshot }

    /// How many listings were requested. A refresh must not fan out into
    /// several device queries.
    public func fetchCount() -> Int { fetches }

    /// The diagnostics of the link, for a screen that explains the gap.
    public func linkDiagnostics() async -> DeviceLinkDiagnostics {
        await link.diagnostics
    }

    /// Asks the device once and applies the answer to the shared snapshot.
    public func refresh(
        expectation: DeviceListingExpectation = DeviceListingExpectation(),
        now: Date = Date()
    ) async -> DeviceListingRefresh {
        let listing = await fetch(expectation: expectation, now: now)
        let outcome = snapshot.apply(listing, expectation: expectation, now: now)
        return DeviceListingRefresh(
            listing: listing, outcome: outcome, snapshot: snapshot)
    }

    /// Records a listing that a caller obtained elsewhere, for tests and for a
    /// transport adapter that owns its own session lifecycle.
    @discardableResult
    public func apply(
        _ listing: DeviceAppListing,
        expectation: DeviceListingExpectation = DeviceListingExpectation(),
        now: Date = Date()
    ) -> DeviceListingApply {
        snapshot.apply(listing, expectation: expectation, now: now)
    }

    /// The single device query. Never throws: an unavailable listing is a value.
    private func fetch(
        expectation: DeviceListingExpectation,
        now: Date
    ) async -> DeviceAppListing {
        fetches += 1
        let listing = await link.installedApps()
        // Defence in depth: a page that names a device other than the one the
        // authenticated session was opened with is not usable at all.
        if case .listed(let page) = listing,
            case .ready(let sessionDevice) = await link.state,
            page.deviceUDID.caseInsensitiveCompare(sessionDevice) != .orderedSame
        {
            return .unavailable(
                .deviceRejected, deviceUDID: sessionDevice, at: now)
        }
        return listing
    }
}
