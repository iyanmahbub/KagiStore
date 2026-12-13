// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import Signing

final class AnisetteSnapshotCacheTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func snapshot(
        otp: String = "otp-1",
        record: AnisetteProvisioningRecord
    ) -> AnisetteSnapshotCache.Snapshot {
        let bundle = AnisetteHeaderBundle(
            clientInfo: "server-client-info",
            userAgent: "server-user-agent",
            headers: [
                "X-Apple-I-MD": otp,
                "X-Apple-I-MD-M": "machine",
                "X-Apple-I-MD-RINFO": "17106176",
                "X-Apple-I-MD-LU": "local-user",
                "X-Mme-Device-Id": "device-id"
            ]
        )
        return (bundle, record)
    }

    private func serverURL(_ host: String = "ani.example.invalid") throws -> URL {
        try XCTUnwrap(URL(string: "https://\(host)"))
    }

    func testReusesTheWholeSnapshotWithinItsLifetime() async throws {
        let cache = AnisetteSnapshotCache(lifetime: 25)
        let record = AnisetteProvisioningRecord(identifierBase64: "id", adiPBBase64: "adi")
        let url = try serverURL()
        await cache.store(snapshot(record: record), for: url, existingRecord: record, now: start)

        let reused = await cache.recentSnapshot(
            for: url,
            existingRecord: record,
            now: start.addingTimeInterval(24)
        )

        let hit = try XCTUnwrap(reused)
        XCTAssertEqual(hit.bundle.headers["X-Apple-I-MD"], "otp-1")
        XCTAssertEqual(hit.bundle.headers["X-Apple-I-MD-M"], "machine")
        XCTAssertEqual(hit.bundle.headers["X-Apple-I-MD-RINFO"], "17106176")
        XCTAssertEqual(hit.bundle.headers["X-Apple-I-MD-LU"], "local-user")
        XCTAssertEqual(hit.bundle.headers["X-Mme-Device-Id"], "device-id")
        XCTAssertEqual(hit.bundle.clientInfo, "server-client-info")
        XCTAssertEqual(hit.bundle.userAgent, "server-user-agent")
        XCTAssertEqual(hit.record, record)
    }

    func testSnapshotExpiresAtItsLifetimeBecauseOneTimePasswordsAreShortLived() async throws {
        let cache = AnisetteSnapshotCache(lifetime: 25)
        let record = AnisetteProvisioningRecord(identifierBase64: "id")
        let url = try serverURL()
        await cache.store(snapshot(record: record), for: url, existingRecord: record, now: start)

        let justBefore = await cache.recentSnapshot(
            for: url,
            existingRecord: record,
            now: start.addingTimeInterval(24.9)
        )
        let atLifetime = await cache.recentSnapshot(
            for: url,
            existingRecord: record,
            now: start.addingTimeInterval(25)
        )
        let afterwards = await cache.recentSnapshot(
            for: url,
            existingRecord: record,
            now: start.addingTimeInterval(26)
        )

        XCTAssertNotNil(justBefore)
        XCTAssertNil(atLifetime)
        XCTAssertNil(afterwards, "An expired snapshot must stay gone.")
    }

    func testFirstProvisioningSnapshotIsReusedByTheCallerThatPersistedTheNewRecord() async throws {
        let cache = AnisetteSnapshotCache()
        let provisioned = AnisetteProvisioningRecord(identifierBase64: "new-id", adiPBBase64: "adi")
        let url = try serverURL()
        await cache.store(snapshot(record: provisioned), for: url, existingRecord: nil, now: start)

        let beforePersisting = await cache.recentSnapshot(for: url, existingRecord: nil, now: start)
        let afterPersisting = await cache.recentSnapshot(for: url, existingRecord: provisioned, now: start)

        XCTAssertNotNil(beforePersisting)
        XCTAssertNotNil(afterPersisting)
    }

    func testResetOrReplacedRecordNeverReceivesAStaleIdentity() async throws {
        let cache = AnisetteSnapshotCache()
        let current = AnisetteProvisioningRecord(identifierBase64: "id", adiPBBase64: "adi")
        let url = try serverURL()
        await cache.store(snapshot(record: current), for: url, existingRecord: current, now: start)

        let afterReset = await cache.recentSnapshot(for: url, existingRecord: nil, now: start)
        let otherIdentity = await cache.recentSnapshot(
            for: url,
            existingRecord: AnisetteProvisioningRecord(identifierBase64: "different"),
            now: start
        )

        XCTAssertNil(afterReset)
        XCTAssertNil(otherIdentity)
    }

    func testServersDoNotShareSnapshots() async throws {
        let cache = AnisetteSnapshotCache()
        let record = AnisetteProvisioningRecord(identifierBase64: "id")
        let first = try serverURL("first.example.invalid")
        let second = try serverURL("second.example.invalid")
        await cache.store(snapshot(record: record), for: first, existingRecord: record, now: start)

        let other = await cache.recentSnapshot(for: second, existingRecord: record, now: start)

        XCTAssertNil(other)
    }

    func testNewestSnapshotReplacesTheOlderOneForTheSameServer() async throws {
        let cache = AnisetteSnapshotCache()
        let record = AnisetteProvisioningRecord(identifierBase64: "id")
        let url = try serverURL()
        await cache.store(snapshot(otp: "older", record: record), for: url, existingRecord: record, now: start)
        await cache.store(
            snapshot(otp: "newer", record: record),
            for: url,
            existingRecord: record,
            now: start.addingTimeInterval(5)
        )

        let hit = await cache.recentSnapshot(
            for: url,
            existingRecord: record,
            now: start.addingTimeInterval(10)
        )

        XCTAssertEqual(hit?.bundle.headers["X-Apple-I-MD"], "newer")
    }

    func testInvalidationDropsOnlyTheRejectedServer() async throws {
        let cache = AnisetteSnapshotCache()
        let record = AnisetteProvisioningRecord(identifierBase64: "id")
        let rejected = try serverURL("rejected.example.invalid")
        let healthy = try serverURL("healthy.example.invalid")
        await cache.store(snapshot(record: record), for: rejected, existingRecord: record, now: start)
        await cache.store(snapshot(record: record), for: healthy, existingRecord: record, now: start)

        await cache.invalidate(serverURL: rejected)

        let droppedHit = await cache.recentSnapshot(for: rejected, existingRecord: record, now: start)
        let keptHit = await cache.recentSnapshot(for: healthy, existingRecord: record, now: start)
        XCTAssertNil(droppedHit)
        XCTAssertNotNil(keptHit)

        await cache.invalidateAll()
        let clearedHit = await cache.recentSnapshot(for: healthy, existingRecord: record, now: start)
        XCTAssertNil(clearedHit)
    }

    func testOnlyMachineHeaderRejectionsDiscardTheSharedSnapshot() async throws {
        let service = AppleIDSigningService()
        let url = try serverURL("discard.example.invalid")
        let record = AnisetteProvisioningRecord(identifierBase64: "discard-id")
        let rejections: [(error: any Error, discards: Bool)] = [
            (AppleIDAuthenticationError(httpStatusCode: 200, grandSlamCode: "-80045", reason: nil), true),
            (AppleIDAuthenticationError(httpStatusCode: 503, grandSlamCode: nil, reason: nil), true),
            (
                AppleIDPostVerificationError(
                    stage: "GrandSlam token exchange",
                    underlying: AppleIDAuthenticationError(httpStatusCode: 200, grandSlamCode: "-45061", reason: nil)
                ),
                true
            ),
            (AppleIDAuthenticationError(httpStatusCode: 200, grandSlamCode: "-22406", reason: nil), false),
            (AppleIDAuthenticationError(httpStatusCode: 200, grandSlamCode: "-21669", reason: nil), false),
            (CancellationError(), false)
        ]

        for rejection in rejections {
            await AnisetteSnapshotCache.shared.store(
                snapshot(record: record),
                for: url,
                existingRecord: record
            )

            await service.discardAnisetteSnapshotIfRejected(rejection.error, serverURL: url)

            let remaining = await AnisetteSnapshotCache.shared.recentSnapshot(for: url, existingRecord: record)
            XCTAssertEqual(remaining == nil, rejection.discards, "\(rejection.error)")
        }
        await AnisetteSnapshotCache.shared.invalidate(serverURL: url)
    }

    func testOnlyOneCallerPerServerGeneratesAtATime() async throws {
        let cache = AnisetteSnapshotCache()
        let url = try serverURL()
        let otherURL = try serverURL("other.example.invalid")
        let order = TurnOrder()

        await cache.beginGeneration(for: url)
        let waiter = Task {
            await cache.beginGeneration(for: url)
            await order.append("second-started")
            await cache.endGeneration(for: url)
        }
        // A different server never waits for this one.
        await cache.beginGeneration(for: otherURL)
        await cache.endGeneration(for: otherURL)
        try await Task.sleep(for: .milliseconds(80))
        let beforeRelease = await order.events
        XCTAssertEqual(beforeRelease, [])

        await order.append("first-finished")
        await cache.endGeneration(for: url)
        await waiter.value

        let events = await order.events
        XCTAssertEqual(events, ["first-finished", "second-started"])
    }

    func testTheTurnIsFreeAgainWhenNobodyWaits() async throws {
        let cache = AnisetteSnapshotCache()
        let url = try serverURL()

        await cache.beginGeneration(for: url)
        await cache.endGeneration(for: url)
        await cache.beginGeneration(for: url)
        await cache.endGeneration(for: url)
    }
}

private actor TurnOrder {
    private(set) var events: [String] = []

    func append(_ event: String) {
        events.append(event)
    }
}
