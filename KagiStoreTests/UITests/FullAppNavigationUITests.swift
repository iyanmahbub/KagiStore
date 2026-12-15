// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest

/// UI-level coverage built around the app's deterministic `--uitesting` launch fixtures.
///
/// The fixture Library record intentionally has no archive or private signing identity. These
/// tests verify the real navigation/preflight boundaries and never mint credentials, install
/// profiles, or write production Keychain material on a developer device.
@MainActor
final class FullAppNavigationUITests: XCTestCase {
    func testTwelveDomainNavigationCrawlInLightAndDarkWithScreenshots() {
        for appearance in ["light", "dark"] {
            let app = launchApp(appearance: appearance)
            XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 10))
            attachScreenshot(of: app, named: "\(appearance)-home")

            for tab in ["Discover", "Library", "Certificates"] {
                let tabButton = primaryTabButton(tab, in: app)
                XCTAssertTrue(tabButton.waitForExistence(timeout: 8), "Missing primary tab: \(tab)")
                tapPrimaryTab(tab, in: app)
                attachScreenshot(of: app, named: "\(appearance)-\(slug(tab))")
            }
            let searchButton = app.buttons["universal-search-button"]
            XCTAssertTrue(searchButton.waitForExistence(timeout: 8), "Missing detached Search action")
            searchButton.tap()
            XCTAssertTrue(app.navigationBars["Search"].waitForExistence(timeout: 8))
            attachScreenshot(of: app, named: "\(appearance)-search")
            app.buttons["Done"].tap()

            // Downloads is a real sheet reached from the Library action menu.
            tapPrimaryTab("Library", in: app)
            let libraryActions = app.descendants(matching: .any)["library.more-actions"]
            XCTAssertTrue(libraryActions.waitForExistence(timeout: 8))
            libraryActions.tap()
            let downloadsAction = app.buttons["Downloads"]
            XCTAssertTrue(downloadsAction.waitForExistence(timeout: 5))
            downloadsAction.tap()
            XCTAssertTrue(app.navigationBars["Downloads"].waitForExistence(timeout: 8))
            attachScreenshot(of: app, named: "\(appearance)-downloads")
            app.buttons["Done"].tap()

