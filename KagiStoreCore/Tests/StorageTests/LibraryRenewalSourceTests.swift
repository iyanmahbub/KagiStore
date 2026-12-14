// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import Storage

final class LibraryRenewalSourceTests: XCTestCase {
    private let source = URL(fileURLWithPath: "/library/ImportedIPAs/App.ipa")
    private let signed = URL(fileURLWithPath: "/library/SignedIPAs/App-signed.ipa")

    func testPrefersThePristineSourceWhileItExists() {
        let app = makeApp(kind: "signed", archive: signed, original: source)

        let result = app.renewalSource { _ in true }

        XCTAssertEqual(result, LibraryRenewalSource(archive: source, isPreviouslySigned: false))
    }

    func testFallsBackToTheSignedArchiveWhenTheSourceFileIsGone() {
        let app = makeApp(kind: "signed", archive: signed, original: source)

        let result = app.renewalSource { $0 == self.signed }

        XCTAssertEqual(result, LibraryRenewalSource(archive: signed, isPreviouslySigned: true))
    }

    func testFallsBackToTheSignedArchiveWhenTheSourceReferenceWasCleared() {
        let app = makeApp(kind: "signed", archive: signed, original: nil)

        let result = app.renewalSource { _ in true }

        XCTAssertEqual(result, LibraryRenewalSource(archive: signed, isPreviouslySigned: true))
    }

    func testReturnsNilWhenNoArchiveRemainsOnDisk() {
        XCTAssertNil(makeApp(kind: "signed", archive: signed, original: source).renewalSource { _ in false })
        XCTAssertNil(makeApp(kind: "signed", archive: nil, original: nil).renewalSource { _ in true })
    }

    func testAMissingSourceIsNotReusedThroughTheArchiveURL() {
        let app = makeApp(kind: "imported", archive: source, original: source)

        XCTAssertNil(app.renewalSource { _ in false })
    }

    func testUnsignedRecordsTreatTheirOnlyArchiveAsPristine() {
        let app = makeApp(kind: "imported", archive: source, original: nil)

        let result = app.renewalSource { _ in true }

        XCTAssertEqual(result, LibraryRenewalSource(archive: source, isPreviouslySigned: false))
    }

    private func makeApp(kind: String, archive: URL?, original: URL?) -> StoredLibraryApp {
        StoredLibraryApp(
            name: "Fixture",
            bundleIdentifier: "com.example.fixture",
            version: "1.0",
            originKind: kind,
            archiveURL: archive,
            originalArchiveURL: original
        )
    }
}
