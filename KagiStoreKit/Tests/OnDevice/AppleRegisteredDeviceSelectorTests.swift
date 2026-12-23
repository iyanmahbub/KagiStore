//
//  AppleRegisteredDeviceSelectorTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class AppleRegisteredDeviceSelectorTests: XCTestCase {
    private let phoneUDID = "0123456789ABCDEF0123456789ABCDEF01234567"
    private let ipadUDID = "ABCDEF0123456789ABCDEF01"

    func testUniquePreferredSupportedDeviceIsSelected() {
        let devices = [
            AppleRegisteredDevice(udid: phoneUDID, name: "My iPhone", deviceClass: "iPhone"),
            AppleRegisteredDevice(udid: ipadUDID, name: "Travel iPad", deviceClass: "iPad"),
        ]
        XCTAssertEqual(
            AppleRegisteredDeviceSelector.select(
                from: devices,
                preferredName: "travel",
                currentDeviceModel: "iPad Pro"),
            "ABCDEF01-23456789ABCDEF01")
    }

    func testAmbiguousOrUnsupportedDevicesDoNotGuess() {
        let devices = [
            AppleRegisteredDevice(udid: phoneUDID, name: "Phone One", deviceClass: "iPhone"),
            AppleRegisteredDevice(udid: String(repeating: "A", count: 40), name: "Phone Two", deviceClass: "iPhone"),
            AppleRegisteredDevice(udid: String(repeating: "B", count: 40), name: "Mac", deviceClass: "Mac"),
        ]
        XCTAssertNil(AppleRegisteredDeviceSelector.select(from: devices, preferredName: "missing"))
        XCTAssertEqual(AppleRegisteredDeviceSelector.select(from: devices, preferredName: "Phone One"), phoneUDID)
    }

    func testResolverPrefersRequestedSupportedUDIDAndFallsBackToRegistered() {
        XCTAssertEqual(
            AppleIDDeviceUDIDResolver.resolve(requestedUDID: "bad", registeredUDID: phoneUDID),
            phoneUDID)
        XCTAssertEqual(
            AppleIDDeviceUDIDResolver.resolve(requestedUDID: ipadUDID, registeredUDID: phoneUDID),
            "ABCDEF01-23456789ABCDEF01")
        XCTAssertNil(AppleIDDeviceUDIDResolver.resolve(requestedUDID: "bad", registeredUDID: "also bad"))
    }
}
