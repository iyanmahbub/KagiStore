//
//  DownloadAppIntent.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import AppIntents
import KagiStoreKit

struct DownloadAppIntent: AppIntent {
    static let title: LocalizedStringResource = "Download KagiStore App"
    static let description = IntentDescription("Fetches a package by bundle identifier and queues it for install.")

    static let openAppWhenRun = false

    @Parameter(title: "Bundle Identifier")
    var bundleIdentifier: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let environment = AppEnvironment.shared
        await environment.bootstrap()

        guard
            let entry = environment.sourceStore.catalog.entry(
                bundleIdentifier: bundleIdentifier),
            let version = entry.newestVersion,
            let link = version.preferredLink
        else {
            throw $bundleIdentifier.needsValueError(
                "No downloadable app with that identifier was found.")
        }

        let custom = environment.packageOptionsStore
        let request = InstallRequest(
            source: .remote(link.url),
            channel: .export,
            workspaceDirectory: AppEnvironment.workspaceDirectory,
            edits: custom.installEdits,
            injections: custom.injections(forBundleIdentifier: bundleIdentifier),
            injectionOptions: custom.injectionOptions,
            appGroups: custom.installAppGroups)
        await environment.downloadStore.startInstall(
            request,
            title: entry.app.name)
        return .result(dialog: "Downloading \(entry.app.name).")
    }
}
