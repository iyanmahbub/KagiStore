//
//  LibraryEntryProfileExpiryTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class LibraryEntryProfileExpiryTests: XCTestCase {
    func testExtensionProfileExpiryRecordsRoundTrip() throws {
        let mainExpiry = Date(timeIntervalSince1970: 2_100_000_000)
        let extensionExpiry = Date(timeIntervalSince1970: 2_110_000_000)
        let entry = LibraryEntry(
            bundleIdentifier: "com.example.reader",
            name: "Reader",
            versionString: "2.0",
            origin: .file,
            status: .installed,
            profileExpiry: mainExpiry,
            embeddedProfileExpiries: [
                .init(bundleIdentifier: "com.example.reader", expiresAt: mainExpiry),
                .init(bundleIdentifier: "com.example.reader.share", expiresAt: extensionExpiry),
            ])
        let decoded = try JSONDecoder().decode(
            LibraryEntry.self, from: JSONEncoder().encode(entry))
        XCTAssertEqual(decoded.embeddedProfileExpiries.count, 2)
        XCTAssertEqual(
            decoded.embeddedProfileExpiries.first(where: {
                $0.bundleIdentifier == "com.example.reader.share"
            })?.expiresAt,
            extensionExpiry)
    }

    func testLegacyLibraryEntryDefaultsToNoPerExtensionExpiryRecords() throws {
        let data = """
            {
              "bundleIdentifier":"com.example.reader",
              "name":"Reader",
              "versionString":"1.0",
              "origin":{"file":{}},
              "status":"installed"
            }
            """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(LibraryEntry.self, from: data)
        XCTAssertTrue(decoded.embeddedProfileExpiries.isEmpty)
    }
}
