// Copyright (c) KagiStore. All rights reserved.

import SwiftUI
import UIKit

/// Shared adaptive visual tokens and coordinated accent/icon presets.
public enum AppTheme {
    public enum Preset: String, CaseIterable, Identifiable, Sendable {
        case storeBlue
        case skyMint
        case berrySunset
        case obsidianFrost
        case zeus
        case midnight

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .storeBlue: "Store Blue"
            case .skyMint: "Sky Mint"
            case .berrySunset: "Berry Sunset"
            case .obsidianFrost: "Obsidian Frost"
            case .zeus: "Zeus"
            case .midnight: "Midnight"
            }
        }

        /// Hex value is kept alongside the icon palette to make matching explicit.
        public var accentHex: String {
            switch self {
            case .storeBlue: "#0A7AFF"
            case .skyMint: "#14B8A6"
            case .berrySunset: "#D946EF"
            case .obsidianFrost: "#64748B"
            case .zeus: "#F4C84A"
            case .midnight: "#A092FF"
            }
        }

        public var subtitle: String {
            switch self {
            case .storeBlue: "Cobalt Studio"
            case .skyMint: "Aqua Breeze"
            case .berrySunset: "Coral Violet"
            case .obsidianFrost: "Midnight Ice"
            case .zeus: "Solar Gold"
            case .midnight: "Violet Dusk"
            }
        }

        public var gradient: LinearGradient {
            LinearGradient(
                colors: [accent.opacity(0.72), accent, accent.opacity(0.62)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }

        public var accent: Color {
            let value = UInt32(String(accentHex.dropFirst()), radix: 16) ?? 0x0A7AFF
            return Color(
                red: Double((value >> 16) & 0xFF) / 255,
                green: Double((value >> 8) & 0xFF) / 255,
                blue: Double(value & 0xFF) / 255
            )
        }

        /// Store Blue is the bundled primary icon; the other presets use registered alternates.
        public var alternateIconName: String? {
            switch self {
            case .storeBlue: nil
            case .skyMint: "SkyMint"
            case .berrySunset: "BerrySunset"
            case .obsidianFrost: "ObsidianFrost"
            case .zeus: "Zeus"
            case .midnight: "Midnight"
            }
        }

        /// Maps the old five-color preference to the closest available named preset.
        public static func legacyAccent(_ value: String?) -> Self? {
            guard let value else { return nil }
            let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let token = normalized.hasPrefix("#") ? String(normalized.dropFirst()) : normalized
            let presets: [String: Self] = [
                "blue": .storeBlue, "0a7aff": .storeBlue,
                "green": .skyMint, "mint": .skyMint, "teal": .skyMint, "14b8a6": .skyMint,
                "purple": .berrySunset, "pink": .berrySunset, "magenta": .berrySunset,
                "red": .berrySunset, "d946ef": .berrySunset,
                "gray": .obsidianFrost, "grey": .obsidianFrost, "slate": .obsidianFrost,
                "64748b": .obsidianFrost,
                "orange": .zeus, "yellow": .zeus, "gold": .zeus, "f4c84a": .zeus,
                "violet": .midnight, "lavender": .midnight, "a092ff": .midnight
            ]
            return presets[token]
        }
    }

    public static let presetStorageKey = "appThemePreset"
    public static let syncIconStorageKey = "syncAlternateIconToTheme"
    public static let surface = Material.regular

    /// Low-contrast canvas that keeps the current accent visible without overpowering content.
    public static var backgroundGradient: LinearGradient {
        LinearGradient(
            colors: [
                Color(uiColor: .systemGroupedBackground),
                accent.opacity(0.055),
                Color(uiColor: .secondarySystemGroupedBackground)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    /// Shared storefront and launch-card gradient derived from the selected theme accent.
    public static var crystalGradient: LinearGradient {
        LinearGradient(
            colors: [accent.opacity(0.78), accent, accent.opacity(0.52)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    public static var accent: Color {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: "useCustomAccent"),
           let hex = defaults.string(forKey: "customAccentHex"),
           let custom = color(hex: hex) {
            return custom
        }
        let rawValue = defaults.string(forKey: presetStorageKey)
        return Preset(rawValue: rawValue ?? "")?.accent
            ?? Preset.legacyAccent(defaults.string(forKey: "accentColor"))?.accent
            ?? Preset.storeBlue.accent
    }

    /// Parses a six-digit RGB color for a user-selected accent swatch.
    public static func color(hex: String) -> Color? {
        let token = hex.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard token.count == 6, let value = UInt32(token, radix: 16) else { return nil }
        return Color(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }

    /// Applies the alternate icon paired with a preset when the platform supports it.
    @MainActor
    public static func synchronizeAlternateIcon(for preset: Preset) {
        guard UIApplication.shared.supportsAlternateIcons else { return }
        let iconName = preset.alternateIconName
        guard UIApplication.shared.alternateIconName != iconName else { return }
        UIApplication.shared.setAlternateIconName(iconName) { _ in }
    }
}
