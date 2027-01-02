//
//  StoreIntents.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import AppIntents
import Foundation
import KagiStoreKit

/// Shortcuts for the things KagiStore can actually perform: refresh source
/// feeds, renew eligible profiles, stage and download packages, review JIT
/// readiness, and inspect the authenticated device connection.
///
/// The intents report only what the app's own stores and engines produced. A
/// renewal that needs a sign-in says so; an install link that is not an https
/// `.ipa` is refused with the reason; a connection check names the transport the
/// router would try and the reason the others are out.

/// Renews every eligible profile through the same durable automation path used
/// by scheduled profile refresh. Full re-sign/reinstall is never implied.
struct RefreshAllAppsIntent: AppIntent {
    static let title: LocalizedStringResource = "Refresh Expiring App Profiles"
    static let description = IntentDescription(
        "Renews eligible provisioning profiles using the configured Apple Developer Portal session.")
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let environment = AppEnvironment.shared
        await environment.bootstrap()
        guard !environment.libraryStore.expiringSoon.isEmpty else {
            return .result(dialog: "No app profiles are currently due for refresh.")
        }
        _ = await environment.automationCoordinator.runManual(
            action: .refreshProfiles, title: "Shortcut profile refresh")
        return .result(dialog: environment.automationCoordinator.lastSummary)
    }
}

/// One app, chosen from the library. Runs the profile-only refresh transaction;
/// it does not silently fall back to a full re-sign or install.
struct RefreshAppIntent: AppIntent {
    static let openAppWhenRun = true

    @Parameter(title: "App")
    var application: LibraryAppEntity?

    static let title: LocalizedStringResource = "Refresh One App Profile"
    static let description = IntentDescription(
        "Renews the selected app's embedded provisioning profiles when the existing signing grant is compatible.")

    static var parameterSummary: some ParameterSummary {
        Summary("Refresh the profile for \(\.$application)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let application else {
            throw $application.needsValueError("Choose an app to renew.")
        }
        let environment = AppEnvironment.shared
        await environment.bootstrap()
        guard
            let entry = environment.libraryStore.entries.first(where: {
                $0.bundleIdentifier == application.id
            })
        else {
            return .result(dialog: "\(application.name) is not in the library any more.")
        }
        let result = await environment.refreshProfilesOnly(
            bundleIdentifier: entry.bundleIdentifier)
        return .result(dialog: "\(application.name): \(result)")
    }
}

/// Starts a JIT session for one app with the mode the user chose.
struct EnableJITIntent: AppIntent {
    static let title: LocalizedStringResource = "Review JIT Readiness"
    static let description = IntentDescription(
        "Opens JIT diagnostics. This build does not include a debugger-attach transport, so the action cannot enable JIT.")
    static let openAppWhenRun = true

    @Parameter(title: "App")
    var application: LibraryAppEntity?

    @Parameter(title: "Mode", default: .automatic)
    var mode: JITModeOption

    static var parameterSummary: some ParameterSummary {
        Summary("Review JIT readiness for \(\.$application)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let environment = AppEnvironment.shared
        await environment.bootstrap()
        environment.pendingRoute = .jit
        let target = application?.name ?? "the selected app"
        let message =
            "JIT diagnostics are open for \(target). The debugger-attach transport is not implemented in this build; "
            + "\(mode.engineMode.title) was not attempted and JIT was not enabled."
        let dialog = IntentDialog(stringLiteral: message)
        return .result(dialog: dialog)
    }
}

/// Installs a package from a link, through the same deep link the site uses.
struct InstallIPAFromURLIntent: AppIntent {
    static let title: LocalizedStringResource = "Install an App from a Link"
    static let description = IntentDescription(
        "Downloads a .ipa or .tipa from an https link and adds it to KagiStore's install queue.")
    static let openAppWhenRun = true

    @Parameter(title: "Package URL")
    var packageURL: URL

