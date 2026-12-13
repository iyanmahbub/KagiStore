// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import Storage

final class LibraryAppSignedMergeTests: XCTestCase {
    private let source = URL(fileURLWithPath: "/library/ImportedIPAs/App.ipa")
    private let signedArchive = URL(fileURLWithPath: "/library/SignedIPAs/App-signed.ipa")

    func testTheUnsignedEntryBecomesTheSignedAppAndForgetsTheRemovedSource() throws {
        let unsigned = StoredLibraryApp(
            name: "App",
            bundleIdentifier: "com.example.app",
            version: "1.0",
            originKind: "imported",
            archiveURL: source,
            originalArchiveURL: source,
            minimumOSVersion: "16.0"
        )
        let certificateID = UUID()
        let expiration = Date(timeIntervalSinceNow: 7 * 86_400)
        let signed = StoredLibraryApp(
            name: "App Clone",
            bundleIdentifier: "com.example.app.clone",
            version: "1.0.1",
            originKind: "signed",
            archiveURL: signedArchive,
            originalArchiveURL: source,
            signedCertificateID: certificateID,
            signingIdentityName: "Developer",
            signedViaAppleID: true,
            signedAt: .now,
            expirationDate: expiration,
            injectedTweakNames: ["Tweak.dylib"],
            customEntitlementsXML: "<plist/>",
            cloneSuffix: "2"
        )
        let originalID = unsigned.id
        let addedAt = unsigned.addedAt

        unsigned.adoptSignedResult(of: signed)

        XCTAssertEqual(unsigned.id, originalID)
        XCTAssertEqual(unsigned.addedAt, addedAt)
        XCTAssertEqual(unsigned.originKind, "signed")
        XCTAssertEqual(unsigned.name, "App Clone")
        XCTAssertEqual(unsigned.bundleIdentifier, "com.example.app.clone")
        XCTAssertEqual(unsigned.version, "1.0.1")
        XCTAssertEqual(unsigned.archiveURL, signedArchive)
        XCTAssertNil(unsigned.originalArchiveURL)
        XCTAssertEqual(unsigned.minimumOSVersion, "16.0")
        XCTAssertEqual(unsigned.signedCertificateID, certificateID)
        XCTAssertEqual(unsigned.signingIdentityName, "Developer")
        XCTAssertTrue(unsigned.signedViaAppleID)
        XCTAssertEqual(unsigned.expirationDate, expiration)
        XCTAssertEqual(unsigned.injectedTweakNames, ["Tweak.dylib"])
        XCTAssertEqual(unsigned.customEntitlementsXML, "<plist/>")
        XCTAssertEqual(unsigned.cloneSuffix, "2")
    }

    func testAMergedEntryRenewsFromItsSignedArchiveBecauseTheSourceIsGone() {
        let unsigned = StoredLibraryApp(
            name: "App",
            bundleIdentifier: "com.example.app",
            version: "1.0",
            originKind: "imported",
            archiveURL: source,
            originalArchiveURL: source
        )
        let signed = StoredLibraryApp(
            name: "App",
            bundleIdentifier: "com.example.app",
            version: "1.0",
            originKind: "signed",
            archiveURL: signedArchive,
            originalArchiveURL: source
        )

        unsigned.adoptSignedResult(of: signed)

        XCTAssertEqual(
            unsigned.renewalSource { $0 == self.signedArchive },
            LibraryRenewalSource(archive: signedArchive, isPreviouslySigned: true)
        )
    }
}
