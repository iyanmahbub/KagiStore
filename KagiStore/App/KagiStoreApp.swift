// Copyright (c) KagiStore. All rights reserved.

import CoreSpotlight
import Storage
import SwiftData
import SwiftUI

@main
struct KagiStoreApp: App {
    @UIApplicationDelegateAdaptor(BackgroundSessionCoordinator.self) private var appDelegate
    private let container: AppContainer?
    private let startupError: String?

    init() {
        do {
            container = AppContainer(persistence: try PersistenceController())
            startupError = nil
        } catch {
            container = nil
            startupError = error.localizedDescription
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
                        container.clipboardWatcher.start()
                        appDelegate.register(downloadManager: container.downloads)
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
