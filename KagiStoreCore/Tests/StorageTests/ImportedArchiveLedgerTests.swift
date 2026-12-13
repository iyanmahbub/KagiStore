// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import Storage

final class ImportedArchiveLedgerTests: XCTestCase {
    func testAnArchiveIsClaimedOnlyOnce() throws {
        let ledger = ImportedArchiveLedger(defaults: try isolatedDefaults())
        let archive = URL(fileURLWithPath: "/tmp/ledger/App.ipa")

        XCTAssertFalse(ledger.contains(archive))
        XCTAssertTrue(ledger.claim(archive))
        XCTAssertTrue(ledger.contains(archive))
        XCTAssertFalse(ledger.claim(archive))
    }

    func testDifferentArchivesAreClaimedSeparately() throws {
        let ledger = ImportedArchiveLedger(defaults: try isolatedDefaults())

        XCTAssertTrue(ledger.claim(URL(fileURLWithPath: "/tmp/ledger/One.ipa")))
        XCTAssertTrue(ledger.claim(URL(fileURLWithPath: "/tmp/ledger/Two.ipa")))
        XCTAssertFalse(ledger.claim(URL(fileURLWithPath: "/tmp/ledger/One.ipa")))
    }

    func testEquivalentPathsAreTheSameArchive() throws {
        let ledger = ImportedArchiveLedger(defaults: try isolatedDefaults())

        XCTAssertTrue(ledger.claim(URL(fileURLWithPath: "/tmp/ledger/folder/../App.ipa")))
        XCTAssertFalse(ledger.claim(URL(fileURLWithPath: "/tmp/ledger/App.ipa")))
    }

    func testTheOldestRecordsAreDroppedWhenTheLimitIsReached() throws {
        let ledger = ImportedArchiveLedger(defaults: try isolatedDefaults(), limit: 3)
        let archives = (1...4).map { URL(fileURLWithPath: "/tmp/ledger/App\($0).ipa") }

        for archive in archives {
            XCTAssertTrue(ledger.claim(archive))
        }

        XCTAssertFalse(ledger.contains(archives[0]))
        XCTAssertTrue(archives.dropFirst().allSatisfy { ledger.contains($0) })
    }

    func testRecordsSurviveCreatingANewLedgerOverTheSameDefaults() throws {
        let defaults = try isolatedDefaults()
        let archive = URL(fileURLWithPath: "/tmp/ledger/Persisted.ipa")

        XCTAssertTrue(ImportedArchiveLedger(defaults: defaults).claim(archive))

        XCTAssertFalse(ImportedArchiveLedger(defaults: defaults).claim(archive))
    }

    private func isolatedDefaults() throws -> UserDefaults {
        let name = "ImportedArchiveLedgerTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
        return defaults
    }
}
