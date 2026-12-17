// Copyright (c) KagiStore. All rights reserved.

import CoreSpotlight
import Foundation
import KagiStoreMachO
import Storage
import SwiftData
import SwiftUI

@main
struct KagiStoreApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @UIApplicationDelegateAdaptor(BackgroundSessionCoordinator.self) private var appDelegate
    @State private var crashLoopLaunchCount = 0
    @State private var isSafeRecoveryPresented = false
    private let container: AppContainer?
    private let startupError: String?
    init() {
        UserDefaults.standard.register(defaults: [
            "anisetteServerMode": "default",
            "anisetteServerPresetIndex": 0,
            "developerDeviceName": "iPhone"
        ])
        let isUITesting = ProcessInfo.processInfo.arguments.contains("--uitesting")
        let launchCount = isUITesting ? 0 : CrashLoopRecovery.beginLaunch()
        _crashLoopLaunchCount = State(initialValue: launchCount)
        _isSafeRecoveryPresented = State(
            initialValue: LaunchStabilityPolicy.requiresRecovery(consecutiveUnstableLaunches: launchCount)
        )
        if isUITesting { UITestFixtures.resetPreferences() }
        do {
            let persistence = try PersistenceController(inMemory: isUITesting)
            if isUITesting {
                try UITestFixtures.seed(persistence.container.mainContext)
            }
            let appContainer = AppContainer(persistence: persistence)
            container = appContainer
            startupError = nil
        } catch {
            container = nil
            startupError = error.localizedDescription
            let nsError = error as NSError
            let errorCode = "\(nsError.domain):\(nsError.code)"
            let technicalDetail = error.localizedDescription
            Task {
                await DiagnosticLogger.shared.record(
                    domain: .database,
                    operation: "store-initialization",
                    stage: "failed",
                    severity: .critical,
                    errorCode: errorCode,
                    humanSummary: "Local storage could not be initialized.",
                    technicalDetail: technicalDetail,
                    file: #fileID,
                    function: #function,
                    line: #line
                )
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            if let container {
                if isSafeRecoveryPresented {
                    SafeRecoveryView {
                        CrashLoopRecovery.clearRecoveryState()
                        crashLoopLaunchCount = 0
                        isSafeRecoveryPresented = false
                    }
                    .modelContainer(container.persistence.container)
                } else {
                    NavigationShell(container: container)
                    .modelContainer(container.persistence.container)
                    .environment(\.modelContext, container.persistence.container.mainContext)
                    .onOpenURL { url in
                        let incomingURL: URL
                        do {
                            incomingURL = url.isFileURL
                                ? try SecurityScopedFileCopier.copy(
                                    from: url,
                                    to: try SecurityScopedFileCopier.applicationSupportDirectory()
                                )
                                : url
                        } catch {
                            container.setAutomationMessage(
                                "Could not stage the opened file: \(error.localizedDescription)"
                            )
                            return
                        }
                        Task {
                            defer {
                                if incomingURL != url { try? FileManager.default.removeItem(at: incomingURL) }
                            }
                            await container.handleIncomingURL(incomingURL)
                        }
                    }
                    .onContinueUserActivity(CSSearchableItemActionType) { activity in
                        container.handleSpotlightActivity(activity)
                    }
                    .task {
                        if ProcessInfo.processInfo.arguments.contains("--uitesting") {
                            return
                        }
                        container.migratePersistedAnisetteEndpoints()
                        container.clipboardWatcher.migrateToOptInDefaultIfNeeded()
                        if container.clipboardWatcher.isEnabled {
                            container.clipboardWatcher.start()
                            await container.clipboardWatcher.inspectOnForeground()
                        }
                        appDelegate.register(downloadManager: container.downloads)
                        await container.diagnostics.record(
                            domain: .appLifecycle,
                            operation: "application-start",
                            stage: "ready",
                            severity: .info,
                            humanSummary: "Application services are ready."
                        )
                    }
                    .task {
                        guard !ProcessInfo.processInfo.arguments.contains("--uitesting") else { return }
                        try? await Task.sleep(for: .seconds(Double(LaunchStabilityPolicy.stableLaunchDurationSeconds)))
                        guard !Task.isCancelled, scenePhase == .active else { return }
                        CrashLoopRecovery.recordStableLaunch()
                        crashLoopLaunchCount = 0
                    }
                    .onChange(of: scenePhase) { _, phase in
                        if phase == .active, container.clipboardWatcher.isEnabled {
                            Task { await container.clipboardWatcher.inspectOnForeground() }
                        }
                        Task {
                            let stage = phase == .active ? "active" : phase == .background ? "background" : "inactive"
                            await container.diagnostics.record(
                                domain: .appLifecycle,
                                operation: "scene-phase",
                                stage: stage,
                                severity: .trace,
                                humanSummary: "Application scene changed state.",
                                state: ["phase": stage]
                            )
                        }
                    }
                }
            } else {
                ContentUnavailableView(
                    "Storage unavailable",
                    systemImage: "externaldrive.badge.exclamationmark",
                    description: Text(startupError ?? "Unable to open the local store.")
                )
            }
        }
        .commands {
            if let container {
                KeyboardShortcutHandler(container: container)
            }
        }
    }
}
