// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import Signing

final class LocalUDIDProfileServerTests: XCTestCase {
    func testProfileServicePayloadRequestsExpectedDeviceAttributesAndLocalCallbackURL() throws {
        let serviceURL = try XCTUnwrap(URL(string: "http://127.0.0.1:49152/enroll"))
        let data = try LocalUDIDProfileServer.profileServicePayload(serviceURL: serviceURL)
        let profile = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
        )
        let content = try XCTUnwrap(profile["PayloadContent"] as? [String: Any])

        XCTAssertEqual(profile["PayloadType"] as? String, "Configuration")
        XCTAssertEqual(content["PayloadType"] as? String, "Profile Service")
        XCTAssertEqual(content["URL"] as? String, serviceURL.absoluteString)
        XCTAssertEqual(content["DeviceAttributes"] as? [String], ["UDID", "PRODUCT", "VERSION", "SERIAL"])
    }

    func testSignedXMLDeviceAttributesProduceValidatedUDIDAndAppRedirect() throws {
        let expected = "00008130-0011223344556677"
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
          <key>CHALLENGE</key><string>signed-profile-response</string>
          <key>DeviceAttributes</key><dict>
            <key>UDID</key><string>\(expected)</string>
            <key>PRODUCT</key><string>iPhone17,1</string>
            <key>VERSION</key><string>18.0</string>
            <key>SERIAL</key><string>F2L000000000</string>
          </dict>
        </dict></plist>
        """

        let udid = try XCTUnwrap(LocalUDIDProfileServer.udid(fromDeviceAttributes: Data(xml.utf8)))
        let redirect = try XCTUnwrap(
            LocalUDIDProfileServer.redirectURL(forUDID: udid, applicationScheme: "kagistore")
        )

        XCTAssertEqual(udid, expected)
        XCTAssertEqual(redirect.absoluteString, "kagistore://udid?udid=\(expected)")
    }
}
