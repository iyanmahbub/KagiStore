// Copyright (c) KagiStore. All rights reserved.

import KagiStoreNetwork
import UIKit

/// Keeps responder lifetime tied to the application, not to a transient Toolbox/Settings view.
@MainActor
final class LoopbackTunnelLifecycle {
    private let responder: LoopbackTunnelServer
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var observers: [NSObjectProtocol] = []

    init(responder: LoopbackTunnelServer) {
        self.responder = responder
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { @Sendable [weak self] _ in
            Task { @MainActor in self?.didEnterBackground() }
        })
        observers.append(center.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { @Sendable [weak self] _ in
            Task { @MainActor in self?.willEnterForeground() }
        })
        if UserDefaults.standard.bool(forKey: "loopbackTunnel.enabled") {
            Task { try? await responder.start() }
        }
    }

    private func didEnterBackground() {
        guard UserDefaults.standard.bool(forKey: "loopbackTunnel.enabled"),
              backgroundTaskID == .invalid else { return }
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(
            withName: "Local Loopback Tunnel"
        ) { @Sendable [weak self] in
            Task { @MainActor in self?.stopAfterBackgroundTime() }
        }
        if backgroundTaskID == .invalid {
            stopAfterBackgroundTime()
        }
    }

    private func willEnterForeground() {
        endBackgroundTask()
        guard UserDefaults.standard.bool(forKey: "loopbackTunnel.enabled") else { return }
        Task { try? await responder.start() }
    }

    private func stopAfterBackgroundTime() {
        Task { await responder.stop() }
        UserDefaults.standard.set(false, forKey: "loopbackTunnel.enabled")
        endBackgroundTask()
    }

    private func endBackgroundTask() {
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
    }
}
