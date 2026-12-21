//
//  Color+UserTint.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import SwiftUI
import UIKit

extension Color {
    /// Canonical default — must match the "Default" swatch and the
    /// brand accent the app shipped with before theme presets existed.
    static let defaultUserTintHex = "#4A5CF2"

    /// User-selected tint, always valid. Falls back to the active
    /// theme's accent (or the brand default on `system`), so a fresh
    /// install looks exactly like it did before the theme system.
    static var userTint: Color {
        Color(hex: resolvedUserTintHex)
    }

    /// Darker sibling for gradients, pressed states, and secondary fills.
    /// Work directly from the stored hex value instead of round-tripping
    /// through UIColor/ColorSync every time SwiftUI evaluates a view.
    static var userTintDeep: Color {
        resolvedTintComponents.darkened().color
    }

    /// Lighter sibling for status pills and secondary highlights.
    static var userTintSoft: Color {
        resolvedTintComponents.lightened().color
    }

    private static var resolvedTintComponents: UserTintRGB {
        UserTintRGB(hex: resolvedUserTintHex)
            ?? UserTintRGB(hex: defaultUserTintHex)!
    }

    private static var resolvedUserTintHex: String {
        let defaults = ThemeDefaults.current
        let theme =
            VisualTheme(
                rawValue: defaults.string(forKey: ThemePreferences.visualThemeKey) ?? "")
            ?? .system
        return defaults.string(forKey: ThemePreferences.userTintKey)
            ?? (theme == .system || theme.isLegacyPresentation
                ? defaultUserTintHex
                : theme.defaultAccentHex)
    }

    /// Parses `#RGB` or `#RRGGBB` (with or without the leading hash).
    /// Falls back to the brand default rather than black so a corrupted
    /// preference cannot blank the UI.
    init(hex: String) {
        let components =
            UserTintRGB(hex: hex)
            ?? UserTintRGB(hex: Color.defaultUserTintHex)!
        self = components.color
    }

    /// The `#RRGGBB` form of this color, rounded the same way
    /// `init(hex:)` parses so a set/read round-trip is exact. This is
    /// used only when the user changes the tint in Settings.
    func toHex() -> String {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        guard UIColor(self).getRed(&red, green: &green, blue: &blue, alpha: &alpha) else {
            return Color.defaultUserTintHex
        }
        return String(
            format: "#%02X%02X%02X",
            Int((red * 255).rounded()),
            Int((green * 255).rounded()),
            Int((blue * 255).rounded()))
    }
}

/// Small, immutable sRGB value type for tint derivations. Keeping the
/// hot-path transformations in component space avoids dynamic UIColor
/// conversions during SwiftUI body and AttributeGraph evaluation.
private struct UserTintRGB {
    let red: Double
    let green: Double
    let blue: Double

    init?(hex: String) {
        let raw = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        var value = raw.hasPrefix("#") ? String(raw.dropFirst()) : raw
        if value.count == 3 {
            value = value.map { "\($0)\($0)" }.joined()
        }
        guard value.count == 6, let rgb = UInt32(value, radix: 16) else { return nil }
        red = Double((rgb >> 16) & 0xFF) / 255
        green = Double((rgb >> 8) & 0xFF) / 255
        blue = Double(rgb & 0xFF) / 255
    }

    private init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    var color: Color {
        Color(red: red, green: green, blue: blue)
    }

    func darkened() -> UserTintRGB {
        let maximum = max(red, green, blue)
        let minimum = min(red, green, blue)
        let delta = maximum - minimum
        let hue: Double
        if delta == 0 {
            hue = 0
        } else if maximum == red {
            hue = ((green - blue) / delta).truncatingRemainder(dividingBy: 6) / 6
        } else if maximum == green {
            hue = ((blue - red) / delta + 2) / 6
        } else {
            hue = ((red - green) / delta + 4) / 6
        }
        let saturation = maximum == 0 ? 0 : delta / maximum
        let brightness = min(max(maximum * 0.64, 0.34), 0.80)
        return Self(hue: hue, saturation: min(saturation * 1.08, 1), brightness: brightness)
    }

    /// Pull each sRGB channel toward white by the same 0.38 factor as
    /// the former UIColor-based implementation.
    func lightened() -> UserTintRGB {
        let mix: (Double) -> Double = { component in
            component + (1 - component) * 0.38
        }
        return Self(red: mix(red), green: mix(green), blue: mix(blue))
    }

    private init(hue: Double, saturation: Double, brightness: Double) {
        let wrappedHue = (hue + 1).truncatingRemainder(dividingBy: 1)
        let chroma = brightness * saturation
        let hueSector = wrappedHue * 6
        let x = chroma * (1 - abs(hueSector.truncatingRemainder(dividingBy: 2) - 1))
        let (r, g, b): (Double, Double, Double)
        switch hueSector {
        case 0..<1: (r, g, b) = (chroma, x, 0)
        case 1..<2: (r, g, b) = (x, chroma, 0)
        case 2..<3: (r, g, b) = (0, chroma, x)
        case 3..<4: (r, g, b) = (0, x, chroma)
        case 4..<5: (r, g, b) = (x, 0, chroma)
        default: (r, g, b) = (chroma, 0, x)
        }
        let offset = brightness - chroma
        red = r + offset
        green = g + offset
        blue = b + offset
    }
}