            // Settings is reached from the actual profile/settings toolbar control on Home.
            tapPrimaryTab("Home", in: app)
            let settingsButton = app.buttons.matching(
                NSPredicate(format: "label CONTAINS[c] %@", "Settings")
            ).firstMatch
            XCTAssertTrue(settingsButton.waitForExistence(timeout: 8), "Home must expose Settings")
            settingsButton.tap()
            XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 8))
            attachScreenshot(of: app, named: "\(appearance)-settings")

            let appearanceGroup = app.buttons["General & Appearance"]
            scrollTo(appearanceGroup, in: app)
            XCTAssertTrue(appearanceGroup.waitForExistence(timeout: 5))
            appearanceGroup.tap()
            XCTAssertTrue(app.navigationBars["General & Appearance"].waitForExistence(timeout: 8))

            // The real More Tools settings section links to the secondary app domains.
            for (linkTitle, navigationTitle) in [
                ("Games, Pairing & JIT", "Games & JIT"),
                ("App Studio", "App Studio"),
                ("Files & Transfer", "Files"),
                ("Updates", "Updates"),
                ("Sources & News", "Sources")
            ] {
                let link = app.buttons.matching(
                    NSPredicate(format: "label CONTAINS[c] %@", linkTitle)
                ).firstMatch
                scrollTo(link, in: app)
                XCTAssertTrue(link.waitForExistence(timeout: 6), "Missing Settings route: \(linkTitle)")
                link.tap()
                XCTAssertTrue(app.navigationBars[navigationTitle].waitForExistence(timeout: 8))
                attachScreenshot(of: app, named: "\(appearance)-\(slug(navigationTitle))")
                goBack(in: app)
                XCTAssertTrue(app.navigationBars["General & Appearance"].waitForExistence(timeout: 6))
            }

            goBack(in: app)
            XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 6))
            app.buttons["Done"].tap()
            XCTAssertTrue(app.navigationBars["Home"].waitForExistence(timeout: 6))
            app.terminate()
        }
    }

    func testLibrarySigningAndClonePreflightStayRecoverableWithoutARealIdentity() {
        let app = launchApp()
        tapPrimaryTab("Library", in: app)
        XCTAssertTrue(app.staticTexts["Library Fixture"].waitForExistence(timeout: 8))

        let signButton = app.buttons["library-app.sign.com.kagistore.libraryfixture"]
        XCTAssertTrue(signButton.waitForExistence(timeout: 8))
        signButton.tap()
        XCTAssertTrue(app.navigationBars["Sign Library Fixture"].waitForExistence(timeout: 8))
        attachScreenshot(of: app, named: "signing-preflight-without-credential-fixture")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 5))

        let rowActions = app.buttons["More app actions"].firstMatch
        XCTAssertTrue(rowActions.waitForExistence(timeout: 5))
        rowActions.tap()
        let cloneAction = app.buttons["Create batch clones…"]
        XCTAssertTrue(cloneAction.waitForExistence(timeout: 5))
        XCTAssertFalse(cloneAction.isEnabled, "Cloning must remain unavailable without a source IPA")
        XCTAssertEqual(app.state, .runningForeground)
    }

    func testOfflineFixtureSurvivesBackgroundForegroundAndFixtureReseed() {
        let app = launchApp()
        tapPrimaryTab("Discover", in: app)
        let fixture = app.buttons["discover.app.com.kagistore.fixture"]
        scrollTo(fixture, in: app)
        XCTAssertTrue(fixture.waitForExistence(timeout: 8))

        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(primaryTabButton("Discover", in: app).waitForExistence(timeout: 8))
        scrollTo(fixture, in: app)
        XCTAssertTrue(fixture.waitForExistence(timeout: 8))

        app.terminate()
        app.launchArguments = ["--uitesting"]
        app.launch()
        let fixtureStatus = app.staticTexts["ui-test-fixtures-ready"]
        XCTAssertTrue(fixtureStatus.waitForExistence(timeout: 15))
        XCTAssertEqual(fixtureStatus.label, "UI Test Fixtures Ready 1/1/1/1")
        tapPrimaryTab("Discover", in: app)
        scrollTo(fixture, in: app)
        XCTAssertTrue(fixture.waitForExistence(timeout: 20))
    }

    func testPrimaryNavigationAccessibilityAndDetachedSearch() {
        let app = launchApp()
        for tab in ["Home", "Discover", "Library", "Certificates"] {
            let button = primaryTabButton(tab, in: app)
            XCTAssertTrue(button.waitForExistence(timeout: 8), "Missing primary destination: \(tab)")
            XCTAssertEqual(button.label, tab)
            tapPrimaryTab(tab, in: app)
            XCTAssertTrue(
                button.exists && !button.frame.isEmpty,
                "Primary destination disappeared after selection: \(tab)"
            )
        }
        let searchButton = app.buttons["universal-search-button"]
        XCTAssertTrue(searchButton.waitForExistence(timeout: 8))
        XCTAssertEqual(searchButton.label, "Search")
        searchButton.tap()
        XCTAssertTrue(app.navigationBars["Search"].waitForExistence(timeout: 8))
    }

    func testLaunchAndPrimaryNavigationPerformance() {
        measure(metrics: [XCTClockMetric(), XCTMemoryMetric(), XCTCPUMetric()]) {
            let app = launchApp()
            XCTAssertTrue(primaryTabButton("Home", in: app).waitForExistence(timeout: 10))
            tapPrimaryTab("Discover", in: app)
            XCTAssertTrue(app.staticTexts["Discover"].waitForExistence(timeout: 5))
            XCTAssertEqual(app.state, .runningForeground)
            app.terminate()
        }
    }

    func testFortyFiveSecondDeterministicChaosMonkeyDoesNotCrash() {
        let app = launchApp()
        let destinations = ["Home", "Discover", "Library", "Certificates"]
        let deadline = Date().addingTimeInterval(45)
        var state: UInt64 = 0x4B414749

        while Date() < deadline && app.state == .runningForeground {
            // Fixed-seed xorshift gives reproducible randomized navigation sequences.
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            let destination = destinations[Int(state % UInt64(destinations.count))]
            let button = primaryTabButton(destination, in: app)
            if button.exists && !button.frame.isEmpty {
                button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            } else {
                app.swipeDown()
            }
        }

        XCTAssertEqual(app.state, .runningForeground, "Randomized navigation must not terminate KagiStore")
        XCTAssertTrue(app.navigationBars.firstMatch.exists)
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

    private func launchApp(appearance: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting"]
        if let appearance {
            // UserDefaults' argument domain sets NavigationShell's actual appearanceStyle key.
            app.launchArguments += ["-appearanceStyle", appearance]
        }
        app.launch()
        let fixtureStatus = app.staticTexts["ui-test-fixtures-ready"]
        XCTAssertTrue(fixtureStatus.waitForExistence(timeout: 15))
        XCTAssertEqual(fixtureStatus.label, "UI Test Fixtures Ready 1/1/1/1")
        return app
    }

    private func attachScreenshot(of app: XCUIApplication, named name: String) {
        guard app.state == .runningForeground else { return }
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<12 where !element.isHittable {
            app.swipeUp()
        }
    }

    private func goBack(in app: XCUIApplication) {
        let backButton = app.navigationBars.buttons.firstMatch
        XCTAssertTrue(backButton.waitForExistence(timeout: 5), "Expected a visible navigation back control")
        backButton.tap()
    }

    private func slug(_ value: String) -> String {
        value.lowercased().replacingOccurrences(of: " ", with: "-")
    }
}
