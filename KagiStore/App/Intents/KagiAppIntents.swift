// Copyright (c) KagiStore. All rights reserved.

import AppIntents
import Foundation
import KagiFoundation
import Signing

/// Actions shared by Siri Shortcuts and URL-scheme dispatch.
enum KagiAppIntentAction: Sendable {
    case refreshAllApps
    case refreshSpecificApp(String)
    case launchAppWithJIT(String)
    case checkLoopbackStatus
    case getPairingStatus
    case openJITHandoff(String)
    case getSideloadedApps
    case startGPXRouteSimulation(URL)
    case stopGPXRouteSimulation
    case checkRepositoryUpdates
    case renewExpiringProfiles
    case installIPA(URL)
    case enableJIT(String)
    case listCertificateHealth
    case importPairingFile(URL)
}

/// Main-actor app services register one handler for automation requests.
actor KagiAppIntentActionRegistry {
    static let shared = KagiAppIntentActionRegistry()
    typealias Handler = @Sendable (KagiAppIntentAction) async throws -> String

    private var handler: Handler?

    func register(handler: @escaping Handler) {
        self.handler = handler
    }

    func perform(_ action: KagiAppIntentAction) async throws -> String {
        guard let handler else {
            throw KagiError.unavailable("KagiStore automation is not ready yet.")
        }
        return try await handler(action)
    }
}

@available(iOS 17.0, *)
public struct RefreshAllAppsIntent: AppIntent {
    public static let title: LocalizedStringResource = "Refresh All Apps"
    public static let description =
        IntentDescription("Re-sign eligible apps from local archives and check certificate health.")
    public static let openAppWhenRun = true

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = try await KagiAppIntentActionRegistry.shared.perform(.refreshAllApps)
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

@available(iOS 17.0, *)
public struct RefreshSpecificAppIntent: AppIntent {
    public static let title: LocalizedStringResource = "Refresh Specific App"
    public static let description = IntentDescription("Re-sign one installed app using its saved local archive.")
    public static let openAppWhenRun = true

    @Parameter(title: "Bundle Identifier") public var bundleIdentifier: String

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = try await KagiAppIntentActionRegistry.shared.perform(.refreshSpecificApp(bundleIdentifier))
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

@available(iOS 17.0, *)
public struct IsLoopbackActiveIntent: AppIntent {
    public static let title: LocalizedStringResource = "Check Loopback Status"
    public static let description = IntentDescription("Report whether the local device tunnel is listening.")
    public static let openAppWhenRun = true

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = try await KagiAppIntentActionRegistry.shared.perform(.checkLoopbackStatus)
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

@available(iOS 17.0, *)
public struct GetPairingStatusIntent: AppIntent {
    public static let title: LocalizedStringResource = "Get Pairing Status"
    public static let description = IntentDescription("Check whether a valid trusted-device pairing record is saved.")
    public static let openAppWhenRun = true

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = try await KagiAppIntentActionRegistry.shared.perform(.getPairingStatus)
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

@available(iOS 17.0, *)
public struct OpenJITHandoffIntent: AppIntent {
    public static let title: LocalizedStringResource = "Open JIT Handoff"
    public static let description = IntentDescription("Enable JIT and open the selected app's local launch handoff.")
    public static let openAppWhenRun = true

    @Parameter(title: "Bundle Identifier") public var bundleIdentifier: String

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = try await KagiAppIntentActionRegistry.shared.perform(.openJITHandoff(bundleIdentifier))
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

@available(iOS 17.0, *)
public struct GetSideloadedAppsIntent: AppIntent {
    public static let title: LocalizedStringResource = "Get Sideloaded Apps"
    public static let description = IntentDescription("List signed Library apps with their profile days remaining.")
    public static let openAppWhenRun = true

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = try await KagiAppIntentActionRegistry.shared.perform(.getSideloadedApps)
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

@available(iOS 17.0, *)
public struct StartGPXRouteSimulationIntent: AppIntent {
    public static let title: LocalizedStringResource = "Start GPX Route Simulation"
    public static let description = IntentDescription("Play an imported GPX route in the in-app preview.")
    public static let openAppWhenRun = true

    @Parameter(title: "GPX Route File") public var routeURL: URL

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = try await KagiAppIntentActionRegistry.shared.perform(.startGPXRouteSimulation(routeURL))
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

@available(iOS 17.0, *)
public struct StopGPXRouteSimulationIntent: AppIntent {
    public static let title: LocalizedStringResource = "Stop GPX Route Simulation"
    public static let description = IntentDescription("Stop the active in-app GPX route preview.")
    public static let openAppWhenRun = true

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = try await KagiAppIntentActionRegistry.shared.perform(.stopGPXRouteSimulation)
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

@available(iOS 17.0, *)
public struct CheckRepositoryUpdatesIntent: AppIntent {
    public static let title: LocalizedStringResource = "Check Repository Updates"
    public static let description = IntentDescription("Refresh configured repositories and update the local catalog.")
    public static let openAppWhenRun = true

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = try await KagiAppIntentActionRegistry.shared.perform(.checkRepositoryUpdates)
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

@available(iOS 17.0, *)
public struct RenewExpiringProfilesIntent: AppIntent {
    public static let title: LocalizedStringResource = "Renew Expiring Profiles"
    public static let description = IntentDescription(
        "Re-sign eligible apps before their provisioning profiles expire."
    )
    public static let openAppWhenRun = true

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = try await KagiAppIntentActionRegistry.shared.perform(.renewExpiringProfiles)
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

@available(iOS 17.0, *)
public struct InstallIPAFromURLIntent: AppIntent {
    public static let title: LocalizedStringResource = "Import IPA from URL"
    public static let description =
        IntentDescription("Download an IPA from a secure URL into the KagiStore import library.")
    public static let openAppWhenRun = true

