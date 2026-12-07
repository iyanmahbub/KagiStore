// Copyright (c) KagiStore. All rights reserved.

import AppIntents
import Foundation
import KagiStoreDomain

/// Actions shared by Siri Shortcuts and URL-scheme dispatch.
enum KagiAppIntentAction: Sendable {
    case refreshAllApps
    case installIPA(URL)
    case enableJIT(String)
    case checkCertificateHealth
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
    public static var title: LocalizedStringResource = "Refresh All Apps"
    public static var description =
        IntentDescription("Re-sign eligible apps from local archives and check certificate health.")
    public static var openAppWhenRun = true

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = try await KagiAppIntentActionRegistry.shared.perform(.refreshAllApps)
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

@available(iOS 17.0, *)
public struct InstallIPAFromURLIntent: AppIntent {
    public static var title: LocalizedStringResource = "Import IPA from URL"
    public static var description =
        IntentDescription("Download an IPA from a secure URL into the KagiStore import library.")
    public static var openAppWhenRun = true

    @Parameter(title: "IPA URL")
    public var ipaURL: URL

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = try await KagiAppIntentActionRegistry.shared.perform(.installIPA(ipaURL))
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

@available(iOS 17.0, *)
public struct EnableJITIntent: AppIntent {
    public static var title: LocalizedStringResource = "Enable JIT"
    public static var description =
        IntentDescription("Request just-in-time debugging for an installed app over a paired device tunnel.")
    public static var openAppWhenRun = true

    @Parameter(title: "Bundle Identifier")
    public var bundleIdentifier: String

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = try await KagiAppIntentActionRegistry.shared.perform(.enableJIT(bundleIdentifier))
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

@available(iOS 17.0, *)
public struct CheckCertificateHealthIntent: AppIntent {
    public static var title: LocalizedStringResource = "Check Certificate Health"
    public static var description = IntentDescription("Check certificate expiry and revocation status.")
    public static var openAppWhenRun = true

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = try await KagiAppIntentActionRegistry.shared.perform(.checkCertificateHealth)
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

@available(iOS 17.0, *)
public struct ImportPairingFileIntent: AppIntent {
    public static var title: LocalizedStringResource = "Import Pairing File"
    public static var description = IntentDescription("Import a Lockdown or Remote Pairing file from Files.")
    public static var openAppWhenRun = true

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
    public static var appShortcuts: [AppShortcut] {
        [
            AppShortcut(
                intent: RefreshAllAppsIntent(),
                phrases: ["Refresh all apps in \(.applicationName)"],
                shortTitle: "Refresh Apps",
                systemImageName: "arrow.clockwise"
            ),
            AppShortcut(
                intent: InstallIPAFromURLIntent(),
                phrases: ["Import an IPA with \(.applicationName)"],
                shortTitle: "Import IPA",
                systemImageName: "square.and.arrow.down"
            ),
            AppShortcut(
                intent: EnableJITIntent(),
                phrases: ["Enable JIT with \(.applicationName)"],
                shortTitle: "Enable JIT",
                systemImageName: "bolt.fill"
            ),
            AppShortcut(
                intent: CheckCertificateHealthIntent(),
                phrases: ["Check certificates in \(.applicationName)"],
                shortTitle: "Certificate Health",
                systemImageName: "checkmark.seal"
            ),
            AppShortcut(
                intent: ImportPairingFileIntent(),
                phrases: ["Import a pairing file with \(.applicationName)"],
                shortTitle: "Import Pairing File",
                systemImageName: "person.badge.key"
            )
        ]
    }
}
