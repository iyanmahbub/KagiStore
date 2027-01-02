//
//  ProvisioningApplicationIdentifierTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import XCTest
@testable import KagiStoreKit

final class ProvisioningApplicationIdentifierTests: XCTestCase {
    func testExactGrantMatchesOnlyItsBundleIdentifier() throws {
        let grant = try XCTUnwrap(
            ProvisioningApplicationIdentifier(
                rawValue: "TEAM123456.com.example.app",
                appIDPrefix: "TEAM123456"))
        XCTAssertTrue(grant.covers("com.example.app"))
        XCTAssertFalse(grant.covers("com.example.app.extension"))
        XCTAssertFalse(grant.covers("com.example.other"))
    }

    func testUnrestrictedGrantCoversValidBundleIdentifiers() throws {
        let grant = try XCTUnwrap(
            ProvisioningApplicationIdentifier(
                rawValue: "TEAM123456.*",
                appIDPrefix: "TEAM123456"))
        XCTAssertTrue(grant.covers("com.example.app"))
        XCTAssertTrue(grant.covers("org.sample.tool"))
        XCTAssertFalse(grant.covers(""))
        XCTAssertFalse(grant.covers("com..app"))
    }

    func testScopedGrantCoversDescendantsButNotItsNamespaceRoot() throws {
        let grant = try XCTUnwrap(
            ProvisioningApplicationIdentifier(
                rawValue: "TEAM123456.com.example.*",
                appIDPrefix: "TEAM123456"))
        XCTAssertFalse(grant.covers("com.example"))
        XCTAssertTrue(grant.covers("com.example.app"))
        XCTAssertTrue(grant.covers("com.example.app.share"))
        XCTAssertFalse(grant.covers("com.examples.app"))
        XCTAssertFalse(grant.covers("com.other.app"))
    }

    func testApplicationPrefixIsIndependentFromTeamIdentifier() throws {
        let grant = try XCTUnwrap(
            ProvisioningApplicationIdentifier(
                rawValue: "LEGACY1234.com.example.app",
                appIDPrefix: "LEGACY1234"))
        XCTAssertTrue(grant.covers("com.example.app"))
        XCTAssertNil(
            ProvisioningApplicationIdentifier(
                rawValue: "LEGACY1234.com.example.app",
                appIDPrefix: "TEAM123456"))
    }

    func testMalformedGrantAndBundleComponentsAreRejected() {
        XCTAssertNil(
            ProvisioningApplicationIdentifier(
                rawValue: "TEAM123456.",
                appIDPrefix: "TEAM123456"))
        XCTAssertNil(
            ProvisioningApplicationIdentifier(
                rawValue: "TEAM123456.com..example.*",
                appIDPrefix: "TEAM123456"))
        XCTAssertNil(
            ProvisioningApplicationIdentifier(
                rawValue: "TEAM123456.com.example.*.child",
                appIDPrefix: "TEAM123456"))
        let grant = ProvisioningApplicationIdentifier(
            rawValue: "TEAM123456.*",
            appIDPrefix: "TEAM123456")
        XCTAssertFalse(grant?.covers("com.example.bad_name") ?? true)
        XCTAssertFalse(grant?.covers(".com.example") ?? true)
    }
}
