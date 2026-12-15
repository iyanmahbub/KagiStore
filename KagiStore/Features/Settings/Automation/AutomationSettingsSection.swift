// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// Background refresh and scheduled automation preferences.
struct AutomationSettingsSection: View {
    let container: AppContainer

    @AppStorage("autoRefreshEnabled") private var autoRefreshEnabled = true
    @AppStorage("keepAppsSigned") private var keepAppsSigned = true
    @AppStorage("selfHealRevokedApps") private var selfHealRevokedApps = true
    @AppStorage("automaticAppUpdatesEnabled") private var automaticAppUpdatesEnabled = false
    @AppStorage("wifiOnlyDownloads") private var wifiOnlyDownloads = false
    @AppStorage("automaticInstallWindowEnabled") private var installWindowEnabled = false
    @AppStorage("automaticInstallWindowStartHour") private var installWindowStartHour = 23
    @AppStorage("automaticInstallWindowEndHour") private var installWindowEndHour = 5
    @AppStorage("autoRefreshWindowDays") private var windowDays = AutoRefreshScheduler.defaultRenewalWindowDays
    @AppStorage("autoRefreshIntervalHours") private var intervalHours = AutoRefreshScheduler.defaultIntervalHours
    @AppStorage(AutoRefreshScheduler.lastRefreshPreferenceKey) private var lastRefreshTimestamp = 0.0

    private var lastRefreshDescription: String {
        guard lastRefreshTimestamp > 0 else { return "Never" }
        return Date(timeIntervalSince1970: lastRefreshTimestamp)
            .formatted(date: .abbreviated, time: .shortened)
    }

    var body: some View {
        Section {
            Toggle("Refresh eligible apps automatically", isOn: $autoRefreshEnabled)
                .onChange(of: autoRefreshEnabled) { _, enabled in
                    container.autoRefreshScheduler.setEnabled(enabled)
                }
            Toggle("Keep signed apps renewed", isOn: $keepAppsSigned)
                .onChange(of: keepAppsSigned) { _, _ in
                    container.autoRefreshScheduler.updateSchedulingState()
                }
            Toggle("Re-sign apps affected by revoked certificates", isOn: $selfHealRevokedApps)
            Toggle("Queue app updates after source refresh", isOn: $automaticAppUpdatesEnabled)
            Toggle("Wi-Fi only automatic downloads", isOn: $wifiOnlyDownloads)
            Toggle("Limit automatic installs to a time window", isOn: $installWindowEnabled)
            if installWindowEnabled {
                Stepper("Install window starts at \(installWindowStartHour):00", value: $installWindowStartHour, in: 0...23)
                Stepper("Install window ends at \(installWindowEndHour):00", value: $installWindowEndHour, in: 0...23)
                Text("Overnight windows, such as 23:00–05:00, continue across midnight.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Stepper("Re-sign apps expiring within \(windowDays) days", value: $windowDays, in: 1...30)
            Stepper("Request refresh after \(intervalHours) hours", value: $intervalHours, in: 6...48, step: 6)
                .onChange(of: intervalHours) { _, _ in
                    container.autoRefreshScheduler.schedule()
                }
            LabeledContent("Last Refreshed", value: lastRefreshDescription)
            Text("""
    This is an earliest refresh request, not a guaranteed timer; iOS decides when background work runs.
    Eligible apps are re-signed from local archives when valid credentials are available. Profile
    replacement and revocation recovery still depend on the configured device-service providers.
    """)
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: {
            Text("Background Refresh")
        }
        .id("automation.background")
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
