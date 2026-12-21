//
//  SigningModeView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Quick access to the same persisted signing-backend preference used by
/// the install pipeline and Settings.
struct SigningModeView: View {
    @EnvironmentObject private var settingsStore: SettingsStore

    var body: some View {
        Form {
            Section {
                Picker("Mode", selection: $settingsStore.configuration.signingMode) {
                    ForEach(SigningBackendSelection.allCases, id: \.self) { selection in
                        Text(selection.displayName).tag(selection)
                    }
                }
                .pickerStyle(.inline)
            } header: {
                Text("Signing backend")
            } footer: {
                Text(
                    "Automatic selects a compatible backend for each install. A named backend is used when it supports the package's required signing features; unsupported requests fail instead of silently falling back."
                )
            }

            Section {
                Label(
                    settingsStore.configuration.signingMode.displayName,
                    systemImage: settingsStore.configuration.signingMode == .automatic
                        ? "wand.and.stars" : "signature")
                Text("This setting is shared with Settings and applies to future signing operations.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Current selection")
            }
        }
        .navigationTitle("Signing Mode")
        .navigationBarTitleDisplayMode(.inline)
    }
}
