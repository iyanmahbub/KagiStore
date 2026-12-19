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

struct DownloadAppIntent: AppIntent {
    static var title: LocalizedStringResource = "Download KagiStore App"
    static var description = IntentDescription("Fetches a package by bundle identifier and queues it for install.")

    static var openAppWhenRun = false

    @Parameter(title: "Bundle Identifier")
    var bundleIdentifier: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let environment = AppEnvironment.shared
        await environment.bootstrap()

        guard let entry = environment.sourceStore.catalog.entry(
            bundleIdentifier: bundleIdentifier),
            let version = entry.newestVersion,
            let link = version.preferredLink else {
            throw $bundleIdentifier.needsValueError(
                "No downloadable app with that identifier was found.")
        }

        let custom = environment.packageOptionsStore
        let request = InstallRequest(
            source: .remote(link.url),
            channel: .export,
            workspaceDirectory: AppEnvironment.workspaceDirectory,
            edits: custom.installEdits,
            injections: custom.injections,
            injectionOptions: custom.injectionOptions,
            appGroups: custom.installAppGroups)
        await environment.downloadStore.startInstall(request,
                                                     title: entry.app.name)
        return .result(dialog: "Downloading \(entry.app.name).")
    }
}

struct InstallQueueStatusIntent: AppIntent {
    static var title: LocalizedStringResource = "KagiStore Queue Status"
    static var description = IntentDescription("Reports how many downloads and installs are active.")

    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let environment = AppEnvironment.shared
        let active = environment.downloadStore.activeCount
        let failed = environment.downloadStore.hasFailures
        let message = active == 0
            ? "Nothing in the queue."
            : "\(active) item(s) active."
        return .result(dialog: failed ? message + " Some items failed." : message)
    }
}


