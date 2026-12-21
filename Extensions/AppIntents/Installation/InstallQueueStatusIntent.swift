//
//  InstallQueueStatusIntent.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import AppIntents
import KagiStoreKit

struct InstallQueueStatusIntent: AppIntent {
    static var title: LocalizedStringResource = "KagiStore Queue Status"
    static var description = IntentDescription("Reports how many downloads and installs are active.")

    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let environment = AppEnvironment.shared
        let active = environment.downloadStore.activeCount
        let failed = environment.downloadStore.hasFailures
        let message =
            active == 0
            ? "Nothing in the queue."
            : "\(active) item(s) active."
        let detail = failed ? message + " Some items failed." : message
        return .result(dialog: "\(detail)")
    }
}
