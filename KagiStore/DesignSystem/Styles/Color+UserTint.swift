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
        let defaults = ThemeDefaults.current
        let theme = VisualTheme(
            rawValue: defaults.string(forKey: ThemePreferences.visualThemeKey) ?? "")
            ?? .system
        let stored = defaults.string(forKey: ThemePreferences.userTintKey)
        return Color(
            hex: stored
                ?? (theme == .system || theme.isLegacyPresentation
                    ? defaultUserTintHex
                    : theme.defaultAccentHex))
    }

    /// Darker sibling for gradients, pressed states, and secondary fills.
    static var userTintDeep: Color {
        Color(uiColor: UIColor(userTint).darkened())
    }

    /// Lighter sibling for status pills and secondary highlights.
    static var userTintSoft: Color {
        Color(uiColor: UIColor(userTint).lightened())
    }

    /// Parses `#RGB`, `#RRGGBB`, or `#RRGGBBAA` (with or without the
    /// leading hash). Falls back to the brand default rather than
    /// black so a corrupted preference cannot blank the UI.
    init(hex: String) {
        let raw = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        var value = raw.hasPrefix("#") ? String(raw.dropFirst()) : raw
        if value.count == 3 {
            value = value.map { "\($0)\($0)" }.joined()
        }
        var rgb: UInt64 = 0
        guard value.count == 6, Scanner(string: value).scanHexInt64(&rgb) else {
            self = Color(hex: Color.defaultUserTintHex)
            return
        }
        self = Color(
            red: Double((rgb >> 16) & 0xFF) / 255.0,
            green: Double((rgb >> 8) & 0xFF) / 255.0,
            blue: Double(rgb & 0xFF) / 255.0)
    }

    /// The `#RRGGBB` form of this color, rounded the same way
    /// `init(hex:)` parses so a set/read round-trip is exact.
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

private extension UIColor {
    func darkened() -> UIColor {
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        var alpha: CGFloat = 0
        guard getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha) else { return self }
        return UIColor(
            hue: hue,
            saturation: min(saturation * 1.08, 1),
            // Floor keeps a near-black tint visible in dark mode;
            // ceiling prevents blowout in light mode.
            brightness: min(max(brightness * 0.64, 0.34), 0.80),
            alpha: alpha
        )
    }

    /// The inverse of `darkened()`: pulled toward white so secondary
    /// highlights stay readable on tinted fills in both appearances.
    func lightened() -> UIColor {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        guard getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return self }
        let mix: (CGFloat) -> CGFloat = { component in
            component + (1 - component) * 0.38
        }
        return UIColor(red: mix(red), green: mix(green), blue: mix(blue), alpha: alpha)
    }
}
