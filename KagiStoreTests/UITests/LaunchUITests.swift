// Copyright (c) KagiStore. All rights reserved.

import XCTest

@MainActor
final class LaunchUITests: XCTestCase {
    func testFivePrimaryTabsAreAvailable() {
        let app = launchApp()
        for tab in ["Discover", "Library", "Home", "Certificates", "Search"] {
            XCTAssertTrue(primaryTab(tab, in: app).waitForExistence(timeout: 8), "Missing primary tab: \(tab)")
        }
        primaryTab("Library", in: app).tap()
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 5))
        primaryTab("Certificates", in: app).tap()
        XCTAssertTrue(app.staticTexts["UI Test Identity"].waitForExistence(timeout: 5))
    }

    func testDiscoverStorefrontOpensProductPageOffline() {
        let app = launchApp()
        primaryTab("Discover", in: app).tap()
        XCTAssertTrue(app.textFields["discover.searchField"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.navigationBars["Discover"].exists)
        let fixture = app.buttons["discover.app.com.kagistore.fixture"].firstMatch
        scrollTo(fixture, in: app)
        XCTAssertTrue(fixture.waitForExistence(timeout: 8))
        XCTAssertTrue(fixture.isHittable)
        fixture.tap()
        XCTAssertTrue(app.staticTexts["Information"].waitForExistence(timeout: 5))
        let informationHeadings = app.staticTexts.matching(
            NSPredicate(format: "label == %@", "Information")
        )
        XCTAssertEqual(informationHeadings.count, 1)
        XCTAssertTrue(app.staticTexts["com.kagistore.fixture"].exists)
        XCTAssertTrue(app.buttons["Share app"].exists)
        XCTAssertFalse(app.staticTexts["Bundle inspection"].exists)
    }

    func testSearchQueryAndFilterControlsRespond() {
        let app = launchApp()
        primaryTab("Search", in: app).tap()
        let searchField = app.searchFields.firstMatch
        XCTAssertTrue(searchField.waitForExistence(timeout: 5))
        searchField.tap()
        searchField.typeText("Fixture App")
        XCTAssertTrue(app.staticTexts["Fixture App"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Official Stock"].exists)
        app.buttons["Official Stock"].tap()
        XCTAssertTrue(app.buttons["Official Stock"].isSelected)
    }

    func testLibrarySigningSheetAndFileTransferSheetOpen() {
        let app = launchApp()
        primaryTab("Library", in: app).tap()
        let sign = app.buttons["Sign"].firstMatch
        XCTAssertTrue(sign.waitForExistence(timeout: 5))
        sign.tap()
        XCTAssertTrue(app.navigationBars["Sign Library Fixture"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()

        app.buttons["More Library actions"].tap()
        app.buttons["LAN / WebDAV Transfer"].tap()
        XCTAssertTrue(app.navigationBars["Files"].waitForExistence(timeout: 5))
    }

    func testCertificatesHealthFixtureAndSettingsLiveLogToggle() {
        let app = launchApp()
        primaryTab("Certificates", in: app).tap()
        XCTAssertTrue(app.staticTexts["UI Test Identity"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Not verified yet"].exists)

        let settings = launchApp(arguments: ["--uitesting-settings"])
        XCTAssertTrue(settings.navigationBars["Settings"].waitForExistence(timeout: 8))
        let storageGroup = settings.descendants(matching: .any)
            .matching(identifier: "settings.group.storageBackupsAbout").firstMatch
        scrollTo(storageGroup, in: settings)
        XCTAssertTrue(storageGroup.waitForExistence(timeout: 5))
        storageGroup.tap()
        let liveLogsToggle = settings.switches["Show Live Logs During Install"]
        scrollTo(liveLogsToggle, in: settings)
        XCTAssertTrue(liveLogsToggle.waitForExistence(timeout: 5))
        let initialValue = liveLogsToggle.value as? String
        liveLogsToggle.tap()
        XCTAssertNotEqual(liveLogsToggle.value as? String, initialValue)
    }

    func testSelfTestRunnerStreamsResultsAndCopiesReport() {
        let app = launchApp(arguments: ["--uitesting-settings"])
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 8))
        let storageGroup = app.descendants(matching: .any)
            .matching(identifier: "settings.group.storageBackupsAbout").firstMatch
        scrollTo(storageGroup, in: app)
        XCTAssertTrue(storageGroup.waitForExistence(timeout: 5))
        storageGroup.tap()
        let runButton = app.buttons["selfTest.run"]
        scrollTo(runButton, in: app)
        XCTAssertTrue(runButton.waitForExistence(timeout: 5))
        runButton.tap()
        let routeResult = app.staticTexts["All twelve feature routes"]
        scrollTo(routeResult, in: app)
        XCTAssertTrue(routeResult.waitForExistence(timeout: 10))
        let archiveResult = app.staticTexts["Synthetic .ipa/.tipa archive and signing-plan dry-run"]
        scrollTo(archiveResult, in: app)
        XCTAssertTrue(archiveResult.waitForExistence(timeout: 10))
        let coreSkipped = app.staticTexts["Core signing"]
        scrollTo(coreSkipped, in: app)
        XCTAssertTrue(coreSkipped.waitForExistence(timeout: 10))
        let remotePairingSkipped = app.staticTexts["Remote Pairing tunnel"]
        scrollTo(remotePairingSkipped, in: app)
        XCTAssertTrue(remotePairingSkipped.waitForExistence(timeout: 10))
        let copyButton = app.buttons["selfTest.copyReport"]
        scrollTo(copyButton, in: app)
        XCTAssertTrue(copyButton.waitForExistence(timeout: 10))
    }

    private func primaryTab(_ title: String, in app: XCUIApplication) -> XCUIElement {
        let nativeTab = app.tabBars.buttons[title]
        if nativeTab.waitForExistence(timeout: 2) { return nativeTab }
        return app.buttons[title]
    }

    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<8 {
            if element.isHittable { return }
            app.swipeUp()
        }
    }

    private func launchApp(arguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting"] + arguments
        app.launch()
        return app
    }
}
