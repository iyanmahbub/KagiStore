//
//  SigningAccountPreferenceTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest

@testable import KagiStoreKit

/// Which account signs which app, and what happens when one is signed out.
final class SigningAccountPreferenceTests: XCTestCase {
    private let personal = "personal@example.com"
    private let work = "work@example.com"

    func testAnAppWithoutAnOverrideUsesTheDefaultAccount() {
        let preference = SigningAccountPreference(defaultAccountID: personal)
        let selection = preference.selection(
            for: "app.kagistore.ios", available: [personal, work])
        XCTAssertEqual(selection.accountID, personal)
        XCTAssertEqual(selection.source, .defaultAccount)
    }

    func testAnOverrideWinsOverTheDefaultAndIsLabelledAsOne() {
        var preference = SigningAccountPreference(defaultAccountID: personal)
        preference.setAccount(work, for: "com.example.anki")
        let selection = preference.selection(for: "com.example.anki", available: [personal, work])
        XCTAssertEqual(selection.accountID, work)
        XCTAssertEqual(selection.source, .appOverride)
        // A different app still uses the default.
        XCTAssertEqual(
            preference.selection(for: "app.kagistore.ios", available: [personal, work]).accountID,
            personal)
    }

    func testRemovingAnOverrideReturnsTheAppToTheDefault() {
        var preference = SigningAccountPreference(defaultAccountID: personal)
        preference.setAccount(work, for: "com.example.anki")
        preference.setAccount(nil, for: "com.example.anki")
        XCTAssertTrue(preference.perApp.isEmpty)
        XCTAssertEqual(
            preference.selection(for: "com.example.anki", available: [personal]).source,
            .defaultAccount)
    }

    func testAnOverrideNamingASignedOutAccountResolvesToNothing() {
        var preference = SigningAccountPreference(defaultAccountID: personal)
        preference.setAccount(work, for: "com.example.anki")
        let selection = preference.selection(for: "com.example.anki", available: [personal])
        // Signing with an account the person did not choose is worse than asking.
        XCTAssertNil(selection.accountID)
        XCTAssertEqual(selection.source, .none)
    }

    func testSigningAnAccountOutForgetsItEverywhere() {
        var preference = SigningAccountPreference(defaultAccountID: work)
        preference.setAccount(work, for: "com.example.anki")
        preference.setAccount(personal, for: "app.kagistore.ios")
        preference.forgetAccount(work)
        XCTAssertNil(preference.defaultAccountID)
        XCTAssertEqual(preference.perApp, ["app.kagistore.ios": personal])
    }

    func testNothingChosenMeansNothingToSave() {
        var preference = SigningAccountPreference()
        XCTAssertTrue(preference.isEmpty)
        preference.setAccount(personal, for: "app.kagistore.ios")
        XCTAssertFalse(preference.isEmpty)
        XCTAssertEqual(preference.overriddenApps, ["app.kagistore.ios"])
    }

    func testThePreferenceSurvivesARoundTripThroughJSON() throws {
        var preference = SigningAccountPreference(defaultAccountID: personal)
        preference.setAccount(work, for: "com.example.anki")
        let data = try JSONEncoder().encode(preference)
        let restored = try JSONDecoder().decode(SigningAccountPreference.self, from: data)
        XCTAssertEqual(restored, preference)
    }

    func testAnEmptyIdentifierIsRefusedRatherThanStored() {
        var preference = SigningAccountPreference()
        preference.setAccount("", for: "app.kagistore.ios")
        preference.setAccount(personal, for: "")
        XCTAssertTrue(preference.isEmpty)
    }

    func testWithNoAccountsAtAllTheStoredChoiceIsStillReportedHonestly() {
        var preference = SigningAccountPreference(defaultAccountID: personal)
        preference.setAccount(work, for: "com.example.anki")
        // An empty set means "availability unknown", not "everything is gone",
        // so the preference keeps the choice it was given.
        XCTAssertEqual(
            preference.selection(for: "com.example.anki", available: []).accountID, work)
    }
}
