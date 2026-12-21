//
//  AppearanceView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import UIKit
import KagiStoreKit

/// The theme system's settings screen: visual presets with live
/// swatches, accent color, interface style, typography, and motion.
///
/// Ported from the verified appearance screen in the owner's
/// flagship project and reduced to what this app ships — the
/// workspace-specific sections (store cells, sounds, library icons)
/// do not exist here.
struct AppearanceView: View {
    @EnvironmentObject private var settingsStore: SettingsStore
    @ObservedObject private var appearance = AppearanceStore.shared

    @State private var confirmResetAppearance = false

    private var fontFamilyBinding: Binding<String> {
        Binding(
            get: { appearance.fontFamily.rawValue },
            set: { appearance.setFontFamily(ThemeFontFamily(rawValue: $0) ?? .system) }
        )
    }

    private var fontScaleBinding: Binding<Double> {
        Binding(
            get: { appearance.fontScale },
            set: { appearance.setFontScale($0) }
        )
    }

    private var animationsBinding: Binding<Bool> {
        Binding(
            get: { appearance.animationsEnabled },
            set: { appearance.setAnimationsEnabled($0) }
        )
    }

    private var tintColorBinding: Binding<Color> {
        Binding(
            get: { Color.userTint },
            set: { appearance.setUserTint(hex: $0.toHex()) }
        )
    }

    /// A miniature of the preset: its background, card, and accent.
    private func themeSwatch(_ theme: VisualTheme) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: Theme.Radius.medium)
                .fill(Theme.background(for: theme))
            VStack(alignment: .leading, spacing: 5) {
                Capsule()
                    .fill(Color(hex: theme.defaultAccentHex))
                    .frame(width: 22, height: 4)
                RoundedRectangle(cornerRadius: 4)
                    .fill(Theme.card(for: theme))
                    .frame(height: 15)
                RoundedRectangle(cornerRadius: 4)
                    .fill(Theme.card(for: theme))
                    .frame(height: 8)
            }
            .padding(8)
        }
        .frame(width: 58, height: 58)
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.medium)
                .stroke(Color.secondary.opacity(0.25))
        )
        .preferredColorScheme(theme.preferredColorScheme)
        .accessibilityHidden(true)
    }

    var body: some View {
        Form {
            Section {
                ForEach(VisualTheme.allCases) { theme in
                    Button {
                        appearance.setVisualTheme(theme)
                    } label: {
                        HStack(spacing: Theme.Spacing.medium) {
                            themeSwatch(theme)
                            VStack(alignment: .leading, spacing: Theme.Spacing.xSmall) {
                                Text(theme.titleKey)
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                Text(theme.descriptionKey)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                            if appearance.visualTheme == theme {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(Theme.tint)
                            }
                        }
                        .padding(.vertical, Theme.Spacing.xSmall)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(appearance.visualTheme == theme ? .isSelected : [])
                }
            } header: {
                Text("Visual Theme")
            } footer: {
                Text("System follows your interface style. Presets choose their own light or dark surfaces. Your custom accent is kept.")
            }

            Section {
                ColorPicker("Custom Theme Color", selection: tintColorBinding, supportsOpacity: false)
                    .tint(Color.userTint)
                Button("Use theme accent") {
                    appearance.setUserTint(hex: nil)
                }
            } footer: {
                Text("Pick any color; it applies across the app instantly.")
            }

            Section {
                Picker("Interface Style", selection: $settingsStore.appearance) {
                    Text("System").tag(StoreConfiguration.Appearance.system)
                    Text("Light").tag(StoreConfiguration.Appearance.light)
                    Text("Dark").tag(StoreConfiguration.Appearance.dark)
                }
                .disabled(appearance.visualTheme.preferredColorScheme != nil)
            } header: {
                Text("Interface Style")
            } footer: {
                Text("Applies while the System theme is selected; presets own their appearance.")
            }

            Section {
                Picker("Font", selection: fontFamilyBinding) {
                    ForEach(ThemeFontFamily.allCases) { family in
                        Text(family.titleKey)
                            .font(.system(.body, design: family.design))
                            .tag(family.rawValue)
                    }
                }
                .pickerStyle(.menu)

                HStack {
                    Text("A")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Slider(value: fontScaleBinding, in: 0.9...1.15, step: 0.05)
                        .tint(Color.userTint)
                    Text("A")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Color.userTint)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(Text("Font size"))

                Toggle("Button feedback animations", isOn: animationsBinding)
                    .tint(Color.userTint)
            } header: {
                Text("Font & Motion")
            } footer: {
                Text(
                    "System typography is recommended. Font sizing follows Dynamic Type; technical identifiers keep monospaced styling. Button feedback respects Reduce Motion."
                )
            }

            Section {
                Button("Reset appearance", role: .destructive) {
                    confirmResetAppearance = true
                }
            } footer: {
                Text(
                    "Restores the System theme, system font, default text scale, button feedback, and your accent. Sources, libraries, and certificates are unchanged."
                )
            }
        }
        .navigationTitle("Appearance")
        .confirmationDialog("Reset appearance?", isPresented: $confirmResetAppearance, titleVisibility: .visible) {
            Button("Reset appearance", role: .destructive) {
                appearance.setVisualTheme(.system)
                appearance.setFontFamily(.system)
                appearance.setFontScale(1)
                appearance.setAnimationsEnabled(true)
                appearance.setUserTint(hex: nil)
                settingsStore.appearance = .system
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}
