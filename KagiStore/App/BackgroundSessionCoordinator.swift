// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import UIKit
import UserNotifications

/// Re-attaches the background download session after iOS relaunches the app to deliver
/// transfer events, and forwards those events to the live ``DownloadManager``.
///
/// iOS reinvokes `application(_:handleEventsForBackgroundURLSession:completionHandler:)`
/// instead of the normal launch path whenever a background transfer finishes while the app
/// is suspended. Without this class those transfers complete into a void and the queue
/// stays stuck on "Downloading".
private final class ForegroundNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .badge])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        guard let value = response.notification.request.content.userInfo["renewalURL"] as? String,
              let url = URL(string: value) else {
            completionHandler()
            return
        }
        Task { @MainActor in
            UIApplication.shared.open(url)
        }
        completionHandler()
    }
}

@MainActor
final class BackgroundSessionCoordinator: NSObject, UIApplicationDelegate {
    private let notificationDelegate = ForegroundNotificationDelegate()
    private var completionHandlers: [String: () -> Void] = [:]
    private weak var downloadManager: DownloadManager?
    private var observer: (any NSObjectProtocol)?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        let renewAction = UNNotificationAction(
            identifier: "RENEW_NOW",
            title: "Renew Now",
            options: [.foreground]
        )
        let expiryCategory = UNNotificationCategory(
            identifier: "APP_EXPIRY_REMINDER",
            actions: [renewAction],
            intentIdentifiers: [],
            options: []
        )
        let center = UNUserNotificationCenter.current()
        center.delegate = notificationDelegate
        center.setNotificationCategories([expiryCategory])
        return true
    }

    func register(downloadManager: DownloadManager) {
        self.downloadManager = downloadManager
        observeSessionDrain()
    }

    private func observeSessionDrain() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: .backgroundDownloadSessionDidFinishEvents,
            object: nil,
            queue: nil
        ) { @Sendable [weak self] note in
            guard let identifier = note.object as? String else { return }
            Task { @MainActor [weak self] in
                self?.backgroundSessionDidFinishEvents(for: identifier)
            }
        }
    }

    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        completionHandlers[identifier] = completionHandler
        if identifier == BackgroundDownloadTransport.sessionIdentifier {
            downloadManager?.resumeInterruptedDownloads()
        }
    }

    func applicationDidEnterBackground(_ application: UIApplication) {
        // Flush any pending queue mutations so a relaunch restores exact state.
        downloadManager?.persistNow()
    }

    /// Invoked once the background URL session drains; releases the system's snapshot handler.
    func backgroundSessionDidFinishEvents(for identifier: String) {
        guard let handler = completionHandlers.removeValue(forKey: identifier) else { return }
        handler()
    }
}
