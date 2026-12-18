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
            XCTAssertTrue(app.navigationBars["Today"].waitForExistence(timeout: 10))
            attachScreenshot(of: app, named: "\(appearance)-today")

            for tab in ["Games", "Apps", "Signer", "Search"] {
                let tabButton = primaryTabButton(tab, in: app)
                XCTAssertTrue(tabButton.waitForExistence(timeout: 8), "Missing primary tab: \(tab)")
                tapPrimaryTab(tab, in: app)
                attachScreenshot(of: app, named: "\(appearance)-\(slug(tab))")
                let profileButton = app.buttons["profile-avatar"]
                XCTAssertTrue(profileButton.waitForExistence(timeout: 8), "\(tab) must expose the profile control")
                profileButton.tap()
                XCTAssertTrue(app.navigationBars["Account"].waitForExistence(timeout: 8))
                app.buttons["Done"].tap()
            }
            tapPrimaryTab("Today", in: app)
            app.buttons["profile-avatar"].tap()
            XCTAssertTrue(app.navigationBars["Account"].waitForExistence(timeout: 8))
            app.buttons["Certificates & Identity Vault"].tap()
            XCTAssertTrue(app.navigationBars["Certificates"].waitForExistence(timeout: 8))
            attachScreenshot(of: app, named: "\\(appearance)-certificates")
            goBack(in: app)
            app.buttons["Done"].tap()

            // Downloads remains available from the Signer import/tools menu.
            tapPrimaryTab("Signer", in: app)
            let importMenu = app.buttons["Import"]
            XCTAssertTrue(importMenu.waitForExistence(timeout: 8))
            importMenu.tap()
            let downloadsAction = app.buttons["Downloads"]
            XCTAssertTrue(downloadsAction.waitForExistence(timeout: 5))
            downloadsAction.tap()
            XCTAssertTrue(app.navigationBars["Downloads"].waitForExistence(timeout: 8))
            attachScreenshot(of: app, named: "\(appearance)-downloads")
            app.buttons["Done"].tap()

            // Account is reached from the profile control and exposes every settings group.
            tapPrimaryTab("Today", in: app)
            let profileButton = app.buttons["profile-avatar"]
            XCTAssertTrue(profileButton.waitForExistence(timeout: 8), "Today must expose the account profile")
            profileButton.tap()
            XCTAssertTrue(app.navigationBars["Account"].waitForExistence(timeout: 8))
            for (linkTitle, destinationTitle) in [
                ("Downloads", "Downloads"),
                ("Updates", "Updates"),
                ("Sources", "Sources")
            ] {
                let quickLink = app.buttons[linkTitle]
                XCTAssertTrue(quickLink.waitForExistence(timeout: 6), "Missing Account quick link: \(linkTitle)")
                quickLink.tap()
                XCTAssertTrue(app.navigationBars[destinationTitle].waitForExistence(timeout: 8))
                goBack(in: app)
                XCTAssertTrue(app.navigationBars["Account"].waitForExistence(timeout: 6))
            }
            let settingsLink = app.buttons["All Settings"]
            XCTAssertTrue(settingsLink.waitForExistence(timeout: 8))
            settingsLink.tap()
            XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 8))
            attachScreenshot(of: app, named: "\(appearance)-settings")

            let appearanceGroup = app.buttons["General & Appearance"]
            scrollTo(appearanceGroup, in: app)
            XCTAssertTrue(appearanceGroup.waitForExistence(timeout: 5))
            appearanceGroup.tap()
            XCTAssertTrue(app.navigationBars["General & Appearance"].waitForExistence(timeout: 8))

            // The real More Tools settings section links to the secondary app domains.
            for (linkTitle, navigationTitle) in [
                ("Games, Pairing & JIT", "Games"),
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
            XCTAssertTrue(app.navigationBars["Account"].waitForExistence(timeout: 6))
            app.buttons["Done"].tap()
            XCTAssertTrue(app.navigationBars["Today"].waitForExistence(timeout: 6))
            app.terminate()
        }
    }

    func testLibrarySigningAndClonePreflightStayRecoverableWithoutARealIdentity() {
        let app = launchApp()
        tapPrimaryTab("Signer", in: app)
        XCTAssertTrue(app.staticTexts["Library Fixture"].waitForExistence(timeout: 8))

        let signButton = app.buttons["library-app.sign.com.kagistore.libraryfixture"]
        XCTAssertTrue(signButton.waitForExistence(timeout: 8))
        signButton.tap()
        XCTAssertTrue(app.navigationBars["Sign Library Fixture"].waitForExistence(timeout: 8))
        attachScreenshot(of: app, named: "signing-preflight-without-credential-fixture")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.navigationBars["Signer"].waitForExistence(timeout: 5))

        let rowActions = app.buttons["More app actions"].firstMatch
        XCTAssertTrue(rowActions.waitForExistence(timeout: 5))
        rowActions.tap()
        let cloneAction = app.buttons["Create batch clones…"]
        XCTAssertTrue(cloneAction.waitForExistence(timeout: 5))
        XCTAssertFalse(cloneAction.isEnabled, "Cloning must remain unavailable without a source IPA")
        XCTAssertEqual(app.state, .runningForeground)
    }

    func testAppDetailShowsSideloadingReadinessBadges() {
        let app = launchApp()
        tapPrimaryTab("Apps", in: app)
        let fixture = app.buttons["storefront.app.com.kagistore.fixture"]
        scrollTo(fixture, in: app)
        XCTAssertTrue(fixture.waitForExistence(timeout: 8))
        fixture.tap()

        XCTAssertTrue(app.navigationBars["Fixture App"].waitForExistence(timeout: 8))
        let compatibilityBadge = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "Compatible with this iOS version"))
            .firstMatch
        XCTAssertTrue(compatibilityBadge.waitForExistence(timeout: 5))
        let sourceBadge = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "Independent source"))
            .firstMatch
        XCTAssertTrue(sourceBadge.waitForExistence(timeout: 5))
        attachScreenshot(of: app, named: "app-detail-sideloading-readiness")

        goBack(in: app)
        let recentlyViewedHeading = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Recently Viewed"))
            .firstMatch
        scrollTo(recentlyViewedHeading, in: app)
        XCTAssertTrue(recentlyViewedHeading.waitForExistence(timeout: 5))
    }

    func testOfflineFixtureSurvivesBackgroundForegroundAndFixtureReseed() {
        let app = launchApp()
        tapPrimaryTab("Apps", in: app)
        let fixture = app.buttons["storefront.app.com.kagistore.fixture"]
        scrollTo(fixture, in: app)
        XCTAssertTrue(fixture.waitForExistence(timeout: 8))

        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(primaryTabButton("Apps", in: app).waitForExistence(timeout: 8))
        scrollTo(fixture, in: app)
        XCTAssertTrue(fixture.waitForExistence(timeout: 8))

        app.terminate()
        app.launchArguments = ["--uitesting"]
        app.launch()
        let fixtureStatus = app.staticTexts["ui-test-fixtures-ready"]
        XCTAssertTrue(fixtureStatus.waitForExistence(timeout: 15))
        XCTAssertEqual(fixtureStatus.label, "UI Test Fixtures Ready 1/1/1/1")
        tapPrimaryTab("Apps", in: app)
        scrollTo(fixture, in: app)
        XCTAssertTrue(fixture.waitForExistence(timeout: 20))
    }

    func testFivePrimaryNavigationTabsAreAccessibleInOrder() {
        let app = launchApp()
        for tab in ["Today", "Games", "Apps", "Signer", "Search"] {
            let button = primaryTabButton(tab, in: app)
            XCTAssertTrue(button.waitForExistence(timeout: 8), "Missing primary destination: \(tab)")
            XCTAssertEqual(button.label, tab)
            tapPrimaryTab(tab, in: app)
            XCTAssertTrue(
                button.exists && !button.frame.isEmpty,
                "Primary destination disappeared after selection: \(tab)"
            )
        }
        XCTAssertTrue(app.navigationBars["Search"].waitForExistence(timeout: 8))
    }

    func testDiscoverAndSearchExposeAccountAndSettingsFromTheTopBar() {
        let app = launchApp()
        for (tab, identifier) in [("Apps", "discover.profile"), ("Search", "search.profile")] {
            tapPrimaryTab(tab, in: app)
            let profileButton = app.buttons[identifier]
            XCTAssertTrue(profileButton.waitForExistence(timeout: 8), "Missing profile shortcut in \(tab)")
            profileButton.tap()
            XCTAssertTrue(app.navigationBars["Account"].waitForExistence(timeout: 8))
            app.buttons["All Settings"].tap()
            XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 8))
            app.buttons["Done"].tap()
            XCTAssertTrue(app.navigationBars["Account"].waitForExistence(timeout: 8))
            app.buttons["Done"].tap()
            XCTAssertTrue(app.navigationBars[tab].waitForExistence(timeout: 8))
        }
    }

    func testLaunchAndPrimaryNavigationPerformance() {
        measure(metrics: [XCTClockMetric(), XCTMemoryMetric(), XCTCPUMetric()]) {
            let app = launchApp()
            XCTAssertTrue(primaryTabButton("Today", in: app).waitForExistence(timeout: 10))
            tapPrimaryTab("Apps", in: app)
            XCTAssertTrue(app.staticTexts["Apps"].waitForExistence(timeout: 5))
            XCTAssertEqual(app.state, .runningForeground)
            app.terminate()
        }
    }

    func testFortyFiveSecondDeterministicChaosMonkeyDoesNotCrash() {
        let app = launchApp()
        let destinations = ["Today", "Games", "Apps", "Signer", "Search"]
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
        let tabID = switch title {
        case "Today": "home"
        case "Games": "games"
        case "Apps": "discover"
        case "Signer": "library"
        case "Search": "search"
        default: title.lowercased()
        }
        return app.buttons["primary-tab.\(tabID)"]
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
