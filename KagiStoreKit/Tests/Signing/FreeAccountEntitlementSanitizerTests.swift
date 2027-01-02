//
//  FreeAccountEntitlementSanitizerTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest

@testable import KagiStoreKit

final class FreeAccountEntitlementSanitizerTests: XCTestCase {
    private let sanitizer = FreeAccountEntitlementSanitizer()

    private func values(_ report: FreeAccountEntitlementSanitizer.Report) -> [String: Any] {
        (try? report.entitlements.propertyListValues()) ?? [:]
    }

    func testACleanRequestIsLeftExactlyAsItWas() {
        let request = EntitlementOverrides([
            "application-identifier": "TEAM1234.com.example.app",
            "get-task-allow": true,
        ])
        let report = sanitizer.sanitize(request)
        XCTAssertTrue(report.isUnchanged)
        XCTAssertEqual(report.summary, "")
        XCTAssertEqual(values(report).count, 2)
    }

    func testAPaidCapabilityIsRemovedWithItsReason() {
        let request = EntitlementOverrides([
            "com.apple.developer.healthkit": true,
            "get-task-allow": true,
        ])
        let report = sanitizer.sanitize(request)
        XCTAssertEqual(report.removals.map(\.key), ["com.apple.developer.healthkit"])
        XCTAssertEqual(report.removals.first?.cause, .paidMembershipOnly)
        XCTAssertNil(values(report)["com.apple.developer.healthkit"])
        XCTAssertEqual(values(report)["get-task-allow"] as? Bool, true)
        XCTAssertEqual(
            report.summary,
            "Adjusted 1 entitlement for a free Apple Account: com.apple.developer.healthkit.")
    }

    func testProductionPushIsNarrowedRatherThanRemoved() {
        let request = EntitlementOverrides(["aps-environment": "production"])
        let report = sanitizer.sanitize(request)
        XCTAssertEqual(values(report)["aps-environment"] as? String, "development")
        XCTAssertEqual(report.removals.first?.cause, .productionPush)
        XCTAssertEqual(report.removals.first?.previousValue, "production")
    }

    func testDevelopmentPushIsAlreadyCorrect() {
        let request = EntitlementOverrides(["aps-environment": "development"])
        XCTAssertTrue(sanitizer.sanitize(request).isUnchanged)
    }

    func testAKeyTheProfileGrantsIsNeverTouched() {
        let request = EntitlementOverrides([
            "com.apple.developer.healthkit": true,
            "com.apple.developer.icloud-services": ["CloudKit"],
        ])
        let report = sanitizer.sanitize(
            request,
            profileGrants: [
                "com.apple.developer.healthkit",
                "com.apple.developer.icloud-services",
            ])
        XCTAssertTrue(report.isUnchanged)
        XCTAssertEqual(values(report).count, 2)
    }

    func testEveryRemovalIsReportedInKeyOrder() {
        let request = EntitlementOverrides([
            "com.apple.developer.siri": true,
            "beta-reports-active": true,
            "com.apple.developer.homekit": true,
        ])
        let report = sanitizer.sanitize(request)
        XCTAssertEqual(
            report.removals.map(\.key),
            [
                "beta-reports-active",
                "com.apple.developer.homekit",
                "com.apple.developer.siri",
            ])
        XCTAssertEqual(report.removals.last?.cause, .paidMembershipOnly)
        XCTAssertEqual(report.removals.first?.cause, .appStoreOnly)
        XCTAssertTrue(values(report).isEmpty)
    }

    func testTheExplanationNamesTheKeyAndTheReason() {
        let report = sanitizer.sanitize(
            EntitlementOverrides(["com.apple.developer.in-app-payments": ["merchant.com.example"]]))
        let removal = try? XCTUnwrap(report.removals.first)
        XCTAssertEqual(removal?.previousValue, "1 item")
        XCTAssertEqual(
            removal?.explanation,
            "com.apple.developer.in-app-payments (was 1 item) — "
                + "Apple grants this capability to paid memberships only")
    }

    func testAnUnreadableRequestIsReturnedUntouched() {
        let broken = EntitlementOverrides(["not-a-plist": AnyObject()])
        let report = sanitizer.sanitize(broken)
        XCTAssertTrue(report.isUnchanged)
        XCTAssertEqual(report.entitlements, broken)
    }

    func testTheTableNeverOverlapsAndIsSortedByTheReport() {
        XCTAssertTrue(
            FreeAccountEntitlementSanitizer.paidMembershipOnlyKeys
                .isDisjoint(with: FreeAccountEntitlementSanitizer.appStoreOnlyKeys))
        for key in FreeAccountEntitlementSanitizer.paidMembershipOnlyKeys {
            XCTAssertTrue(key.hasPrefix("com.apple.developer."), key)
        }
    }
}
