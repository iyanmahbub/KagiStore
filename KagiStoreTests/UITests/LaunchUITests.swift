// Copyright (c) KagiStore. All rights reserved.

import XCTest

@MainActor
final class LaunchUITests: XCTestCase {
    func testFourPrimaryTabsAreAvailable() {
        let app = launchApp()
        for tab in ["Discover", "Library", "Home", "Certificates"] {
            XCTAssertTrue(primaryTabButton(tab, in: app).waitForExistence(timeout: 8), "Missing primary tab: \(tab)")
        }
        tapPrimaryTab("Library", in: app)
        XCTAssertTrue(app.staticTexts["Library Fixture"].waitForExistence(timeout: 8))
        tapPrimaryTab("Certificates", in: app)
        let identity = app.buttons["vault.identity.certificate:3DF16AE5-4C9E-4E1C-BF71-5A3F0164AA6A"]
        XCTAssertTrue(identity.waitForExistence(timeout: 15))
    }

    func testDiscoverStorefrontOpensProductPageOffline() {
        let app = launchApp()
        tapPrimaryTab("Discover", in: app)
        let fixture = app.buttons["discover.app.com.kagistore.fixture"]
        scrollTo(fixture, in: app)
        XCTAssertTrue(fixture.waitForExistence(timeout: 8))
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

    func testDetachedSearchPillOpensSearchAndFiltersRespond() {
        let app = launchApp()
        let searchButton = app.buttons["universal-search-button"]
        XCTAssertTrue(searchButton.waitForExistence(timeout: 8))
        searchButton.tap()
        XCTAssertTrue(app.navigationBars["Search"].waitForExistence(timeout: 5))
        let searchField = app.searchFields.firstMatch
        XCTAssertTrue(searchField.waitForExistence(timeout: 5))
        searchField.tap()
        searchField.typeText("Fixture App")
        let fixture = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS[c] %@", "Fixture App")
        ).firstMatch
        XCTAssertTrue(fixture.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Official Stock"].exists)
        app.buttons["Official Stock"].tap()
        XCTAssertTrue(app.buttons["Official Stock"].isSelected)
    }

    func testLibrarySigningSheetAndFileTransferSheetOpen() {
        let app = launchApp()
        tapPrimaryTab("Library", in: app)
        let sign = app.buttons["Sign"].firstMatch
        XCTAssertTrue(sign.waitForExistence(timeout: 5))
        sign.tap()
        XCTAssertTrue(app.navigationBars["Sign Library Fixture"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()

        app.descendants(matching: .any)["library.more-actions"].tap()
        app.buttons["LAN / WebDAV Transfer"].tap()
        XCTAssertTrue(app.navigationBars["Files"].waitForExistence(timeout: 5))
    }

    func testCertificatesHealthFixtureAndSettingsLiveLogToggle() {
        let app = launchApp()
        tapPrimaryTab("Certificates", in: app)
        let identity = app.buttons["vault.identity.certificate:3DF16AE5-4C9E-4E1C-BF71-5A3F0164AA6A"]
        XCTAssertTrue(identity.waitForExistence(timeout: 15))
        XCTAssertTrue(identity.label.localizedCaseInsensitiveContains("Active"))

        let settings = launchApp(arguments: ["--uitesting-settings"])
        XCTAssertTrue(settings.navigationBars["Settings"].waitForExistence(timeout: 8))
        openStorageAndAboutSettings(in: settings)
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
        openStorageAndAboutSettings(in: app)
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

    private func openStorageAndAboutSettings(in app: XCUIApplication) {
        let groupTitle = app.staticTexts["Storage, Backups & About"]
        let settingsList = app.tables.firstMatch
        for _ in 0..<10 where !groupTitle.isHittable {
            if settingsList.exists {
                settingsList.swipeUp()
            } else {
                app.swipeUp()
            }
        }
        XCTAssertTrue(groupTitle.waitForExistence(timeout: 8), "Missing Storage, Backups & About settings group")
        XCTAssertTrue(groupTitle.isHittable, "Storage, Backups & About settings group is not hittable")
        groupTitle.tap()
    }

    private func primaryTabButton(_ title: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons["primary-tab.\(title.lowercased())"]
    }

    private func tapPrimaryTab(_ title: String, in app: XCUIApplication) {
        let button = primaryTabButton(title, in: app)
        XCTAssertTrue(button.waitForExistence(timeout: 8), "Missing primary tab: \(title)")
        if button.isHittable {
            button.tap()
            return
        }

        XCTAssertTrue(button.exists && !button.frame.isEmpty, "Primary tab is not visible: \(title)")
        guard button.exists && !button.frame.isEmpty else { return }
        button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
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
        let fixtureStatus = app.staticTexts["ui-test-fixtures-ready"]
        XCTAssertTrue(fixtureStatus.waitForExistence(timeout: 15))
        XCTAssertEqual(fixtureStatus.label, "UI Test Fixtures Ready 1/1/1/1")
        return app
    }
}
