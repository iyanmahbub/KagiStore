// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import UserNotifications

/// Posts one local notification for newly discovered catalog entries matching saved terms.
enum SearchKeywordAlertNotifier {
    static let storageKey = "search.keywordAlerts"

    private nonisolated static func notificationAuthorizationStatus(
        from center: UNUserNotificationCenter
    ) async -> UNAuthorizationStatus {
        await withCheckedContinuation { continuation in
            center.getNotificationSettings { @Sendable settings in
                continuation.resume(returning: settings.authorizationStatus)
            }
        }
    }

    @MainActor
    static func notifyForNewApps(_ apps: [StoredDiscoverApp]) async {
        let terms = UserDefaults.standard.string(forKey: storageKey)?
            .split(separator: "\n")
            .map(String.init)
            .filter { !$0.isEmpty } ?? []
        guard !terms.isEmpty, !apps.isEmpty else { return }
        let authorizationStatus = await notificationAuthorizationStatus(
            from: UNUserNotificationCenter.current()
        )
        guard authorizationStatus == .authorized || authorizationStatus == .provisional else {
            return
        }
        let matches = apps.compactMap { app -> String? in
            let searchable = [app.name, app.bundleIdentifier, app.developerName, app.subtitle]
                .compactMap { $0 }
                .joined(separator: " ")
            return terms.contains(where: { searchable.localizedCaseInsensitiveContains($0) }) ? app.name : nil
        }
        let names = Array(Set(matches)).sorted()
        guard !names.isEmpty else { return }
        let content = UNMutableNotificationContent()
        content.title = "Saved search match found"
        content.body = names.prefix(3).joined(separator: ", ")
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "search-keyword-match-\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().add(request) { @Sendable _ in
                continuation.resume()
            }
        }
    }
}
