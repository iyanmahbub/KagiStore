// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import Signing

final class LocalUDIDProfileServerTests: XCTestCase {
    func testProfileServicePayloadRequiresHTTPSAndRequestsExpectedDeviceAttributes() throws {
        let serviceURL = try XCTUnwrap(URL(string: "https://kagi-test.backloop.dev:49152/udid/callback"))
        let data = try LocalUDIDProfileServer.profileServicePayload(
            serviceURL: serviceURL,
            applicationName: "Example App",
            applicationBundleIdentifier: "org.example.app"
        )
        let profile = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
        )
        let content = try XCTUnwrap(profile["PayloadContent"] as? [String: Any])

        XCTAssertEqual(profile["PayloadType"] as? String, "Profile Service")
        XCTAssertEqual(profile["PayloadVersion"] as? Int, 1)
        let payloadUUID = try XCTUnwrap(profile["PayloadUUID"] as? String)
        XCTAssertEqual(payloadUUID, payloadUUID.uppercased())
        XCTAssertNotNil(UUID(uuidString: payloadUUID))
        XCTAssertEqual(profile["PayloadIdentifier"] as? String, "org.example.app.profile-service")
        XCTAssertEqual(profile["PayloadDisplayName"] as? String, "Example App Device UDID")
        XCTAssertEqual(profile["PayloadOrganization"] as? String, "Example App")
        XCTAssertEqual(content["URL"] as? String, serviceURL.absoluteString)
        XCTAssertEqual(content["DeviceAttributes"] as? [String], ["UDID", "PRODUCT", "VERSION", "SERIAL"])
    }

    func testProfileServicePayloadRejectsUnencryptedCallbackURL() throws {
        let httpURL = try XCTUnwrap(URL(string: "http://127.0.0.1:49152/udid/callback"))
        XCTAssertThrowsError(
            try LocalUDIDProfileServer.profileServicePayload(
                serviceURL: httpURL,
                applicationName: "Example App",
                applicationBundleIdentifier: "org.example.app"
            )
        )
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

        let signedCMSLikePayload = Data([0x30, 0x82, 0x01, 0x02]) + Data(xml.utf8) + Data([0x00, 0xFF])
        let udid = try XCTUnwrap(LocalUDIDProfileServer.udid(fromDeviceAttributes: signedCMSLikePayload))
        let redirect = try XCTUnwrap(
            LocalUDIDProfileServer.redirectURL(forUDID: udid, applicationScheme: "kagistore")
        )

        XCTAssertEqual(udid, expected)
        XCTAssertEqual(redirect.absoluteString, "kagistore://udid?udid=\(expected)")
    }

    func testHTTPResponseBuilderUsesProfileHeadersAnd301AppRedirect() throws {
        let profile = Data("profile".utf8)
        let profileResponse = LocalUDIDProfileServer.httpResponse(
            status: "200 OK",
            headers: LocalUDIDProfileServer.profileResponseHeaders,
            body: profile
        )
        let profileText = try XCTUnwrap(String(data: profileResponse, encoding: .utf8))
        XCTAssertTrue(profileText.hasPrefix("HTTP/1.1 200 OK\r\n"))
        XCTAssertTrue(profileText.contains("Content-Type: application/x-apple-aspen-config; charset=utf-8\r\n"))
        XCTAssertTrue(profileText.contains("Content-Disposition: attachment; filename=\"udid.mobileconfig\"\r\n"))
        XCTAssertTrue(profileText.contains("Content-Length: 7\r\n"))
        XCTAssertTrue(profileText.contains("Cache-Control: no-store\r\n"))

        let redirect = try XCTUnwrap(URL(string: "kagistore://udid?value=00008130-0011223344556677"))
        let redirectResponse = LocalUDIDProfileServer.httpResponse(
            status: "301 Moved Permanently",
            headers: LocalUDIDProfileServer.redirectResponseHeaders(for: redirect),
            body: Data()
        )
        let redirectText = try XCTUnwrap(String(data: redirectResponse, encoding: .utf8))
        XCTAssertTrue(redirectText.hasPrefix("HTTP/1.1 301 Moved Permanently\r\n"))
        XCTAssertTrue(redirectText.contains("Location: kagistore://udid?value=00008130-0011223344556677\r\n"))
    }
}
