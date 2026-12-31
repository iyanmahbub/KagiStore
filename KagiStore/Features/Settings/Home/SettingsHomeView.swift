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
    @EnvironmentObject private var sourceStore: SourceStore
    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var signingStore: SigningStore
    @EnvironmentObject private var downloadStore: DownloadStore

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
        Section("At a Glance") {
            LabeledContent("Enabled sources", value: "\\(sourceStore.records.filter(\\.isEnabled).count)")
            LabeledContent("Library apps", value: "\\(libraryStore.entries.count)")
            LabeledContent("Signing identities", value: "\\(signingStore.identities.count)")
            LabeledContent("Provisioning profiles", value: "\\(signingStore.profiles.count)")
            LabeledContent("Download records", value: "\\(downloadStore.items.count)")
            LabeledContent(
                "Local install server",
                value: environment.installServer.isRunning ? "Running" : "Stopped"
            )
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
