//
//  AppleWWDRTrustPolicyTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class AppleWWDRTrustPolicyTests: XCTestCase {
    func testPinnedWWDRFingerprintAllowlist() {
        XCTAssertTrue(
            AppleWWDRTrustPolicy.isPinnedSHA256(
                "ce057691d730f89ca25e916f7335f4c8a15713dcd273a658c024023f8eb809c2"))
        XCTAssertTrue(
            AppleWWDRTrustPolicy.isPinnedSHA256(
                "bdd4ed6e74691f0c2bfd01be0296197af1379e0418e2d300efa9c3bef642ca30"))
        XCTAssertFalse(AppleWWDRTrustPolicy.isPinnedSHA256(String(repeating: "0", count: 64)))
    }

    func testAppleRootPinAllowlist() {
        XCTAssertTrue(
            AppleWWDRTrustPolicy.isPinnedAppleRootSHA256(
                "63343ABFB89A6A03EBB57E9B3F5FA7BE7C4F5C756F3017B3A8C488C3653E9179"))
        XCTAssertTrue(
            AppleWWDRTrustPolicy.isPinnedAppleRootSHA256(
                "b0b1730ecbc7ff4505142c49f1295e6eda6bcaed7e2c68c5be91b5a11001f024"))
        XCTAssertFalse(
            AppleWWDRTrustPolicy.isPinnedAppleRootSHA256(
                String(repeating: "0", count: 64)))
        XCTAssertFalse(
            AppleWWDRTrustPolicy.isPinnedAppleRootSHA256(
                "ce057691d730f89ca25e916f7335f4c8a15713dcd273a658c024023f8eb809c2"))
    }
}
