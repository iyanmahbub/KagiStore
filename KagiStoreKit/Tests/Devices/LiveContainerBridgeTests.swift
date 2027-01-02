//
//  LiveContainerBridgeTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class LiveContainerBridgeTests: XCTestCase {
    func testBuildsDocumentedInstallURLForNewestInstalledVariant() throws {
        let archiveURL = try XCTUnwrap(
            URL(string: "https://127.0.0.1:9443/package/opaque-token.ipa"))
        let handoff = try LiveContainerBridge().handoff(
            archiveURL: archiveURL,
            installedSchemes: ["livecontainer", "livecontainer3"])
        let url = try XCTUnwrap(handoff.url)
        let components = try XCTUnwrap(
            URLComponents(url: url, resolvingAgainstBaseURL: false))

        XCTAssertEqual(handoff.variant, .v3)
        XCTAssertEqual(components.scheme, "livecontainer3")
        XCTAssertEqual(components.host, "install")
        XCTAssertEqual(components.queryItems?.filter { $0.name == "url" }.count, 1)
        XCTAssertEqual(
            components.queryItems?.first(where: { $0.name == "url" })?.value,
            archiveURL.absoluteString)
        XCTAssertFalse(
            components.queryItems?.contains(where: {
                $0.name == "callback"
            }) ?? false)
    }

    func testRejectsHTTPAndCredentialBearingArchiveURLs() throws {
        XCTAssertThrowsError(
            try LiveContainerBridge().handoff(
                archiveURL: URL(string: "http://example.com/app.ipa")!,
                installedSchemes: ["livecontainer"]))
        XCTAssertThrowsError(
            try LiveContainerBridge().handoff(
                archiveURL: URL(string: "https://user:secret@example.com/app.ipa")!,
                installedSchemes: ["livecontainer"]))
    }

    func testRequiresAnInstalledContainerVariant() throws {
        let archiveURL = URL(fileURLWithPath: "/tmp/app.ipa")
        XCTAssertThrowsError(
            try LiveContainerBridge().handoff(
                archiveURL: archiveURL, installedSchemes: []))
    }
}
