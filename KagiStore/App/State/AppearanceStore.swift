//
//  AppearanceStore.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import SwiftUI
import KagiStoreKit

/// Persists and publishes the theme system's choices: visual theme,
/// font family, text scale, animation preference, and custom tint.
///
/// `Theme` reads the same keys through `snapshot()`, which is a
/// non-reactive, thread-safe read — identical to the pre-store
/// behavior where colors consulted `UserDefaults` directly on every
/// access. Views that need to *react* observe this store instead.
@MainActor
final class AppearanceStore: ObservableObject {
    static let shared = AppearanceStore()

    @Published private(set) var visualTheme: VisualTheme
    @Published private(set) var fontFamily: ThemeFontFamily
    @Published private(set) var fontScale: Double
    @Published private(set) var animationsEnabled: Bool
    /// `nil` until the user picks a custom tint; the theme's accent
    /// applies until then.
    @Published private(set) var userTintHex: String?

    init(defaults: UserDefaults = ThemeDefaults.current) {
        let themeRaw =
            defaults.string(forKey: ThemePreferences.visualThemeKey)
            ?? VisualTheme.system.rawValue
        let fontRaw =
            defaults.string(forKey: ThemePreferences.fontFamilyKey)
            ?? ThemeFontFamily.system.rawValue
        let storedScale = defaults.double(forKey: ThemePreferences.fontScaleKey)
        let storedAnimations = defaults.object(forKey: ThemePreferences.animationsKey) as? Bool

        self.visualTheme = VisualTheme(rawValue: themeRaw) ?? .system
        self.fontFamily = ThemeFontFamily(rawValue: fontRaw) ?? .system
        self.fontScale =
            storedScale == 0
            ? 1.0
            : ThemePreferences.clampedFontScale(storedScale)
        self.animationsEnabled = storedAnimations ?? true
        self.userTintHex = defaults.string(forKey: ThemePreferences.userTintKey)
    }

    // MARK: - Mutations (persist + publish)

    func setVisualTheme(_ theme: VisualTheme) {
        guard theme != visualTheme else { return }
        visualTheme = theme
        ThemeDefaults.current.set(theme.rawValue, forKey: ThemePreferences.visualThemeKey)
    }

    func setFontFamily(_ family: ThemeFontFamily) {
        guard family != fontFamily else { return }
        fontFamily = family
        ThemeDefaults.current.set(family.rawValue, forKey: ThemePreferences.fontFamilyKey)
    }

    func setFontScale(_ scale: Double) {
        let clamped = ThemePreferences.clampedFontScale(scale)
        guard clamped != fontScale else { return }
        fontScale = clamped
        ThemeDefaults.current.set(clamped, forKey: ThemePreferences.fontScaleKey)
    }

    func setAnimationsEnabled(_ enabled: Bool) {
        guard enabled != animationsEnabled else { return }
        animationsEnabled = enabled
        ThemeDefaults.current.set(enabled, forKey: ThemePreferences.animationsKey)
    }

    func setUserTint(hex: String?) {
        guard hex != userTintHex else { return }
        userTintHex = hex
        if let hex {
            ThemeDefaults.current.set(hex, forKey: ThemePreferences.userTintKey)
        } else {
            ThemeDefaults.current.removeObject(forKey: ThemePreferences.userTintKey)
        }
    }

    // MARK: - Derived

    var isFlare: Bool { visualTheme == .flare }
    var isLuna: Bool { visualTheme == .luna }

    /// Presets define their interface scheme; `system` follows the
    /// interface style stored in `StoreConfiguration`.
    var prefersDarkSurfaces: Bool { visualTheme.preferredColorScheme == .dark }

    var font: Font {
        ThemePreferences.font(familyRawValue: fontFamily.rawValue, scale: fontScale)
    }

    /// The scheme the window should adopt: a preset owns its scheme,
    /// `system` defers to the classic interface-style setting, so
    /// existing light/dark/system preferences keep working unchanged.
    var effectiveColorScheme: ColorScheme? {
        Self.effectiveColorScheme(
            theme: visualTheme,
            interfaceStyle: SettingsStore.snapshot.appearance)
    }

    static func effectiveColorScheme(
        theme: VisualTheme,
        interfaceStyle: StoreConfiguration.Appearance
    ) -> ColorScheme? {
        theme.preferredColorScheme ?? interfaceStyle.colorScheme
    }

    /// A non-reactive read of the persisted values. Safe from any
    /// thread; identical to consulting `UserDefaults` directly.
    nonisolated static func snapshot(
        _ defaults: UserDefaults = ThemeDefaults.current
    ) -> AppearanceSnapshot {
        let themeRaw =
            defaults.string(forKey: ThemePreferences.visualThemeKey)
            ?? VisualTheme.system.rawValue
        let fontRaw =
            defaults.string(forKey: ThemePreferences.fontFamilyKey)
            ?? ThemeFontFamily.system.rawValue
        let storedScale = defaults.double(forKey: ThemePreferences.fontScaleKey)
        return AppearanceSnapshot(
            visualTheme: VisualTheme(rawValue: themeRaw) ?? .system,
            fontFamily: ThemeFontFamily(rawValue: fontRaw) ?? .system,
            fontScale: storedScale == 0
                ? 1.0
                : ThemePreferences.clampedFontScale(storedScale),
            animationsEnabled: defaults.object(forKey: ThemePreferences.animationsKey) as? Bool ?? true
        )
    }
}

/// A point-in-time read of the persisted appearance values. Deliberately
/// top-level: `Theme` and button styles read it from nonisolated
/// contexts, so it must not inherit `AppearanceStore`'s isolation.
struct AppearanceSnapshot {
    let visualTheme: VisualTheme
    let fontFamily: ThemeFontFamily
    let fontScale: Double
    let animationsEnabled: Bool

    var isFlare: Bool { visualTheme == .flare }
    var isLuna: Bool { visualTheme == .luna }
    var prefersDarkSurfaces: Bool { visualTheme.preferredColorScheme == .dark }
}
