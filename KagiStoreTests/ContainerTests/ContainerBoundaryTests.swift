//
//  ContainerBoundaryTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

/// Guest app manifests are stable Codable values.
final class ContainerBoundaryTests: XCTestCase {
    func testManifestRoundTrip() throws {
        let manifest = GuestAppManifest(
            bundleIdentifier: "com.example.guest",
            displayName: "Guest", hostContainer: "host.app")
        let data = try JSONEncoder().encode(manifest)
        let decoded = try JSONDecoder().decode(
            GuestAppManifest.self,
            from: data)
        XCTAssertEqual(decoded, manifest)
        XCTAssertEqual(decoded.id, "com.example.guest")
    }
}
