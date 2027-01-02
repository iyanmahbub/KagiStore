//
//  SubnetSweepTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// A sweep asks exactly the hosts it says it will, in a fixed order, and
/// refuses a range it cannot ask instead of narrowing it silently.
final class SubnetSweepTests: XCTestCase {
    private func plan(
        _ address: String = "192.168.1.20",
        prefix: Int = 24,
        excluding: [String] = [],
        limit: Int = 254,
        serviceType: String = "_remotepairing._tcp"
    ) -> SubnetSweep.Plan? {
        let decision = SubnetSweep.decide(
            address: address, prefixLength: prefix, excluding: excluding, limit: limit,
            serviceType: serviceType)
        return decision.plan
    }

    private func refusal(
        _ address: String = "192.168.1.20",
        prefix: Int = 24,
        excluding: [String] = [],
        limit: Int = 254,
        serviceType: String = "_remotepairing._tcp"
    ) -> SubnetSweep.Refusal? {
        let decision = SubnetSweep.decide(
            address: address, prefixLength: prefix, excluding: excluding, limit: limit,
            serviceType: serviceType)
        if case .refuse(let refusal) = decision { return refusal }
        return nil
    }

    // MARK: - Addresses

    func testDottedQuadsRoundTrip() {
        XCTAssertEqual(SubnetSweep.Target.parse("192.168.1.20"), 3_232_235_796)
        let parsed = SubnetSweep.Target.parse("192.168.1.20")
        XCTAssertNotNil(parsed)
        XCTAssertEqual(SubnetSweep.Target(address: parsed!).dotted, "192.168.1.20")
        XCTAssertEqual(SubnetSweep.Target(address: 0).dotted, "0.0.0.0")
        XCTAssertEqual(SubnetSweep.Target(address: UInt32.max).dotted, "255.255.255.255")
    }

    func testAddressesThatAreNotDottedQuadsAreRejected() {
        for text in [
            "192.168.1", "192.168.1.", "192.168.1.256", "192.168.1.-1", "192.168.1.a",
            "192.168.1.1.1", "", " ", "0x7f.0.0.1", "192.168.1.0001",
        ] {
            XCTAssertNil(SubnetSweep.Target.parse(text), text)
        }
    }

    // MARK: - The plan

    func testAFullSlashTwentyFourAsksEveryHostExceptNetworkAndBroadcast() {
        guard let plan = plan() else { return XCTFail("a /24 is sweepable") }
        XCTAssertEqual(plan.targets.count, 254)
        XCTAssertEqual(plan.targets.first?.dotted, "192.168.1.1")
        XCTAssertEqual(plan.targets.last?.dotted, "192.168.1.254")
        XCTAssertEqual(plan.omitted, 0)
        XCTAssertTrue(plan.isComplete)
        XCTAssertEqual(plan.subnet.dotted, "192.168.1.0/24")
    }

    func testTheAddressInsideTheSubnetIsNormalizedToItsNetwork() {
        guard let plan = plan("192.168.1.77") else { return XCTFail("a /24 is sweepable") }
        XCTAssertEqual(plan.subnet.dotted, "192.168.1.0/24")
        XCTAssertEqual(plan.targets.first?.dotted, "192.168.1.1")
    }

    func testTheTargetsAreAscending() {
        guard let plan = plan("10.1.2.3", prefix: 28) else { return XCTFail("a /28 is sweepable") }
        XCTAssertEqual(plan.targets.map(\.dotted), (1...14).map { "10.1.2.\($0)" })
    }

    func testThisDeviceIsNotAsked() {
        guard let plan = plan(excluding: ["192.168.1.20"]) else { return XCTFail("a /24 is sweepable") }
        XCTAssertEqual(plan.targets.count, 253)
        XCTAssertEqual(plan.excluded, 1)
        XCTAssertFalse(plan.targets.contains { $0.dotted == "192.168.1.20" })
        XCTAssertTrue(plan.isComplete, "excluding a host is not omitting one")
    }

    func testTheLimitLeavesTheRestForTheNextSweep() {
        guard let plan = plan(excluding: ["192.168.1.20"], limit: 100) else {
            return XCTFail("a /24 is sweepable")
        }
        XCTAssertEqual(plan.targets.count, 100)
        XCTAssertEqual(plan.omitted, 153, "253 hosts in range, 100 asked")
        XCTAssertFalse(plan.isComplete)
        XCTAssertTrue(plan.summary.contains("next sweep"), plan.summary)
    }

