// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import KagiStoreNetwork

final class UniversalSearchEngineTests: XCTestCase {
    func testFuzzySearchRanksPrefixBeforeTypoMatches() async {
        let engine = UniversalSearchEngine()
        await engine.replaceIndex(with: [
            document("exact", name: "Dleta Emulator"),
            document("fuzzy", name: "Delta Utilities"),
            document("other", name: "Remote Utilities")
        ])

        let results = await engine.search("dleta")

        XCTAssertEqual(results.first?.representative.title, "Dleta Emulator")
        XCTAssertTrue(results.contains { $0.representative.title == "Delta Utilities" })
        XCTAssertFalse(results.contains { $0.representative.title == "Remote Utilities" })
    }

    func testCatalogResultsDeduplicateAndChooseHighestSemanticVersion() async {
        let engine = UniversalSearchEngine()
        let firstSource = UUID()
        let secondSource = UUID()
        let local = document("installed", name: "Delta Emulator", domain: .library, bundleID: "com.test.delta")
        let low = document(
            "older", name: "Delta Emulator", bundleID: "com.test.delta", version: "1.9.0", sourceID: firstSource
        )
        let high = document(
            "newer", name: "Delta Emulator", bundleID: "COM.TEST.DELTA", version: "1.10.0", sourceID: secondSource
        )
        await engine.replaceIndex(with: [low, high, local])

        let results = await engine.search("Delta")
        let catalog = results.filter { $0.domain == .catalog }

        XCTAssertEqual(catalog.count, 1)
        XCTAssertEqual(catalog.first?.representative.version, "1.10.0")
        XCTAssertEqual(catalog.first?.sources.count, 2)
        XCTAssertEqual(catalog.first?.isInLibrary, true)
        XCTAssertEqual(results.count, 1)
    }

    func testCatalogFiltersForTrustCompatibilityAndPackageSize() async {
        let engine = UniversalSearchEngine()
        let source = UUID()
        let eligible = document(
            "eligible",
            name: "Utility App",
            bundleID: "com.test.eligible",
            sourceID: source,
            size: 40 * 1_024 * 1_024,
            minimumOS: "16.0",
            freeReady: true,
            official: true,
            tweaked: false
        )
        let ineligible = document(
            "ineligible",
            name: "Utility App",
            sourceID: UUID(),
            size: 150 * 1_024 * 1_024,
            minimumOS: "18.0",
            freeReady: false,
            official: false,
            tweaked: true
        )
        await engine.replaceIndex(with: [eligible, ineligible], pinnedSourceIDs: [source])
        let filters = UniversalSearchFilters(
            pinnedSourcesOnly: true,
            freeAccountReady: true,
            officialStockOnly: true,
            stockOnly: true,
            under100MB: true,
            compatibleWithIOS17: true,
            scope: .catalog
        )

        let results = await engine.search("utility", filters: filters)

        XCTAssertEqual(results.map(\.id), ["catalog-com.test.eligible"])
    }

    func testSortModesUseDatesSizesAndSemanticVersions() async {
        let engine = UniversalSearchEngine()
        let older = document(
            "older",
            name: "Example App",
            bundleID: "com.test.older",
            version: "2.9",
            date: Date(timeIntervalSince1970: 10),
            size: 20
        )
        let newer = document(
            "newer", name: "Example App", bundleID: "com.test.newer", version: "2.10",
            date: Date(timeIntervalSince1970: 20), size: 40
        )
        await engine.replaceIndex(with: [older, newer])

        let byDateFilters = UniversalSearchFilters(scope: .catalog, sort: .recentlyUpdated)
        let bySizeFilters = UniversalSearchFilters(scope: .catalog, sort: .smallestSize)
        let byVersionFilters = UniversalSearchFilters(scope: .catalog, sort: .highestVersion)
        let byDate = await engine.search("example", filters: byDateFilters)
        let bySize = await engine.search("example", filters: bySizeFilters)
        let byVersion = await engine.search("example", filters: byVersionFilters)

        XCTAssertEqual(byDate.first?.representative.id, "newer")
        XCTAssertEqual(bySize.first?.representative.id, "older")
        XCTAssertEqual(byVersion.first?.representative.id, "newer")
    }

    private func document(
        _ id: String,
        name: String,
        domain: UniversalSearchDomain = .catalog,
        bundleID: String? = "com.test.\(UUID().uuidString.lowercased())",
        version: String? = "1.0",
        sourceID: UUID? = nil,
        date: Date? = nil,
        size: Int64? = 2_000,
        minimumOS: String? = "17.0",
        freeReady: Bool? = true,
        official: Bool = true,
        tweaked: Bool? = false
    ) -> UniversalSearchDocument {
        UniversalSearchDocument(
            id: id,
            domain: domain,
            title: name,
            bundleIdentifier: bundleID,
            version: version,
            updatedAt: date,
            fileSizeBytes: size,
            minimumOSVersion: minimumOS,
            isFreeAccountCompatible: freeReady,
            isOfficialSource: official,
            isTweaked: tweaked,
            sourceID: sourceID
        )
    }
}
