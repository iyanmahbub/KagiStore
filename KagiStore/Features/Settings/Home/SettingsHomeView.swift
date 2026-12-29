//
//  SettingsHomeView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI

/// Settings home: quick actions, the feature toggles that are not
/// tied to a specific settings area, and what this build ships with.
struct SettingsHomeView: View {
    @EnvironmentObject private var environment: AppEnvironment

    var body: some View {
        Section("Home") {
            QuickActionsView()
            NavigationLink {
                AnyView(DevicesView())
                    .kagiEnvironment()
            } label: {
                Label("Devices", systemImage: "desktopcomputer")
            }
            FeatureTogglesView()
        }
        Section("Build") {
            LabeledContent(
                "Version",
                value: "\(environment.buildConfiguration.version) (\(environment.buildConfiguration.build))")
            ForEach(buildFlagNames, id: \.self) { name in
                LabeledContent(name) {
                    Text(
                        environment.buildConfiguration.flag(name)
                            ? "On" : "Off"
                    )
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    /// Sorted flag names so the section order is stable across launches.
    private var buildFlagNames: [String] {
        environment.buildConfiguration.featureFlags.keys.sorted()
    }
}
