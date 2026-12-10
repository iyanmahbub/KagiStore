// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// Notification and interaction feedback preferences consumed by the app shell and download manager.
struct NotificationPreferencesSection: View {
    let container: AppContainer

    @AppStorage("liveActivitiesEnabled") private var liveActivitiesEnabled = true
    @AppStorage("hapticsEnabled") private var hapticsEnabled = true

    var body: some View {
        Section("Activity & Feedback") {
            Toggle("Download Live Activities", isOn: $liveActivitiesEnabled)
                .onChange(of: liveActivitiesEnabled) { _, enabled in
                    container.downloads.setLiveActivitiesEnabled(enabled)
                }
            Toggle("Navigation haptics", isOn: $hapticsEnabled)
            Text("Live Activities show download progress. Navigation haptics affect tab selection only.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .id("notifications.feedback")
    }
}
