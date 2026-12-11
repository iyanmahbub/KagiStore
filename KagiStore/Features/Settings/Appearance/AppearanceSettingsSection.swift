// Copyright (c) KagiStore. All rights reserved.

import SwiftUI
import UIKit

/// Adaptive accent presets, coordinated Home Screen icons, and system appearance preferences.
struct AppearanceSettingsSection: View {
    @AppStorage(AppTheme.presetStorageKey) private var presetRawValue = AppTheme.Preset.storeBlue.rawValue
    @AppStorage(AppTheme.syncIconStorageKey) private var syncIconToTheme = true
    @AppStorage("appearanceStyle") private var appearance = "system"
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
            Picker("Theme preset", selection: $presetRawValue) {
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
                "Choose an accent and system color scheme independently. Language sets locale formatting "
                    + "and layout direction; static labels remain in English. Reduce Motion is respected."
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
        .accessibilityLabel("Theme previews")
    }

    private func themePreviewCard(_ preset: AppTheme.Preset) -> some View {
        let isSelected = selectedPreset == preset
        return Button {
            withAnimation(.snappy(duration: 0.24)) {
                presetRawValue = preset.rawValue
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
        .accessibilityLabel("\\(preset.title) theme, \\(preset.subtitle)")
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
