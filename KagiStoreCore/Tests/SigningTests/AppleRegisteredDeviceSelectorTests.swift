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

    func testDoesNotReturnUnsupportedMacOrMalformedIdentifier() {
        let devices = [
            AppleRegisteredDevice(udid: "AAAAAAAA-BBBBBBBBBBBBBBBB", name: "Mac mini", deviceClass: "Mac"),
            AppleRegisteredDevice(udid: "bad-id", name: "iPhone", deviceClass: "iPhone")
        ]
        XCTAssertNil(AppleRegisteredDeviceSelector.select(from: devices, preferredName: "iPhone"))
    }
}
