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
    static let title: LocalizedStringResource = "Refresh KagiStore Sources"
    static let description = IntentDescription("Fetches every enabled source and rebuilds the catalog.")

    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let environment = AppEnvironment.shared
        await environment.bootstrap()
        _ = await environment.automationCoordinator.runManual(
            action: .refreshSources, title: "Shortcut source refresh")
        return .result(dialog: environment.automationCoordinator.lastSummary)
    }
}
