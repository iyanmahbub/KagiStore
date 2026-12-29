//
//  StoreIntents.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import AppIntents
import Foundation
import KagiStoreKit

/// Shortcuts for the things a user actually automates: see what is about to
/// expire, renew one app or all of them, install from a link, turn JIT on, and
/// check whether the phone can still see the device.
///
/// The intents report only what the app's own stores and engines produced. A
/// renewal that needs a sign-in says so; an install link that is not an https
/// `.ipa` is refused with the reason; a connection check names the transport the
/// router would try and the reason the others are out.

/// Every app whose profile is inside the renewal window.
struct RefreshAllAppsIntent: AppIntent {
    static let title: LocalizedStringResource = "Renew KagiStore Apps"
    static let description = IntentDescription(
        "Lists the apps whose profiles are about to expire and opens My Apps to renew them.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let environment = AppEnvironment.shared
        await environment.bootstrap()
        let expiring = environment.libraryStore.expiringSoon
        guard !expiring.isEmpty else {
            return .result(dialog: "Every profile is still inside its window.")
        }
        environment.pendingRoute = .library
        // Built as one string first: `dialog:` takes an `IntentDialog`, and a
        // concatenation expression cannot be converted to one in place.
        let names = expiring.prefix(3).map(\.name).joined(separator: ", ")
        let more = expiring.count > 3 ? "…" : ""
        let message = "\(expiring.count) app(s) need renewing: \(names)\(more). My Apps is open."
        let dialog = IntentDialog(stringLiteral: message)
        return .result(dialog: dialog)
    }
}

/// One app, chosen from the library.
struct RefreshAppIntent: AppIntent {
    static let title: LocalizedStringResource = "Renew a KagiStore App"
    static let description = IntentDescription(
        "Shows how long one app's profile lasts and opens it in My Apps.")
    static let openAppWhenRun = true

    @Parameter(title: "App")
    var application: LibraryAppEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Renew \(\.$application)")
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
        let now = Date()
        let remaining: String
        if let expiry = entry.profileExpiry {
            let seconds = expiry.timeIntervalSince(now)
            remaining =
                seconds <= 0
                ? "its profile has expired"
                : "its profile lasts another \(Int(seconds / 3_600)) h"
        } else {
            remaining = "no profile expiry is recorded"
        }
        environment.requestAppDetail(bundleIdentifier: entry.bundleIdentifier, tab: .library)
        return .result(dialog: "\(application.name): \(remaining). Opening it in My Apps.")
    }
}

/// Starts a JIT session for one app with the mode the user chose.
struct EnableJITIntent: AppIntent {
    static let title: LocalizedStringResource = "Enable JIT in KagiStore"
    static let description = IntentDescription(
        "Opens the JIT row for one app so the debugger attach can be started.")
    static let openAppWhenRun = true

    @Parameter(title: "App")
    var application: LibraryAppEntity?

    @Parameter(title: "Mode", default: .automatic)
    var mode: JITModeOption

    static var parameterSummary: some ParameterSummary {
        Summary("Enable JIT for \(\.$application) using \(\.$mode)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let environment = AppEnvironment.shared
        await environment.bootstrap()
        environment.pendingRoute = .jit
        let target = application?.name ?? "the app in the foreground"
        let message =
            "JIT is open for \(target). Attach with \(mode.engineMode.title); the mode is "
            + "resolved against this device before anything is attempted."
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
            phrases: ["Renew my apps in \(.applicationName)"],
            shortTitle: "Renew apps",
            systemImageName: "arrow.clockwise")
        AppShortcut(
            intent: CheckConnectionIntent(),
            phrases: ["Check my device connection in \(.applicationName)"],
            shortTitle: "Check connection",
            systemImageName: "cable.connector")
    }
}
