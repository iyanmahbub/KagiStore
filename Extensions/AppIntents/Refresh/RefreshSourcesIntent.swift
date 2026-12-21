//
//  RefreshSourcesIntent.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import AppIntents
import KagiStoreKit

/// Shortcut actions exposed by KagiStore.
///
/// These run without the UI where possible so automations can refresh
/// sources and start downloads in the background.

struct RefreshSourcesIntent: AppIntent {
    static var title: LocalizedStringResource = "Refresh KagiStore Sources"
    static var description = IntentDescription("Fetches every enabled source and rebuilds the catalog.")

    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let environment = AppEnvironment.shared
        await environment.bootstrap()
        await environment.sourceStore.refreshAll()
        let count = environment.sourceStore.catalog.appCount
        return .result(dialog: "Refreshed \(count) apps.")
    }
}
