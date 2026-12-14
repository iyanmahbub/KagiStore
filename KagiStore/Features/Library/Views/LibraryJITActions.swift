// Copyright (c) KagiStore. All rights reserved.

import Storage

@MainActor
extension LibraryView {
    func launchAssignedJIT(for app: StoredLibraryApp) {
        Task {
            do {
                try await container.launchAppWithJIT(bundleIdentifier: app.bundleIdentifier)
                statusMessage = "JIT enabled and launch requested for \(app.name)."
            } catch {
                statusMessage = "Could not launch \(app.name) with JIT: \(error.localizedDescription)"
            }
        }
    }
}
