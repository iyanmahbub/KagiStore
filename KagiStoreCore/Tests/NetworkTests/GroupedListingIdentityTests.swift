// Copyright (c) KagiStore. All rights reserved.

import Storage
import XCTest
@testable import KagiStoreNetwork

final class GroupedListingIdentityTests: XCTestCase {
    func testUngroupedDuplicateBundleListingsHaveDistinctStableIDs() {
        let firstSource = UUID()
        let secondSource = UUID()
        let first = GroupedAppListing(
            bundleIdentifier: "com.example.reader",
            apps: [AppPackage(
                name: "Reader", bundleIdentifier: "com.example.reader", version: "1.0", sourceID: firstSource
            )]
        )
        let second = GroupedAppListing(
            bundleIdentifier: "COM.EXAMPLE.READER",
            apps: [AppPackage(
                name: "Reader", bundleIdentifier: "COM.EXAMPLE.READER", version: "1.0", sourceID: secondSource
            )]
        )

        XCTAssertNotEqual(first.id, second.id)
        XCTAssertEqual(first.sourceCount, 1)
        XCTAssertEqual(second.sourceCount, 1)
        XCTAssertEqual(first.id, GroupedAppListing(
            bundleIdentifier: "com.example.reader",
            apps: [AppPackage(
                name: "Reader", bundleIdentifier: "com.example.reader", version: "1.0", sourceID: firstSource
            )]
        ).id)
    }
}
