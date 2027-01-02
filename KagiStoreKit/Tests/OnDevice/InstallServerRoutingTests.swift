//
//  InstallServerRoutingTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest

@testable import KagiStoreKit

final class InstallServerRoutingTests: XCTestCase {
    func testRequestSelectsOnlyThePackageMatchingItsToken() {
        let first = InstallServer.ServedPackage(
            packageURL: URL(fileURLWithPath: "/tmp/first.ipa"),
            manifestData: Data(),
            token: "token-first")
        let second = InstallServer.ServedPackage(
            packageURL: URL(fileURLWithPath: "/tmp/second.ipa"),
            manifestData: Data(),
            token: "token-second")

        let packages = [
            first.token: first,
            second.token: second,
        ]

        XCTAssertEqual(
            InstallServer.selectServedPackage(
                target: "/app.ipa?token=token-second",
                from: packages)?.token,
            second.token)
        XCTAssertEqual(
            InstallServer.selectServedPackage(
                target: "/manifest.plist?token=token-first",
                from: packages)?.token,
            first.token)
    }

    func testMissingDuplicateAndEmptyTokensAreRejected() {
        let package = InstallServer.ServedPackage(
            packageURL: URL(fileURLWithPath: "/tmp/app.ipa"),
            manifestData: Data(),
            token: "token-one")
        let packages = [package.token: package]

        XCTAssertNil(
            InstallServer.selectServedPackage(
                target: "/app.ipa", from: packages))
        XCTAssertNil(
            InstallServer.selectServedPackage(
                target: "/app.ipa?token=", from: packages))
        XCTAssertNil(
            InstallServer.selectServedPackage(
                target: "/app.ipa?token=token-one&token=token-one",
                from: packages))
        XCTAssertNil(
            InstallServer.selectServedPackage(
                target: "/app.ipa?other=value", from: packages))
    }
}
