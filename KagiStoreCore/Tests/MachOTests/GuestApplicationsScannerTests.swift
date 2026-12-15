// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreMachO
import XCTest

final class GuestApplicationsScannerTests: XCTestCase {
    func testScannerReadsMetadataAsSnapshotAndExcludesMainQueues() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let app = root.appendingPathComponent("Sample.app", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let plist: [String: Any] = [
            "CFBundleDisplayName": "Sample Guest",
            "CFBundleIdentifier": "org.example.sample",
            "CFBundleShortVersionString": "2.4.1",
            "CFBundleVersion": "241"
        ]
        let bytes = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try bytes.write(to: app.appendingPathComponent("Info.plist"))

        let result = GuestApplicationsScanner.scan(folderURL: root)
        XCTAssertEqual(result.state, .snapshot)
        let guest = try XCTUnwrap(result.applications.first)
        XCTAssertEqual(guest.displayName, "Sample Guest")
        XCTAssertEqual(guest.bundleIdentifier, "org.example.sample")
        XCTAssertEqual(guest.marketingVersion, "2.4.1")
        XCTAssertEqual(guest.buildNumber, "241")
        XCTAssertEqual(guest.state, .snapshot)
        XCTAssertFalse(guest.isEligibleForMainSigningQueue)
        XCTAssertFalse(guest.isEligibleForMainInstallationQueue)
        XCTAssertTrue(FileManager.default.fileExists(atPath: app.appendingPathComponent("Info.plist").path))
    }

    func testUnreadableBundlesRemainVisibleAsUnreadableSnapshots() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let app = root.appendingPathComponent("Broken.app", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let result = GuestApplicationsScanner.scan(folderURL: root)
        let guest = try XCTUnwrap(result.applications.first)
        XCTAssertEqual(guest.displayName, "Broken")
        XCTAssertNil(guest.bundleIdentifier)
        guard case .unreadable = guest.state else { return XCTFail("Expected explicit unreadable state") }
    }

    func testBookmarkRoundTripsForSelectedFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bookmark = try GuestApplicationsScanner.makeBookmark(for: root)
        let result = GuestApplicationsScanner.scan(bookmarkData: bookmark)
        XCTAssertEqual(result.folderName, root.lastPathComponent)
        XCTAssertEqual(result.state, .snapshot)
    }
}
