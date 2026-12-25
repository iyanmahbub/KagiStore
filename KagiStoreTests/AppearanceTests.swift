//
//  AppearanceTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
import SwiftUI
@testable import KagiStore

/// The theme system's persistence contract.
///
/// Two properties are pinned here above everything else: a fresh
/// install must look and behave exactly as the app did before the
/// theme system existed, and every persisted choice must round-trip
/// through an isolated `UserDefaults` suite without leaking.
final class AppearanceTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "AppearanceTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        ThemeDefaults.current = defaults
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        ThemeDefaults.current = .standard
        super.tearDown()
    }

    // MARK: - Defaults equal today's behavior

    @MainActor
    func testFreshInstallMatchesPreThemeBehavior() {
        let store = AppearanceStore(defaults: defaults)
        XCTAssertEqual(store.visualTheme, .system)
        XCTAssertEqual(store.fontFamily, .system)
        XCTAssertEqual(store.fontScale, 1.0)
        XCTAssertTrue(store.animationsEnabled)
        XCTAssertNil(store.userTintHex)

        let snapshot = AppearanceStore.snapshot(defaults)
        XCTAssertEqual(snapshot.visualTheme, .system)
        XCTAssertEqual(snapshot.fontFamily, .system)
        XCTAssertEqual(snapshot.fontScale, 1.0)
        XCTAssertTrue(snapshot.animationsEnabled)
        XCTAssertFalse(snapshot.isFlare)
        XCTAssertFalse(snapshot.prefersDarkSurfaces)
    }

    @MainActor
    func testBrandDefaultTintOnSystemTheme() {
        // No tint key, system theme: the exact accent the app shipped
        // with before theme presets existed.
        XCTAssertEqual(Color.userTint.toHex(), Color.defaultUserTintHex)
        XCTAssertEqual(Color.defaultUserTintHex, "#4A5CF2")
    }

    @MainActor
    func testDerivedTintsAreStableFromStoredSRGBComponents() {
        XCTAssertEqual(Color.userTintDeep.toHex(), "#27339B")
        XCTAssertEqual(Color.userTintSoft.toHex(), "#8F9AF7")
    }

    @MainActor
    func testActiveSurfaceAndSemanticStatusColorsResolveThroughThemeTokens() {
        let store = AppearanceStore(defaults: defaults)
        store.setVisualTheme(.paper)

        XCTAssertEqual(Theme.background.toHex(), Theme.background(for: .paper).toHex())
        XCTAssertEqual(Color.success.toHex(), Theme.success.toHex())
        XCTAssertEqual(Color.warning.toHex(), Theme.warning.toHex())
        XCTAssertEqual(Color.danger.toHex(), Theme.danger.toHex())
    }

    @MainActor
    func testAnimationPreferenceDisablesSharedAnimationResolver() {
        let store = AppearanceStore(defaults: defaults)
        store.setAnimationsEnabled(false)

        XCTAssertNil(AppMotion.resolved(.easeInOut(duration: 0.25)))
    }

    // MARK: - Interface scheme mapping

    @MainActor
    func testSystemThemeDefersToInterfaceStyle() {
        XCTAssertEqual(
            AppearanceStore.effectiveColorScheme(theme: .system, interfaceStyle: .system), nil)
        XCTAssertEqual(
            AppearanceStore.effectiveColorScheme(theme: .system, interfaceStyle: .light), .light)
        XCTAssertEqual(
            AppearanceStore.effectiveColorScheme(theme: .system, interfaceStyle: .dark), .dark)
    }

    @MainActor
    func testPresetsOwnTheirColorScheme() {
        XCTAssertEqual(
            AppearanceStore.effectiveColorScheme(theme: .paper, interfaceStyle: .dark), .light)
        for theme in [VisualTheme.midnightViolet, .graphite, .oled, .luna, .flare] {
            XCTAssertEqual(
                AppearanceStore.effectiveColorScheme(theme: theme, interfaceStyle: .light),
                .dark,
                "\(theme.rawValue) must own a dark scheme")
        }
    }

    // MARK: - Persistence round-trips

    @MainActor
    func testVisualThemeRoundTrip() {
        let store = AppearanceStore(defaults: defaults)
        store.setVisualTheme(.paper)
        XCTAssertEqual(defaults.string(forKey: ThemePreferences.visualThemeKey), "paper")
        XCTAssertEqual(AppearanceStore.snapshot(defaults).visualTheme, .paper)

        // An unreadable persisted value falls back to the default
        // rather than blanking the UI.
        defaults.set("not-a-theme", forKey: ThemePreferences.visualThemeKey)
        XCTAssertEqual(AppearanceStore.snapshot(defaults).visualTheme, .system)
        XCTAssertEqual(AppearanceStore(defaults: defaults).visualTheme, .system)
    }

    @MainActor
    func testFontScaleClampsAndRoundTrips() {
        let store = AppearanceStore(defaults: defaults)
        store.setFontScale(2.0)
        XCTAssertEqual(store.fontScale, ThemePreferences.fontScaleMaximum)
        store.setFontScale(0.5)
        XCTAssertEqual(store.fontScale, ThemePreferences.fontScaleMinimum)
        store.setFontScale(1.05)
        XCTAssertEqual(store.fontScale, 1.05)
        XCTAssertEqual(AppearanceStore.snapshot(defaults).fontScale, 1.05)

        // A corrupt stored value clamps instead of propagating.
        defaults.set(9.0, forKey: ThemePreferences.fontScaleKey)
        XCTAssertEqual(
            AppearanceStore.snapshot(defaults).fontScale,
            ThemePreferences.fontScaleMaximum)
    }

    @MainActor
    func testFontFamilyAndAnimationsRoundTrip() {
        let store = AppearanceStore(defaults: defaults)
        store.setFontFamily(.rounded)
        store.setAnimationsEnabled(false)
        XCTAssertEqual(defaults.string(forKey: ThemePreferences.fontFamilyKey), "rounded")
        XCTAssertEqual(defaults.bool(forKey: ThemePreferences.animationsKey), false)

        let snapshot = AppearanceStore.snapshot(defaults)
        XCTAssertEqual(snapshot.fontFamily, .rounded)
        XCTAssertFalse(snapshot.animationsEnabled)
    }

    // MARK: - Tint behavior

    @MainActor
    func testUserTintOverrideAndReset() {
        let store = AppearanceStore(defaults: defaults)
        store.setUserTint(hex: "#123456")
        XCTAssertEqual(Color.userTint.toHex(), "#123456")
        XCTAssertEqual(store.userTintHex, "#123456")

        store.setUserTint(hex: nil)
        XCTAssertNil(defaults.string(forKey: ThemePreferences.userTintKey))
        XCTAssertEqual(Color.userTint.toHex(), Color.defaultUserTintHex)
    }

    @MainActor
    func testPresetThemeSuppliesItsOwnAccentUntilCustomized() {
        defaults.set(
            VisualTheme.graphite.rawValue,
            forKey: ThemePreferences.visualThemeKey)
        XCTAssertEqual(Color.userTint.toHex(), VisualTheme.graphite.defaultAccentHex)
        XCTAssertEqual(Color.userTint.toHex(), "#6CA8FF")

        // Legacy presentations (Luna, Flare) keep the brand default
        // until the user picks a color — Flare's own accent is applied
        // by `Theme.tint`, not by the stored tint.
        defaults.set(
            VisualTheme.flare.rawValue,
            forKey: ThemePreferences.visualThemeKey)
        XCTAssertEqual(Color.userTint.toHex(), Color.defaultUserTintHex)
    }

    @MainActor
    func testHexRoundTripIsExact() {
        for hex in ["#4A5CF2", "#123456", "#ABCDEF", "#000000"] {
            XCTAssertEqual(Color(hex: hex).toHex(), hex)
        }
        // Shorthand and hashless input normalize.
        XCTAssertEqual(Color(hex: "#fff").toHex(), "#FFFFFF")
        XCTAssertEqual(Color(hex: "4A5CF2").toHex(), "#4A5CF2")
        // Garbage falls back to the brand default instead of black.
        XCTAssertEqual(
            Color(hex: "not-a-color").toHex(),
            Color.defaultUserTintHex)
    }

    // MARK: - Font derivation

    @MainActor
    func testDerivedFontUsesClampedScaleAndFamily() {
        XCTAssertEqual(
            ThemePreferences.font(familyRawValue: "rounded", scale: 2.0),
            .system(size: 17 * ThemePreferences.fontScaleMaximum, design: .rounded))
        XCTAssertEqual(
            ThemePreferences.font(familyRawValue: "bogus", scale: 1.0),
            .system(size: 17, design: .default))
    }
}
