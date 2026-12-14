// Copyright (c) KagiStore. All rights reserved.

import KagiFoundation
import SwiftUI
import UIKit

/// Shared adaptive visual tokens and coordinated accent/icon presets.
public enum AppTheme {
    /// Structural presets alter surface material, geometry, elevation, and the app canvas.
    public enum SurfaceTheme: String, CaseIterable, Identifiable, Sendable {
        case crystalLiquidGlass
        case oledMatrixGrid
        case appStoreFrost
        case obsidianDepth
        case royalVelvet
        case midnight

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .crystalLiquidGlass: "Crystal Liquid Glass"
            case .oledMatrixGrid: "OLED Matrix Grid"
            case .appStoreFrost: "App Store Frost"
            case .obsidianDepth: "Obsidian Depth"
            case .royalVelvet: "Royal Velvet"
            case .midnight: "Midnight"
            }
        }

        public var subtitle: String {
            switch self {
            case .crystalLiquidGlass: "Prismatic edges and luminous glass"
            case .oledMatrixGrid: "Pure black with a quiet pixel grid"
            case .appStoreFrost: "Soft, bright, native-feeling layers"
            case .obsidianDepth: "Charcoal surfaces with deep elevation"
            case .royalVelvet: "Plum shadows and a soft violet glow"
            case .midnight: "A calm, cool-toned night canvas"
            }
        }

        var cornerScale: CGFloat {
            switch self {
            case .crystalLiquidGlass: 1.12
            case .oledMatrixGrid: 0.72
            case .appStoreFrost: 1.08
            case .obsidianDepth: 0.88
            case .royalVelvet: 1.16
            case .midnight: 1
            }
        }

        var material: Material {
            switch self {
            case .crystalLiquidGlass: .regular
            case .oledMatrixGrid, .obsidianDepth: .ultraThin
            case .appStoreFrost: .thick
            case .royalVelvet, .midnight: .thin
            }
        }

        var overlayOpacity: Double {
            switch self {
            case .crystalLiquidGlass: 0.08
            case .oledMatrixGrid: 0.22
            case .appStoreFrost: 0.035
            case .obsidianDepth: 0.16
            case .royalVelvet: 0.18
            case .midnight: 0.12
            }
        }

        var shadowRadius: CGFloat {
            switch self {
            case .crystalLiquidGlass: 16
            case .oledMatrixGrid: 4
            case .appStoreFrost: 8
            case .obsidianDepth: 20
            case .royalVelvet: 18
            case .midnight: 12
            }
        }

        var shadowOpacity: Double {
            switch self {
            case .crystalLiquidGlass, .royalVelvet: 0.14
            case .oledMatrixGrid: 0.05
            case .appStoreFrost: 0.07
            case .obsidianDepth: 0.25
            case .midnight: 0.16
            }
        }

        var canvasTint: Color {
            switch self {
            case .crystalLiquidGlass: Color(red: 0.08, green: 0.18, blue: 0.31)
            case .oledMatrixGrid: .black
            case .appStoreFrost: Color(uiColor: .systemGroupedBackground)
            case .obsidianDepth: Color(red: 0.055, green: 0.065, blue: 0.085)
            case .royalVelvet: Color(red: 0.105, green: 0.055, blue: 0.16)
            case .midnight: Color(red: 0.055, green: 0.065, blue: 0.14)
            }
        }
    }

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
    public static let surfaceThemeStorageKey = "structuralSurfaceTheme"
    public static let syncIconStorageKey = "syncAlternateIconToTheme"
    public static let pureBlackDarkThemeStorageKey = "pureBlackDarkTheme"
    public static let toolTileArtStyleStorageKey = "toolTileArtStyle"
    public static let preferredImportActionStorageKey = ThemeVisualProfile.PreferredImportAction.storageKey

    @MainActor public static var visualProfile: ThemeVisualProfile {
        let rawValue = UserDefaults.standard.string(forKey: presetStorageKey) ?? Preset.storeBlue.rawValue
        return ThemeVisualProfile.Theme(rawValue: rawValue)?.visualProfile ?? ThemeVisualProfile.Theme.storeBlue.visualProfile
    }

    @MainActor public static var surfaceTheme: SurfaceTheme {
        SurfaceTheme(rawValue: UserDefaults.standard.string(forKey: surfaceThemeStorageKey) ?? "")
            ?? .crystalLiquidGlass
    }

    @MainActor public static var surface: Material { surfaceTheme.material }

    @MainActor public static var headingDesign: Font.Design {
        visualProfile.headingDesign == .rounded ? .rounded : .default
    }

    @MainActor public static var rowVerticalSpacing: CGFloat {
        visualProfile.rowDensity == .compact ? 7 : 12
    }

    @MainActor public static var canvasBackground: some View {
        ThemeCanvasBackground()
    }

    /// Low-contrast canvas that keeps the current accent visible without overpowering content.
    @MainActor public static var backgroundGradient: LinearGradient {
        let defaults = UserDefaults.standard
        let appearance = defaults.string(forKey: "appearanceStyle") ?? "system"
        let darkMode = appearance == "dark"
            || (appearance != "light" && UITraitCollection.current.userInterfaceStyle == .dark)
        if defaults.bool(forKey: pureBlackDarkThemeStorageKey), darkMode {
            return LinearGradient(colors: [.black, .black], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        let theme = surfaceTheme
        return LinearGradient(
            colors: [
                theme.canvasTint,
                accent.opacity(theme == .oledMatrixGrid ? 0.025 : 0.055),
                theme.canvasTint.opacity(theme == .appStoreFrost ? 0.82 : 0.96)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    /// Shared storefront and launch-card gradient derived from the selected theme accent.
    @MainActor public static var crystalGradient: LinearGradient {
        LinearGradient(
            colors: [accent.opacity(0.78), accent, accent.opacity(0.52)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    @MainActor public static var accent: Color {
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
        UIApplication.shared.setAlternateIconName(iconName) { @Sendable _ in }
    }
}
