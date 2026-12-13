// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Signing
import Storage
import UserNotifications

@MainActor
enum DiscoverUpdateNotifications {
    static func checkForUpdates(
        libraryApps: [StoredLibraryApp],
        cachedApps: [StoredDiscoverApp],
        storedIdentifiers: String
    ) async {
        let watchedIdentifiers = Set(
            DiscoverPreferenceStore.identifiers(from: storedIdentifiers).map { baseBundleIdentifier($0) }
        )
        guard !watchedIdentifiers.isEmpty else { return }
        let packages = SourceFeedParser().groupAppsByBundleID(cachedApps.map(\.storefrontPackage))
            .flatMap { $0.apps }
        for libraryApp in libraryApps {
            let bundleIdentifier = baseBundleIdentifier(libraryApp.bundleIdentifier)
            guard watchedIdentifiers.contains(bundleIdentifier),
                  let latest = packages
                    .filter({ baseBundleIdentifier($0.bundleIdentifier) == bundleIdentifier })
                    .sorted(by: { PreSignValidator.compareVersions($0.version, isLessThan: $1.version) })
                    .last,
                  PreSignValidator.compareVersions(libraryApp.version, isLessThan: latest.version) else {
                continue
            }
            let preferenceKey = "discover.last-notified-version.\(bundleIdentifier)"
            guard UserDefaults.standard.string(forKey: preferenceKey) != latest.version else { continue }
            let scheduled = await schedule(
                appName: libraryApp.name,
                bundleIdentifier: bundleIdentifier,
                version: latest.version
            )
            if scheduled { UserDefaults.standard.set(latest.version, forKey: preferenceKey) }
        }
    }

    static func requestAuthorization() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
    }

    private nonisolated static func notificationAuthorizationStatus(
        from center: UNUserNotificationCenter
    ) async -> UNAuthorizationStatus {
        await withCheckedContinuation { continuation in
            center.getNotificationSettings { @Sendable settings in
                continuation.resume(returning: settings.authorizationStatus)
            }
        }
    }

    private static func baseBundleIdentifier(_ value: String) -> String {
        let base = value.components(separatedBy: ".clone.").first ?? value
        return base.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func schedule(appName: String, bundleIdentifier: String, version: String) async -> Bool {
        let center = UNUserNotificationCenter.current()
        let authorizationStatus = await notificationAuthorizationStatus(from: center)
        guard authorizationStatus == .authorized || authorizationStatus == .provisional else {
            return false
        }
        let content = UNMutableNotificationContent()
        content.title = "Update available"
        content.body = "\(appName) is now available at version \(version)."
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
        let identifier = "discover-update-\(bundleIdentifier)"
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
        return await withCheckedContinuation { continuation in
            center.add(request) { @Sendable error in
                continuation.resume(returning: error == nil)
            }
        }
    }
}
