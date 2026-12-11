// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import XCTest

final class UDIDEnrollmentServerTests: XCTestCase {
    func testConfigurationProfileContainsProfileServiceEnrollmentPayload() throws {
        let enrollmentURL = try XCTUnwrap(URL(string: "http://127.0.0.1:49152/enroll"))
        let profileData = try UDIDEnrollmentServer.configurationProfile(enrollmentURL: enrollmentURL)
        let profile = try XCTUnwrap(
            try PropertyListSerialization.propertyList(from: profileData, options: [], format: nil) as? [String: Any]
        )
        let content = try XCTUnwrap(profile["PayloadContent"] as? [String: Any])

        XCTAssertEqual(profile["PayloadType"] as? String, "Profile Service")
        XCTAssertEqual(profile["PayloadIdentifier"] as? String, "com.kagistore.udid")
        XCTAssertEqual(profile["PayloadDisplayName"] as? String, "KagiStore Device UDID")
        XCTAssertEqual(content["URL"] as? String, enrollmentURL.absoluteString)
        XCTAssertEqual(content["DeviceAttributes"] as? [String], ["UDID", "PRODUCT", "VERSION", "SERIAL"])
    }

    func testEnrollmentPlistReturnsUDIDRedirect() throws {
        let udid = "00000000-0000000000000001"
        let body = try PropertyListSerialization.data(
            fromPropertyList: ["UDID": udid, "PRODUCT": "iPhone", "VERSION": "18.0"],
            format: .xml,
            options: 0
        )

        let response = UDIDEnrollmentServer.enrollmentResponse(for: body)

        XCTAssertEqual(response.statusCode, 301)
        XCTAssertEqual(response.headers["Location"], "kagistore://udid?udid=\(udid)")
        XCTAssertEqual(UDIDEnrollmentServer.appCallbackURL(for: udid)?.absoluteString, response.headers["Location"])
        XCTAssertNil(UDIDEnrollmentServer.appCallbackURL(for: "not-a-device-udid"))
        XCTAssertEqual(UDIDEnrollmentServer.udid(fromEnrollmentRequest: body), udid)
    }

    func testEnrollmentRejectsMalformedOrUnsupportedUDID() throws {
        let body = try PropertyListSerialization.data(
            fromPropertyList: ["UDID": "not-a-device-identifier"],
            format: .xml,
            options: 0
        )

        XCTAssertEqual(UDIDEnrollmentServer.enrollmentResponse(for: body).statusCode, 400)
        XCTAssertNil(UDIDEnrollmentServer.udid(fromEnrollmentRequest: Data("not a plist".utf8)))
    }
}
