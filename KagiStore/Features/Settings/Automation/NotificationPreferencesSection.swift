// Copyright (c) KagiStore. All rights reserved.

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
    @AppStorage("expiryReminderHours") private var expiryReminderHours = 24

    var body: some View {
        Section("Activity & Feedback") {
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
            Picker("Remind before expiry", selection: $expiryReminderHours) {
                Text("6 hours").tag(6)
                Text("12 hours").tag(12)
                Text("24 hours").tag(24)
                Text("48 hours").tag(48)
            }
            .disabled(!expiryRemindersEnabled)
            .onChange(of: expiryReminderHours) { _, _ in
                Task { await container.scheduleExpiryReminders() }
            }
            Text("Navigation, button, completion, and error feedback are controlled independently.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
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
