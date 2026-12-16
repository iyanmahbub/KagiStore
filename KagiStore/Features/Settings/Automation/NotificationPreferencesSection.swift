// Copyright (c) KagiStore. All rights reserved.

import Foundation
import SwiftUI
import UserNotifications

/// Notification and interaction feedback preferences consumed by the app shell and download manager.
struct NotificationPreferencesSection: View {
    let container: AppContainer

    @AppStorage("liveActivitiesEnabled") private var liveActivitiesEnabled = true
    @AppStorage("navigationHapticsEnabled") private var navigationHapticsEnabled = true
    @AppStorage("buttonHapticsEnabled") private var buttonHapticsEnabled = true
    @AppStorage("completionHapticsEnabled") private var completionHapticsEnabled = true
    @AppStorage("errorHapticsEnabled") private var errorHapticsEnabled = true
    @AppStorage("expiryRemindersEnabled") private var expiryRemindersEnabled = false

    var body: some View {
        Section {
            Toggle("Download Live Activities", isOn: $liveActivitiesEnabled)
                .onChange(of: liveActivitiesEnabled) { _, enabled in
                    container.downloads.setLiveActivitiesEnabled(enabled)
                }
            Toggle("Navigation selection haptics", isOn: $navigationHapticsEnabled)
            Toggle("Button tap haptics", isOn: $buttonHapticsEnabled)
            Toggle("Completion haptics", isOn: $completionHapticsEnabled)
            Toggle("Error haptics", isOn: $errorHapticsEnabled)
            Toggle("Certificate and app expiry reminders", isOn: $expiryRemindersEnabled)
                .onChange(of: expiryRemindersEnabled) { _, enabled in
                    Task {
                        if enabled {
                            _ = try? await UNUserNotificationCenter.current()
                                .requestAuthorization(options: [.alert, .sound])
                        }
                        await container.scheduleExpiryReminders()
                    }
                }
            Text("When enabled, alerts arrive 24 hours and 6 hours before signed apps or stored certificates expire. Tap Renew Now to refresh the app or eligible apps on the certificate.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text("Navigation, button, completion, and error feedback are controlled independently.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: { Text("Activity & Feedback") }
        .id("notifications.feedback")
        .onAppear(perform: migrateLegacyHaptics)
    }

    private func migrateLegacyHaptics() {
        let defaults = UserDefaults.standard
        let categoryKeys = [
            "navigationHapticsEnabled",
            "buttonHapticsEnabled",
            "completionHapticsEnabled",
            "errorHapticsEnabled"
        ]
        guard categoryKeys.allSatisfy({ defaults.object(forKey: $0) == nil }),
              let legacyValue = defaults.object(forKey: "hapticsEnabled") as? Bool else { return }
        for key in categoryKeys {
            defaults.set(legacyValue, forKey: key)
        }
    }
}
