// Copyright (c) KagiStore. All rights reserved.

import XCTest
@testable import Signing

final class AppleRegisteredDeviceSelectorTests: XCTestCase {
    func testPrefersMatchingDeviceNameAcrossRegisteredMobileDevices() {
        let devices = [
            AppleRegisteredDevice(udid: "AAAAAAAA-BBBBBBBBBBBBBBBB", name: "Work iPhone", deviceClass: "iPhone"),
            AppleRegisteredDevice(udid: "CCCCCCCC-DDDDDDDDDDDDDDDD", name: "Personal iPad", deviceClass: "iPad"),
            AppleRegisteredDevice(udid: "EEEEEEEE-FFFFFFFFFFFFFFFF", name: "MacBook", deviceClass: "Mac")
        ]

        XCTAssertEqual(
            AppleRegisteredDeviceSelector.select(from: devices, preferredName: "Personal iPad"),
            "CCCCCCCC-DDDDDDDDDDDDDDDD"
        )
    }

    func testMatchesTheCurrentDeviceFamilyWhenANameIsUnavailable() {
        let devices = [
            AppleRegisteredDevice(udid: "AAAAAAAA-BBBBBBBBBBBBBBBB", name: "Phone", deviceClass: "iPhone"),
            AppleRegisteredDevice(udid: "CCCCCCCC-DDDDDDDDDDDDDDDD", name: "Tablet", deviceClass: "iPad")
        ]

        XCTAssertEqual(
            AppleRegisteredDeviceSelector.select(
                from: devices,
                preferredName: "",
                currentDeviceModel: "iPhone"
            ),
            "AAAAAAAA-BBBBBBBBBBBBBBBB"
        )
    }

    func testDoesNotGuessWhenMultipleCurrentFamilyDevicesMatch() {
        let devices = [
            AppleRegisteredDevice(udid: "AAAAAAAA-BBBBBBBBBBBBBBBB", name: "Work", deviceClass: "iPhone"),
            AppleRegisteredDevice(udid: "CCCCCCCC-DDDDDDDDDDDDDDDD", name: "Personal", deviceClass: "iPhone")
        ]

        XCTAssertNil(
            AppleRegisteredDeviceSelector.select(
                from: devices,
                preferredName: "",
                currentDeviceModel: "iPhone"
            )
        )
    }

    func testNoManualUDIDUsesPortalDeviceAfterSignIn() {
        let portalUDID = "00008130-0011223344556677"
        XCTAssertEqual(AppleIDDeviceUDIDResolver.resolve(requestedUDID: nil, registeredUDID: portalUDID), portalUDID)
    }

    func testDoesNotReturnUnsupportedMacOrMalformedIdentifier() {
        let devices = [
            AppleRegisteredDevice(udid: "AAAAAAAA-BBBBBBBBBBBBBBBB", name: "Mac mini", deviceClass: "Mac"),
            AppleRegisteredDevice(udid: "bad-id", name: "iPhone", deviceClass: "iPhone")
        ]
        XCTAssertNil(AppleRegisteredDeviceSelector.select(from: devices, preferredName: "iPhone"))
    }
}
