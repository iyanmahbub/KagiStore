// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// Adaptive accent presets, coordinated Home Screen icons, and system appearance preferences.
struct AppearanceSettingsSection: View {
    @AppStorage(AppTheme.presetStorageKey) private var presetRawValue = AppTheme.Preset.storeBlue.rawValue
    @AppStorage(AppTheme.syncIconStorageKey) private var syncIconToTheme = true
    @AppStorage("appearanceStyle") private var appearance = "system"

    private var selectedPreset: AppTheme.Preset {
        AppTheme.Preset(rawValue: presetRawValue) ?? .storeBlue
    }

    var body: some View {
        Section("Appearance") {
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

            Toggle("Match Home Screen icon to accent", isOn: $syncIconToTheme)

            Picker("Color scheme", selection: $appearance) {
                Text("System").tag("system")
                Text("Light").tag("light")
                Text("Dark").tag("dark")
            }
        } footer: {
            Text("Choose an accent and system color scheme independently. When icon matching is on, the Home Screen icon follows the selected preset.")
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
    }

    private func migrateLegacyAccentIfNeeded() {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: AppTheme.presetStorageKey) == nil,
              let legacy = AppTheme.Preset.legacyAccent(defaults.string(forKey: "accentColor")) else {
            return
        }
        presetRawValue = legacy.rawValue
    }
}
