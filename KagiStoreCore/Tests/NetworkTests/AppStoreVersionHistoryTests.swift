// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import XCTest

final class AppStoreVersionHistoryTests: XCTestCase {
    func testLookupQueriesRespectStorefrontAndInputKind() throws {
        let storefront = try AppStoreStorefront(countryCode: "gb")
        let nameURL = try AppStoreRequestBuilder.lookupURL(for: .name("Example App"), storefront: storefront)
        let nameQuery = try XCTUnwrap(URLComponents(url: nameURL, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(nameURL.path, "/search")
        XCTAssertEqual(nameQuery.first(where: { $0.name == "country" })?.value, "gb")
        XCTAssertEqual(nameQuery.first(where: { $0.name == "term" })?.value, "Example App")

        let bundleURL = try AppStoreRequestBuilder.lookupURL(
            for: .bundleIdentifier("org.example.app"),
            storefront: storefront
        )
        XCTAssertEqual(bundleURL.path, "/lookup")
        XCTAssertTrue(URLComponents(url: bundleURL, resolvingAgainstBaseURL: false)?.queryItems?.contains(
            URLQueryItem(name: "bundleId", value: "org.example.app")
        ) == true)

        let link = try XCTUnwrap(URL(string: "https://apps.apple.com/gb/app/example/id123456789"))
        let linkURL = try AppStoreRequestBuilder.lookupURL(for: .storeLink(link), storefront: storefront)
        XCTAssertTrue(URLComponents(url: linkURL, resolvingAgainstBaseURL: false)?.queryItems?.contains(
            URLQueryItem(name: "id", value: "123456789")
        ) == true)
    }

    func testExternalVersionIDIsExplicitAndSelectionUsesExactID() throws {
        let endpoint = try XCTUnwrap(URL(string: "https://versions.example.test/api/history"))
        let storefront = try AppStoreStorefront(countryCode: "CA")
        let request = try AppStoreRequestBuilder.versionHistoryRequest(
            endpoint: endpoint,
            appID: "987654321",
            storefront: storefront,
            versionID: "external-42"
        )
        let items = try XCTUnwrap(URLComponents(url: XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(items.first(where: { $0.name == "storefront" })?.value, "ca")
        XCTAssertEqual(items.first(where: { $0.name == "appId" })?.value, "987654321")
        XCTAssertEqual(items.first(where: { $0.name == "versionId" })?.value, "external-42")

        let data = Data("""
        {"versions":[
          {"versionId":"external-41","version":"3.9","downloadURL":"https://cdn.example.test/old.ipa"},
          {"versionId":"external-42","version":"4.0","downloadURL":"https://cdn.example.test/current.ipa"}
        ]}
        """.utf8)
        let versions = try AppStoreVersionHistoryCoordinator.decodeVersions(data)
        let selected = try AppStoreVersionHistoryCoordinator.selectVersion(id: "external-42", from: versions)
        XCTAssertEqual(selected.version, "4.0")
        XCTAssertEqual(selected.downloadURL?.absoluteString, "https://cdn.example.test/current.ipa")
        XCTAssertThrowsError(try AppStoreVersionHistoryCoordinator.selectVersion(id: "", from: versions))
        XCTAssertThrowsError(try AppStoreVersionHistoryCoordinator.selectVersion(id: "missing", from: versions))
    }

    func testRejectsInvalidStorefrontAndInsecureHistoryEndpoint() throws {
        XCTAssertThrowsError(try AppStoreStorefront(countryCode: "USA"))
        XCTAssertThrowsError(try AppStoreRequestBuilder.versionHistoryRequest(
            endpoint: URL(string: "http://versions.example.test")!,
            appID: "12",
            storefront: .unitedStates
        ))
    }
}