    @Parameter(title: "IPA URL")
    public var ipaURL: URL

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let validatedURL = try ShortcutActionCoordinator().validatedIPAURL(ipaURL)
        let message = try await KagiAppIntentActionRegistry.shared.perform(.installIPA(validatedURL))
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

@available(iOS 17.0, *)
public struct LaunchAppWithJITIntent: AppIntent {
    public static let title: LocalizedStringResource = "Launch App with JIT"
    public static let description =
        IntentDescription("Launch an installed app with just-in-time debugging over its paired device tunnel.")
    public static let openAppWhenRun = true

    @Parameter(title: "Bundle Identifier")
    public var bundleIdentifier: String

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = try await KagiAppIntentActionRegistry.shared.perform(.launchAppWithJIT(bundleIdentifier))
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

@available(iOS 17.0, *)
public struct ListCertificateHealthIntent: AppIntent {
    public static let title: LocalizedStringResource = "List Certificate Health"
    public static let description = IntentDescription("Refresh and list certificate expiry and revocation status.")
    public static let openAppWhenRun = true

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = try await KagiAppIntentActionRegistry.shared.perform(.listCertificateHealth)
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

@available(iOS 17.0, *)
public struct ImportPairingFileIntent: AppIntent {
    public static let title: LocalizedStringResource = "Import Pairing File"
    public static let description = IntentDescription("Import a Lockdown or Remote Pairing file from Files.")
    public static let openAppWhenRun = true

    @Parameter(title: "Pairing File URL")
    public var fileURL: URL

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = try await KagiAppIntentActionRegistry.shared.perform(.importPairingFile(fileURL))
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

@available(iOS 17.0, *)
public struct KagiAppIntents: AppShortcutsProvider {
    nonisolated(unsafe) public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RefreshAllAppsIntent(),
            phrases: [
                "Refresh all apps in \(.applicationName)",
                "How many apps renewed in \(.applicationName)"
            ],
            shortTitle: "Refresh Apps",
            systemImageName: "arrow.clockwise"
        )
        AppShortcut(
            intent: RefreshSpecificAppIntent(),
            phrases: ["Refresh a specific app in \(.applicationName)"],
            shortTitle: "Refresh One App",
            systemImageName: "arrow.clockwise.circle"
        )
        AppShortcut(
            intent: IsLoopbackActiveIntent(),
            phrases: [
                "Check loopback status in \(.applicationName)",
                "Is loopback active in \(.applicationName)"
            ],
            shortTitle: "Loopback Status",
            systemImageName: "point.3.connected.trianglepath.dotted"
        )
        AppShortcut(
            intent: GetPairingStatusIntent(),
            phrases: ["Get pairing status in \\(.applicationName)", "Is a device paired with \\(.applicationName)"],
            shortTitle: "Pairing Status",
            systemImageName: "person.badge.key"
        )
        AppShortcut(
            intent: OpenJITHandoffIntent(),
            phrases: ["Open JIT handoff in \\(.applicationName)"],
            shortTitle: "Open JIT Handoff",
            systemImageName: "bolt.badge.clock"
        )
        AppShortcut(
            intent: GetSideloadedAppsIntent(),
            phrases: [
                "List sideloaded apps in \(.applicationName)",
                "What apps are sideloaded in \(.applicationName)"
            ],
            shortTitle: "Sideloaded Apps",
            systemImageName: "square.grid.2x2"
        )
        AppShortcut(
            intent: CheckRepositoryUpdatesIntent(),
            phrases: ["Check repository updates in \(.applicationName)"],
            shortTitle: "Repository Updates",
            systemImageName: "arrow.clockwise"
        )
        AppShortcut(
            intent: RenewExpiringProfilesIntent(),
            phrases: ["Renew expiring profiles in \(.applicationName)"],
            shortTitle: "Renew Profiles",
            systemImageName: "arrow.clockwise.circle"
        )
        AppShortcut(
            intent: InstallIPAFromURLIntent(),
            phrases: [
                "Import an IPA with \(.applicationName)",
                "Install an IPA from a URL with \(.applicationName)"
            ],
            shortTitle: "Import IPA",
            systemImageName: "square.and.arrow.down"
        )
        AppShortcut(
            intent: LaunchAppWithJITIntent(),
            phrases: ["Launch an app with JIT in \(.applicationName)"],
            shortTitle: "Launch with JIT",
            systemImageName: "bolt.fill"
        )
        AppShortcut(
            intent: ListCertificateHealthIntent(),
            phrases: ["List certificate health in \(.applicationName)"],
            shortTitle: "Certificate Health",
            systemImageName: "checkmark.seal"
        )
        AppShortcut(
            intent: ImportPairingFileIntent(),
            phrases: ["Import a pairing file with \(.applicationName)"],
            shortTitle: "Import Pairing File",
            systemImageName: "person.badge.key"
        )
    }
}
