// Copyright (c) KagiStore. All rights reserved.

import CoreSpotlight
import Foundation
import Storage
import SwiftData
import SwiftUI

@main
struct KagiStoreApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @UIApplicationDelegateAdaptor(BackgroundSessionCoordinator.self) private var appDelegate
    private let container: AppContainer?
    private let startupError: String?

    init() {
        let isUITesting = ProcessInfo.processInfo.arguments.contains("--uitesting")
        if isUITesting { UITestFixtures.resetPreferences() }
        do {
            let persistence = try PersistenceController(inMemory: isUITesting)
            let appContainer = AppContainer(persistence: persistence)
            if isUITesting {
                UITestFixtures.seed(persistence.container.mainContext)
                if ProcessInfo.processInfo.arguments.contains("--uitesting-settings") {
                    appContainer.tabs.settingsPresented = true
                }
            }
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
                NavigationShell(container: container)
                    .modelContainer(container.persistence.container)
                    .onOpenURL { url in
                        Task { await container.handleIncomingURL(url) }
                    }
                    .onContinueUserActivity(CSSearchableItemActionType) { activity in
                        container.handleSpotlightActivity(activity)
                    }
                    .task {
                        guard !ProcessInfo.processInfo.arguments.contains("--uitesting") else { return }
                        container.migratePersistedAnisetteEndpoints()
                        container.clipboardWatcher.start()
                        appDelegate.register(downloadManager: container.downloads)
                        await container.diagnostics.record(
                            domain: .appLifecycle,
                            operation: "application-start",
                            stage: "ready",
                            severity: .info,
                            humanSummary: "Application services are ready."
                        )
                    }
                    .onChange(of: scenePhase) { _, phase in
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
