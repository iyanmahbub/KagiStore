// Copyright (c) KagiStore. All rights reserved.

import KagiFoundation
import SwiftUI
import UIKit
import Foundation

/// Adaptive accent presets, coordinated Home Screen icons, and system appearance preferences.
struct AppearanceSettingsSection: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(AppTheme.presetStorageKey) private var presetRawValue = AppTheme.Preset.storeBlue.rawValue
    @AppStorage(AppTheme.surfaceThemeStorageKey)
    private var surfaceThemeRawValue = AppTheme.SurfaceTheme.crystalLiquidGlass.rawValue
    @AppStorage(AppTheme.syncIconStorageKey) private var syncIconToTheme = true
    @AppStorage("appearanceStyle") private var appearance = "system"
    @AppStorage(AppTheme.pureBlackDarkThemeStorageKey) private var pureBlackDarkTheme = false
    @AppStorage(AppTheme.toolTileArtStyleStorageKey)
    private var toolTileArtStyleRawValue = ThemeVisualProfile.ToolTileArtStyle.glassGlyph.rawValue
    @AppStorage(AppTheme.preferredImportActionStorageKey)
    private var preferredImportActionRawValue = ThemeVisualProfile.PreferredImportAction.browseFiles.rawValue
    @AppStorage("useCustomAccent") private var useCustomAccent = false
    @AppStorage("customAccentHex") private var customAccentHex = ""
    @AppStorage("glassSurfaceIntensity") private var glassSurfaceIntensity = 55.0
    @AppStorage("appLanguage") private var languageRawValue = SettingsLanguage.system.rawValue
    @AppStorage("reduceMotionInApp") private var reduceMotionInApp = false

    private var selectedPreset: AppTheme.Preset {
        AppTheme.Preset(rawValue: presetRawValue) ?? .storeBlue
    }

    private var customAccentColor: Binding<Color> {
        Binding(
            get: { AppTheme.color(hex: customAccentHex) ?? selectedPreset.accent },
            set: { customAccentHex = Self.hexValue(for: $0) ?? customAccentHex }
        )
    }

    var body: some View {
        Section {
            Picker("Accent & icon palette", selection: $presetRawValue) {
                ForEach(AppTheme.Preset.allCases) { preset in
                    Label {
                        Text(preset.title)
                    } icon: {
                        Circle()
                            .fill(preset.accent)
                            .frame(width: 14, height: 14)
                    }
                    .tag(preset.rawValue)
                }
            }
            themePreviewCards

            Picker("Structural surface theme", selection: $surfaceThemeRawValue) {
                ForEach(AppTheme.SurfaceTheme.allCases) { theme in
                    Text(theme.title).tag(theme.rawValue)
                }
            }
            surfaceThemePreviewCards

            Toggle("Use custom accent color", isOn: $useCustomAccent)
            ColorPicker("Custom accent", selection: customAccentColor, supportsOpacity: false)
                .disabled(!useCustomAccent)
            TextField("Accent hex (for example #0A7AFF)", text: $customAccentHex)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .disabled(!useCustomAccent)
            Text("Enter a six-digit RGB color. Invalid values fall back to the selected theme accent.")
                .font(.footnote)
                .foregroundStyle(.secondary)

            Toggle("Match Home Screen icon to accent", isOn: $syncIconToTheme)

            Picker("Color scheme", selection: $appearance) {
                Text("System").tag("system")
                Text("Light").tag("light")
                Text("Dark").tag("dark")
            }

            Toggle("Pure Black (OLED) in Dark Mode", isOn: $pureBlackDarkTheme)
                .accessibilityHint("Uses pure black for primary surfaces whenever the app is in Dark mode.")

            Picker("Tool Tile Style", selection: $toolTileArtStyleRawValue) {
                ForEach(ThemeVisualProfile.ToolTileArtStyle.allCases) { style in
                    Text(style.title).tag(style.rawValue)
                }
            }
            Picker("Preferred + action", selection: $preferredImportActionRawValue) {
                ForEach(ThemeVisualProfile.PreferredImportAction.allCases) { action in
                    Text(action.title).tag(action.rawValue)
                }
            }

            Picker("App language", selection: $languageRawValue) {
                ForEach(SettingsLanguage.allCases) { language in
                    Text(language.title).tag(language.rawValue)
                }
            }
            Toggle("Reduce motion in KagiStore", isOn: $reduceMotionInApp)
                .accessibilityHint("Adds motion reduction without overriding the system accessibility setting.")

            if #available(iOS 26.0, *) {
                VStack(alignment: .leading, spacing: 6) {
                    Slider(value: $glassSurfaceIntensity, in: 0...100, step: 5)
                    LabeledContent(
                        "Liquid Glass surface intensity",
                        value: "\(Int(glassSurfaceIntensity))%"
                    )
                }
                .accessibilityElement(children: .contain)
            }
        } header: {
            Text("Appearance")
        } footer: {
            Text(
                "Surface theme, accent color, and color scheme are independent. Pure Black applies to primary surfaces in Dark mode. Accent palettes may sync a compatible Home Screen icon; a custom accent remains user-defined. "
                    + "Language sets locale formatting and layout direction; Reduce Motion is respected."
            )
        }
        .onAppear {
            migrateLegacyAccentIfNeeded()
            if syncIconToTheme {
                AppTheme.synchronizeAlternateIcon(for: selectedPreset)
            }
        }
        .onChange(of: presetRawValue) { _, _ in
            guard syncIconToTheme else { return }
            AppTheme.synchronizeAlternateIcon(for: selectedPreset)
        }
        .onChange(of: syncIconToTheme) { _, enabled in
            guard enabled else { return }
            AppTheme.synchronizeAlternateIcon(for: selectedPreset)
        }
        .id("general.appearance")
    }

    private var themePreviewCards: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(AppTheme.Preset.allCases) { preset in
                    themePreviewCard(preset)
                }
            }
            .padding(.vertical, 3)
        }
        .contentMargins(.horizontal, 1)
        .accessibilityLabel("Accent and app icon previews")
    }

    private var surfaceThemePreviewCards: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(AppTheme.SurfaceTheme.allCases) { theme in
                    let isSelected = surfaceThemeRawValue == theme.rawValue
                    Button {
                        if reduceMotion {
                            surfaceThemeRawValue = theme.rawValue
                        } else {
                            withAnimation(.snappy(duration: 0.24)) {
                                surfaceThemeRawValue = theme.rawValue
                            }
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(surfacePreviewGradient(theme))
                                .overlay(alignment: .topTrailing) {
                                    if isSelected { Image(systemName: "checkmark.circle.fill").padding(6) }
                                }
                                .overlay {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(.white.opacity(0.28))
                                }
                                .frame(height: 44)
                            Text(theme.title).font(.caption.weight(.semibold)).lineLimit(1)
                            Text(theme.subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .foregroundStyle(.primary)
                        .frame(width: 148, alignment: .leading)
                        .padding(8)
                        .background(isSelected ? AppTheme.accent.opacity(0.09) : .clear,
                                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(isSelected ? AppTheme.accent.opacity(0.65) : Color.primary.opacity(0.08))
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(theme.title), \(theme.subtitle)")
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(.vertical, 3)
        }
        .accessibilityLabel("Structural surface themes")
    }

    private func surfacePreviewGradient(_ theme: AppTheme.SurfaceTheme) -> LinearGradient {
        let colors: [Color] = switch theme {
        case .crystalLiquidGlass: [Color(red: 0.10, green: 0.23, blue: 0.38), .cyan.opacity(0.65)]
        case .oledMatrixGrid: [.black, Color(red: 0.01, green: 0.045, blue: 0.025)]
        case .appStoreFrost: [Color(uiColor: .systemGray5), Color(uiColor: .secondarySystemBackground)]
        case .obsidianDepth: [Color(red: 0.04, green: 0.045, blue: 0.06), Color(red: 0.18, green: 0.20, blue: 0.25)]
        case .royalVelvet: [Color(red: 0.12, green: 0.055, blue: 0.18), Color(red: 0.40, green: 0.20, blue: 0.55)]
        case .midnight: [Color(red: 0.035, green: 0.045, blue: 0.12), Color(red: 0.15, green: 0.22, blue: 0.48)]
        }
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private func themePreviewCard(_ preset: AppTheme.Preset) -> some View {
        let isSelected = selectedPreset == preset
        return Button {
            if reduceMotion {
                presetRawValue = preset.rawValue
            } else {
                withAnimation(.snappy(duration: 0.24)) {
                    presetRawValue = preset.rawValue
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Image(systemName: preset == .midnight ? "moon.stars.fill" : "sparkles")
                        .font(.headline)
                    Spacer(minLength: 0)
                    if isSelected { Image(systemName: "checkmark.circle.fill") }
                }
                Text(preset.title).font(.subheadline.weight(.semibold))
                Text(preset.subtitle).font(.caption2).opacity(0.86)
            }
            .foregroundStyle(.white)
            .padding(12)
            .frame(width: 145, height: 94, alignment: .leading)
            .background(preset.gradient, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(isSelected ? Color.primary.opacity(0.8) : Color.white.opacity(0.28), lineWidth: 1)
            }
            .shadow(color: preset.accent.opacity(isSelected ? 0.26 : 0.12), radius: 8, y: 4)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(preset.title) accent and icon palette, \(preset.subtitle)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func migrateLegacyAccentIfNeeded() {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: AppTheme.presetStorageKey) == nil,
              let legacy = AppTheme.Preset.legacyAccent(defaults.string(forKey: "accentColor")) else {
            return
        }
        presetRawValue = legacy.rawValue
    }

    private static func hexValue(for color: Color) -> String? {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        guard UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return nil }
        let redByte = Int((red * 255).rounded())
        let greenByte = Int((green * 255).rounded())
        let blueByte = Int((blue * 255).rounded())
        return String(format: "#%02X%02X%02X", redByte, greenByte, blueByte)
    }
}
