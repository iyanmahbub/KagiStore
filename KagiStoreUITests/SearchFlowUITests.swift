//
//  SearchFlowUITests.swift
//  KagiStoreUITests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest

/// The Apps tab hosts the store browse — the surface search filters
/// over — and opens from the root tab bar.
final class SearchFlowUITests: XCTestCase {
    @MainActor
    func testAppsBrowseOpens() {
        let app = XCUIApplication()
        app.launch()
        let apps = app.tabBars.buttons["Apps"]
        XCTAssertTrue(apps.waitForExistence(timeout: 15))
        apps.tap()
        XCTAssertTrue(
            app.staticTexts["store.root.apps"].waitForExistence(timeout: 10),
            "Apps browse should be visible on the Apps tab")
    }

    @MainActor
    func testSearchScopeRailOffersDistinctContentAreas() {
        let app = XCUIApplication()
        app.launch()
        let search = app.tabBars.buttons["Search"]
        XCTAssertTrue(search.waitForExistence(timeout: 15))
        search.tap()

        let all = app.buttons["search.scope.all"]
        let apps = app.buttons["search.scope.apps"]
        let library = app.buttons["search.scope.library"]
        XCTAssertTrue(all.waitForExistence(timeout: 10))
        XCTAssertTrue(apps.exists)
        XCTAssertTrue(library.exists)

        library.tap()
        XCTAssertTrue(library.isSelected)
    }

    @MainActor
    func testGlobalSearchShowsEmptyResultsAndCanClearTheQuery() {
        let app = XCUIApplication()
        app.launch()
        let search = app.tabBars.buttons["Search"]
        XCTAssertTrue(search.waitForExistence(timeout: 15))
        search.tap()
        XCTAssertTrue(app.staticTexts["store.root.search"].waitForExistence(timeout: 10))
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("kagistore-unmatched-search-938274")
        XCTAssertTrue(app.staticTexts["No Results"].waitForExistence(timeout: 10))
        let clear = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Clear")).firstMatch
        XCTAssertTrue(clear.waitForExistence(timeout: 10))
        clear.tap()
        let cleared = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: clear)
        XCTAssertEqual(XCTWaiter.wait(for: [cleared], timeout: 10), .completed)
        XCTAssertTrue(field.exists)
    }

    @MainActor
    func testNonCatalogScopeShowsItsOwnSearchPrompt() {
        let app = XCUIApplication()
        app.launch()
        let search = app.tabBars.buttons["Search"]
        XCTAssertTrue(search.waitForExistence(timeout: 15))
        search.tap()

        let library = app.buttons["search.scope.library"]
        XCTAssertTrue(library.waitForExistence(timeout: 10))
        library.tap()

        XCTAssertTrue(app.descendants(matching: .any)["search.scope.prompt"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Browse Categories"].exists)
        XCTAssertFalse(app.staticTexts["No Results"].exists)
    }
}