    static var parameterSummary: some ParameterSummary {
        Summary("Install the package at \(\.$packageURL)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard packageURL.scheme?.lowercased() == "https" else {
            return .result(
                dialog: "Only https links install; \(packageURL.absoluteString) is not one.")
        }
        guard PackageExportFormat.isPackage(fileName: packageURL.lastPathComponent) else {
            return .result(
                dialog: "That link does not end in .ipa or .tipa, so it was not queued.")
        }
        let environment = AppEnvironment.shared
        await environment.bootstrap()
        guard let link = DeepLinkRouter.installLink(for: packageURL) else {
            return .result(dialog: "The install link could not be built for that URL.")
        }
        environment.handleDeepLink(link)
        return .result(
            dialog: "Queued \(packageURL.lastPathComponent) for download and signing.")
    }
}

/// Whether the phone can see the device, and over which transport.
struct CheckConnectionIntent: AppIntent {
    static let title: LocalizedStringResource = "Check KagiStore Device Connection"
    static let description = IntentDescription(
        "Refreshes the device listing and reports the transport KagiStore would use.")
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let environment = AppEnvironment.shared
        await environment.bootstrap()
        let apply = await environment.refreshDevicePresence()
        switch apply {
        case .applied(let page):
            return .result(
                dialog:
                    "Connected: \(page.deviceUDID) listed \(page.apps.count) app(s).")
        case .ignoredDuplicate, .ignoredOutOfOrder:
            return .result(dialog: "Connected: the listing was already current.")
        case .unavailable(let reason):
            return .result(
                dialog: "Not connected — \(reason.title). Pair the device or join its network.")
        case .rejected(let rejection):
            return .result(dialog: "The device refused the listing: \(rejection.detail)")
        }
    }
}

/// A library app as Shortcuts sees it.
struct LibraryAppEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "KagiStore App"
    static let defaultQuery = LibraryAppQuery()

    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }

    init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    init(entry: LibraryEntry) {
        self.init(id: entry.bundleIdentifier, name: entry.name)
    }
}

/// Supplies the library to Shortcuts from the same store the app reads.
struct LibraryAppQuery: EntityQuery {
    @MainActor
    func entities(for identifiers: [String]) async throws -> [LibraryAppEntity] {
        await AppEnvironment.shared.bootstrap()
        return AppEnvironment.shared.libraryStore.entries
            .filter { identifiers.contains($0.bundleIdentifier) }
            .map(LibraryAppEntity.init(entry:))
    }

    @MainActor
    func suggestedEntities() async throws -> [LibraryAppEntity] {
        await AppEnvironment.shared.bootstrap()
        return AppEnvironment.shared.libraryStore.entries.map(LibraryAppEntity.init(entry:))
    }
}

/// The attach mode as an App Intents parameter.
enum JITModeOption: String, AppEnum {
    case automatic
    case universal
    case legacy
    case maciOS
    case geode

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "JIT mode"
    static let caseDisplayRepresentations: [JITModeOption: DisplayRepresentation] = [
        .automatic: "Automatic",
        .universal: "Universal (TXM)",
        .legacy: "Legacy",
        .maciOS: "macOS on iOS",
        .geode: "Geode",
    ]

    var engineMode: JITSessionEngine.Mode {
        switch self {
        case .automatic: return .auto
        case .universal: return .universal
        case .legacy: return .legacy
        case .maciOS: return .maciOS
        case .geode: return .geode
        }
    }
}

/// Registers the shortcuts the app ships with.
struct KagiStoreShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RefreshAllAppsIntent(),
            phrases: ["Refresh expiring app profiles in \(.applicationName)"],
            shortTitle: "Refresh profiles",
            systemImageName: "arrow.clockwise")
        AppShortcut(
            intent: CheckConnectionIntent(),
            phrases: ["Check my device connection in \(.applicationName)"],
            shortTitle: "Check connection",
            systemImageName: "cable.connector")
        AppShortcut(
            intent: RefreshAppIntent(),
            phrases: ["Refresh the profile for \(\.$application) in \(.applicationName)"],
            shortTitle: "Refresh app profile",
            systemImageName: "arrow.clockwise")
        AppShortcut(
            intent: InstallIPAFromURLIntent(),
            phrases: ["Install an app from a link in \(.applicationName)"],
            shortTitle: "Install from link",
            systemImageName: "arrow.down.app")
        AppShortcut(
            intent: EnableJITIntent(),
            phrases: ["Review JIT readiness in \(.applicationName)"],
            shortTitle: "JIT readiness",
            systemImageName: "bolt")
    }
}
