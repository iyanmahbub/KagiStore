//
//  RemoteServiceDiscoveryDeviceSessionTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class RemoteServiceDiscoveryDeviceSessionTests: XCTestCase {
    func testBrowseResultsAreNormalizedAndSorted() throws {
        let entries: [[String: Any]] = [
            [
                "CFBundleIdentifier": "com.example.zeta",
                "CFBundleDisplayName": "Zeta",
                "CFBundleShortVersionString": "2.1",
            ],
            [
                "CFBundleIdentifier": "com.example.alpha",
                "CFBundleName": "Alpha",
                "CFBundleVersion": "7",
            ],
            [
                "CFBundleIdentifier": "com.example.zeta",
                "CFBundleDisplayName": "Duplicate",
            ],
        ]
        let apps = try RemoteServiceDiscoveryDeviceSession.mapBrowseResults(entries)
        XCTAssertEqual(
            apps.map(\.bundleIdentifier),
            [
                "com.example.alpha", "com.example.zeta",
            ])
        XCTAssertEqual(apps[0].name, "Alpha")
        XCTAssertEqual(apps[0].versionString, "7")
        XCTAssertEqual(apps[1].versionString, "2.1")
        XCTAssertFalse(
            apps[0].isSideloaded,
            "InstallationProxy does not prove which distribution channel installed an app")
    }

    func testBrowseResultsRejectMissingOrUnsafeBundleIdentity() {
        XCTAssertThrowsError(
            try RemoteServiceDiscoveryDeviceSession.mapBrowseResults([
                ["CFBundleDisplayName": "Missing identifier"]
            ]))
        XCTAssertThrowsError(
            try RemoteServiceDiscoveryDeviceSession.mapBrowseResults([
                ["CFBundleIdentifier": "com.example.bad\0id"]
            ]))
    }

    func testBrowseResultsEnforceResultLimit() {
        let entries = Array(
            repeating: ["CFBundleIdentifier": "com.example.app"] as [String: Any],
            count: RemoteServiceDiscoveryInstallationProxyClient.maximumBrowseResults + 1
        )
        XCTAssertThrowsError(try RemoteServiceDiscoveryDeviceSession.mapBrowseResults(entries))
    }
}
