// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// Background refresh and scheduled automation preferences.
struct AutomationSettingsSection: View {
    let container: AppContainer

    @AppStorage("autoRefreshEnabled") private var autoRefreshEnabled = true
    @AppStorage("autoRefreshWindowDays") private var windowDays = 7

    var body: some View {
        Section("Background Refresh") {
            Toggle("Refresh eligible apps automatically", isOn: $autoRefreshEnabled)
                .onChange(of: autoRefreshEnabled) { _, enabled in
                    container.autoRefreshScheduler.setEnabled(enabled)
                }
            Stepper("Re-sign apps expiring within \(windowDays) days", value: $windowDays, in: 1...30)
            Text("""
    KagiStore checks in the background when iOS permits it. Eligible apps are re-signed from
    local archives when valid signing credentials are available; profile replacement and
    revocation recovery still depend on the configured device-service providers.
    """)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }

        Section("Shortcuts") {
            NavigationLink {
                ShortcutsCatalogView()
            } label: {
                LabeledContent("Available actions", value: "\(StoreShortcuts.descriptors.count)")
            }
            Text("Every action is also reachable from Siri and the Shortcuts app.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

/// Read-only catalogue of the published intents.
struct ShortcutsCatalogView: View {
    var body: some View {
        List {
            ForEach(StoreShortcuts.descriptors) { descriptor in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: descriptor.symbol)
                        .foregroundStyle(.tint)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(descriptor.title).font(.subheadline.weight(.semibold))
                        Text(descriptor.summary).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .navigationTitle("Shortcuts")
    }
}
