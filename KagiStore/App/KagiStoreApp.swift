// Copyright (c) KagiStore. All rights reserved.

import SwiftUI
import SwiftData

@main
struct KagiStoreApp: App {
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
            } else {
                ContentUnavailableView("Storage unavailable", systemImage: "externaldrive.badge.exclamationmark", description: Text(startupError ?? "Unable to open the local store."))
            }
        }
    }
}
