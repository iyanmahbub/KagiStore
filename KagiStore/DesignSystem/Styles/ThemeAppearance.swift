//
//  ThemeAppearance.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import SwiftUI

/// The visual presets the appearance picker offers, each with its own
/// surfaces, accent, and interface-style contract.
///
/// Raw values are the persisted representation and stay stable for
/// existing users; `system` follows the interface style chosen in
/// Settings, while presets select their own light or dark surfaces.
enum VisualTheme: String, CaseIterable, Identifiable {
    /// Follows the interface style chosen in Settings.
    case system
    /// Deep neutral surfaces with a restrained violet accent.
    case midnightViolet
    /// Charcoal surfaces and a clear blue accent.
    case graphite
    /// Warm light surfaces with crisp, readable text.
    case paper
    /// True-black backgrounds with subtly elevated surfaces.
    case oled
    /// A soft indigo, glassy presentation inspired by moonlight.
    case luna
    /// A dark, translucent presentation with grid accents. The raw
    /// value keeps the earlier label for anyone who already chose it.
    case flare = "flareWeb"

    var id: String { rawValue }

    var titleKey: LocalizedStringKey {
        switch self {
        case .system: return "System"
        case .midnightViolet: return "Midnight Violet"
        case .graphite: return "Graphite"
        case .paper: return "Paper"
        case .oled: return "OLED"
        case .luna: return "Luna"
        case .flare: return "Flare"
        }
    }

    var descriptionKey: LocalizedStringKey {
        switch self {
        case .system:
            return "Native grouped surfaces that follow your interface appearance."
        case .midnightViolet:
            return "Deep neutral surfaces with a restrained violet accent."
        case .graphite:
            return "Charcoal surfaces and a clear blue accent."
        case .paper:
            return "Warm light surfaces with crisp, readable text."
        case .oled:
            return "True-black backgrounds with subtly elevated surfaces."
        case .luna:
            return "A soft indigo, glassy theme inspired by moonlight."
        case .flare:
            return "A dark, translucent presentation with grid accents."
        }
    }

    /// Presets define their interface scheme; `system` follows the
    /// user's interface style from Settings.
    var preferredColorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .paper: return .light
        case .midnightViolet, .graphite, .oled, .luna, .flare: return .dark
        }
    }

    /// The accent a fresh install shows for this preset, before any
    /// custom tint is chosen.
    var defaultAccentHex: String {
        switch self {
        case .system, .luna: return Color.defaultUserTintHex
        case .flare: return "#7863FF"
        case .graphite: return "#6CA8FF"
        case .paper: return "#6550B9"
        case .midnightViolet, .oled: return "#A092FF"
        }
    }

    var isLegacyPresentation: Bool { self == .luna || self == .flare }
}

/// The font families the appearance picker offers.
enum ThemeFontFamily: String, CaseIterable, Identifiable {
    case system
    case rounded
    case serif
    case monospaced

    var id: String { rawValue }

    var titleKey: LocalizedStringKey {
        switch self {
        case .system: return "System"
        case .rounded: return "Rounded"
        case .serif: return "Serif"
        case .monospaced: return "Monospaced"
        }
    }

    var design: Font.Design {
        switch self {
        case .system: return .default
        case .rounded: return .rounded
        case .serif: return .serif
        case .monospaced: return .monospaced
        }
    }
}

/// The `UserDefaults` handle the whole theme system reads and
/// writes. It lives outside `AppearanceStore` so `Color` helpers can
/// reach it from any thread; the box exists because a mutable static
/// would not be concurrency-safe on its own (the storage itself is
/// `UserDefaults`, which is documented thread-safe).
enum ThemeDefaults {
    private final class Box: @unchecked Sendable {
        var value: UserDefaults
        init(_ value: UserDefaults) { self.value = value }
    }

    private static let box = Box(.standard)

    static var current: UserDefaults {
        get { box.value }
        set { box.value = newValue }
    }
}

/// Persisted appearance keys and the derived app font.
///
/// Keys are namespaced so the theme system cannot collide with
/// anything else in `UserDefaults`; every default reproduces the
/// behavior the app shipped with before the theme system existed.
enum ThemePreferences {
    static let visualThemeKey = "KagiStore.visualTheme"
    static let fontFamilyKey = "KagiStore.fontFamily"
    static let fontScaleKey = "KagiStore.fontScale"
    static let animationsKey = "KagiStore.animationsEnabled"
    static let userTintKey = "KagiStore.userTintColor"

    static let fontScaleMinimum = 0.85
    static let fontScaleMaximum = 1.25

    static func clampedFontScale(_ scale: Double) -> Double {
        min(max(scale, fontScaleMinimum), fontScaleMaximum)
    }

    static func font(
        familyRawValue: String,
        scale: Double,
        bodyPointSize: CGFloat = 17
    ) -> Font {
        let family = ThemeFontFamily(rawValue: familyRawValue) ?? .system
        return .system(
            size: bodyPointSize * CGFloat(clampedFontScale(scale)),
            design: family.design)
    }
}

/// A restrained press treatment: a tiny scale/opacity change and no
/// layout-affecting geometry. It stays instantaneous when the user
/// enables Reduce Motion or turns theme animations off.
///
/// Style values are captured at init from the `AppearanceStore`
/// snapshot instead of via `@AppStorage`: property wrappers like
/// `@AppStorage` are only guaranteed to update inside views, and a
/// `ButtonStyle` is not a view. The environment (Reduce Motion) is
/// read inside the body view for the same reason.
struct ThemePressButtonStyle: ButtonStyle {
    var enabled = true

    func makeBody(configuration: Configuration) -> some View {
        ThemePressBody(configuration: configuration, enabled: enabled)
    }
}

private struct ThemePressBody: View {
    let configuration: ThemePressButtonStyle.Configuration
    let enabled: Bool
    @ObservedObject private var appearance = AppearanceStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isMotionEnabled: Bool {
        enabled && appearance.animationsEnabled && !reduceMotion
    }

    var body: some View {
        let isFlareTheme = appearance.isFlare
        let pressedScale: CGFloat = isFlareTheme ? 0.965 : 0.97
        let response: Double = isFlareTheme ? 0.30 : 0.24
        let damping: Double = isFlareTheme ? 0.68 : 0.72

        configuration.label
            .scaleEffect(configuration.isPressed && isMotionEnabled ? pressedScale : 1)
            .opacity(configuration.isPressed && enabled ? (isFlareTheme ? 0.82 : 0.86) : 1)
            .animation(
                isMotionEnabled
                    ? .spring(response: response, dampingFraction: damping)
                    : .linear(duration: 0),
                value: configuration.isPressed
            )
    }
}
