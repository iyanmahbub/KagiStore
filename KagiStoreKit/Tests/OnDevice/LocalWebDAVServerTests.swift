//
//  LocalWebDAVServerTests.swift
//  KagiStoreKit
//
//  Copyright © 2027 KagiStore. All rights reserved.
//

import Foundation
import XCTest
@testable import KagiStoreKit

final class LocalWebDAVServerTests: XCTestCase {
    func testSafePathComponentsRejectsTraversalAndEncodedSeparators() {
        XCTAssertNil(LocalWebDAVServer.safePathComponents(for: "/../outside.ipa"))
        XCTAssertNil(LocalWebDAVServer.safePathComponents(for: "/%2e%2e/outside.ipa"))
        XCTAssertNil(LocalWebDAVServer.safePathComponents(for: "/folder%2F..%2Foutside.ipa"))
        XCTAssertNil(LocalWebDAVServer.safePathComponents(for: "/folder%5Coutside.ipa"))
    }

    func testSafePathComponentsAcceptsNestedInboxPaths() {
        XCTAssertEqual(
            LocalWebDAVServer.safePathComponents(for: "/Incoming/Apps/example.ipa"),
            ["Incoming", "Apps", "example.ipa"])
    }

    func testSafePathComponentsRejectsOversizedAndTooDeepPaths() {
        XCTAssertNil(LocalWebDAVServer.safePathComponents(for: "/" + String(repeating: "a", count: 2_050)))
        let deep = "/" + Array(repeating: "folder", count: 65).joined(separator: "/")
        XCTAssertNil(LocalWebDAVServer.safePathComponents(for: deep))
    }

    func testDestinationRequiresSameOriginForAbsoluteWebDAVURLs() {
        XCTAssertEqual(
            LocalWebDAVServer.destinationPath(
                "https://192.0.2.10:47618/Incoming/app.ipa",
                requestHost: "192.0.2.10:47618"),
            "/Incoming/app.ipa")
        XCTAssertEqual(
            LocalWebDAVServer.destinationPath(
                "/Incoming/app.ipa", requestHost: "192.0.2.10:47618"),
            "/Incoming/app.ipa")
        XCTAssertNil(
            LocalWebDAVServer.destinationPath(
                "https://attacker.example:47618/Incoming/app.ipa",
                requestHost: "192.0.2.10:47618"))
        XCTAssertNil(
            LocalWebDAVServer.destinationPath(
                "http://192.0.2.10:47618/Incoming/app.ipa",
                requestHost: "192.0.2.10:47618"))
        XCTAssertNil(
            LocalWebDAVServer.destinationPath(
                "https://192.0.2.10:443/Incoming/app.ipa",
                requestHost: "192.0.2.10:47618"))
    }

    func testServerURLRequiresAnAddress() {
        XCTAssertNil(LocalWebDAVServer.serverURL(address: nil))
        XCTAssertNil(LocalWebDAVServer.serverURL(address: ""))
        XCTAssertEqual(
            LocalWebDAVServer.serverURL(address: "192.0.2.10")?.absoluteString,
            "https://192.0.2.10:47618/")
    }
}