    func testExclusionsThatAreNotAddressesAreReported() {
        guard let plan = plan(excluding: ["printer.local", "192.168.1.20"]) else {
            return XCTFail("a /24 is sweepable")
        }
        XCTAssertEqual(plan.ignoredExclusions, ["printer.local"])
        XCTAssertEqual(plan.excluded, 1)
        XCTAssertEqual(plan.targets.count, 253)
    }

    func testPagesCoverThePlanWithoutOverlap() {
        guard let plan = plan() else { return XCTFail("a /24 is sweepable") }
        XCTAssertEqual(plan.pageCount(size: 100), 3)
        XCTAssertEqual(plan.pageCount(size: 254), 1)
        XCTAssertEqual(plan.pageCount(size: 0), 0)
        let paged = (0..<3).flatMap { plan.page($0, size: 100) }
        XCTAssertEqual(paged.map(\.dotted), plan.targets.map(\.dotted))
        XCTAssertTrue(plan.page(3, size: 100).isEmpty)
        XCTAssertTrue(plan.page(-1, size: 100).isEmpty)
    }

    func testTheQueryNameIsTheServiceTypeUnderLocal() {
        guard let plan = plan() else { return XCTFail("a /24 is sweepable") }
        XCTAssertEqual(plan.queryName, "_remotepairing._tcp.local")
        XCTAssertEqual(plan.serviceType, "_remotepairing._tcp")
    }

    // MARK: - Refusals

    func testAnAddressThatIsNotIPv4IsRefused() {
        XCTAssertEqual(refusal("kitchen"), .notAnAddress("kitchen"))
        XCTAssertNil(plan("kitchen"))
    }

    func testASubnetWithoutHostsIsRefused() {
        XCTAssertEqual(refusal(prefix: 31), .noHosts(prefixLength: 31))
        XCTAssertEqual(refusal(prefix: 32), .noHosts(prefixLength: 32))
    }

    func testABroadSweepIsRefused() {
        XCTAssertEqual(refusal(prefix: 8), .prefixOutOfRange(8))
        XCTAssertEqual(refusal(prefix: 15), .prefixOutOfRange(15))
        XCTAssertEqual(refusal(prefix: 16), .tooBroad(hosts: 65_534, limit: SubnetSweep.maximumHosts))
    }

    func testAFullSlashTwentyIsSweepableAtTheTopOfTheRange() {
        guard let plan = plan("10.1.2.3", prefix: 20) else { return XCTFail("a /20 is sweepable") }
        XCTAssertEqual(plan.subnet.hostCount, 4_094)
        XCTAssertEqual(plan.targets.count, 254, "the default limit is one /24")
        XCTAssertEqual(plan.omitted, 3_840)
    }

    func testASweepLimitOutsideTheRangeIsRefused() {
        XCTAssertEqual(refusal(limit: 0), .limitOutOfRange(limit: 0, maximum: 4_096))
        XCTAssertEqual(refusal(limit: 4_097), .limitOutOfRange(limit: 4_097, maximum: 4_096))
    }

    func testAMalformedServiceTypeIsRefused() {
        for type in ["remotepairing._tcp", "_remotepairing", "_remote.pairing._tcp", "_._tcp", "_x._sctp"] {
            XCTAssertEqual(refusal(serviceType: type), .malformedServiceType(type), type)
        }
    }

    func testEverythingExcludedIsRefused() {
        let all = (1...254).map { "192.168.1.\($0)" }
        XCTAssertEqual(refusal(excluding: all), .everythingExcluded(count: 254))
    }

    func testEveryRefusalExplainsAndRecovers() {
        for refusal in [
            SubnetSweep.Refusal.notAnAddress("x"),
            .prefixOutOfRange(0),
            .tooBroad(hosts: 100_000, limit: 4_096),
            .noHosts(prefixLength: 31),
            .limitOutOfRange(limit: 0, maximum: 4_096),
            .malformedServiceType("x"),
            .everythingExcluded(count: 2),
        ] {
            XCTAssertFalse(refusal.title.isEmpty)
            XCTAssertFalse(refusal.recovery.isEmpty)
        }
    }
}
