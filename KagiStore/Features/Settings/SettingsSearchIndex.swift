// Copyright (c) KagiStore. All rights reserved.

import Foundation
import SwiftUI

/// Searchable, first-party descriptions for settings that have a real control or destination.
public struct SettingsSearchEntry: Identifiable, Hashable, Sendable {
    public let id: String
    let title: String
    let detail: String
    let group: SettingsGroup
    let anchor: String
    let symbol: String
    let keywords: String

    var searchableText: String {
        "\(title) \(detail) \(group.title) \(keywords)"
    }
}

private enum CoreSettingsSearchCatalog {
    static let entries: [SettingsSearchEntry] = [
        SettingsSearchEntry(
            id: "core.signing-engine",
            title: "Signing engine and fallback",
            detail: "Choose Auto, Core, Native, or Standard and control identity fallback.",
            group: .signingProtection,
            anchor: "core.signing-engine",
            symbol: "signature",
            keywords: "signing certificate Apple ID identity native standard fallback engine"
        ),
        SettingsSearchEntry(
            id: "core.tweak-runtime",
            title: "Tweak runtime",
            detail: "Review automatic runtime detection and supported injection formats.",
            group: .signingProtection,
            anchor: "core.tweak-runtime",
            symbol: "puzzlepiece.extension.fill",
            keywords: "tweak injection ElleKit Substrate runtime"
        ),
        SettingsSearchEntry(
            id: "core.signing-identity",
            title: "Signing identity defaults",
            detail: "Choose default certificate and Apple ID, team, device name, and entitlement policy.",
            group: .signingProtection,
            anchor: "core.signing-identity",
            symbol: "person.badge.key",
            keywords: "p12 team App ID account Apple ID identity profiles"
        ),
        SettingsSearchEntry(
            id: "core.signing-default-modifiers",
            title: "Default signing modifiers",
            detail: "Set Bundle ID rules, Files sharing, Liquid Glass compatibility, Watch stripping, "
                + "and localization trimming.",
            group: .signingProtection,
            anchor: "core.signing-default-modifiers",
            symbol: "slider.horizontal.3",
            keywords: "bundle identifier prefix suffix UIFileSharingEnabled Glass Watch companion lproj tweak flags"
        ),
        SettingsSearchEntry(
            id: "core.signing-policies",
            title: "OCSP checks and signing retries",
            detail: "Set certificate revocation-check cadence and retry transient Apple ID network failures.",
            group: .signingProtection,
            anchor: "core.signing-policies",
            symbol: "checkmark.shield",
            keywords: "OCSP revocation frequency certificate daily weekly retries Apple ID network timeout transient"
        ),
        SettingsSearchEntry(
            id: "core.anisette",
            title: "Anisette server",
            detail: "Select Automatic, a preset, or a custom HTTPS server; verify and save it.",
            group: .connectivityServer,
            anchor: "core.anisette",
            symbol: "server.rack",
            keywords: "anisette v3 verify save preset custom URL timeout machine headers"
        ),
        SettingsSearchEntry(
            id: "core.connectivity",
            title: "DNS privacy and OCSP routing",
            detail: "Configure a DoH resolver, bootstrap addresses, and removable OCSP routing.",
            group: .connectivityServer,
            anchor: "connectivity.dns",
            symbol: "network.badge.shield.half.filled",
            keywords: "DNS HTTPS DoH anti revoke revocation resolver Apple OCSP CRL bootstrap"
        ),
        SettingsSearchEntry(
            id: "core.installation-route",
            title: "Installation route",
            detail: "Choose Automatic, Local Server, Remote OTA, Pairing Tunnel, or Virtual Container.",
            group: .connectivityServer,
            anchor: "installation.route",
            symbol: "arrow.down.app",
            keywords: "install local HTTPS server OTA manifest pairing tunnel container automatic readiness route"
        ),
        SettingsSearchEntry(
            id: "core.installation-trust",
            title: "Installer trust and manifest",
            detail: "Open local TLS trust, certificate, and external manifest controls.",
            group: .connectivityServer,
            anchor: "installation.trust",
            symbol: "lock.shield",
            keywords: "TLS trust certificate manifest HTTPS local server handoff delay external URL"
        ),
        SettingsSearchEntry(
            id: "core.pairing-jit",
            title: "Pairing records and JIT",
            detail: "Manage device pairing records, tunnel installation, and JIT sessions.",
            group: .connectivityServer,
            anchor: "installation.workflows",
            symbol: "point.3.connected.trianglepath.dotted",
            keywords: "pairing record reconnect JIT debug device tunnel"
        ),
        SettingsSearchEntry(
            id: "core.containers",
            title: "Virtual containers",
            detail: "Manage isolated app-container profiles, launch mode, and app data.",
            group: .connectivityServer,
            anchor: "installation.workflows",
            symbol: "shippingbox",
            keywords: "sandbox virtual app container profile keychain launch mode"
        )
    ]
}

private enum GeneralSettingsSearchCatalog {
    static let entries: [SettingsSearchEntry] = [
        SettingsSearchEntry(
            id: "general.appearance",
            title: "Theme and app icon",
            detail: "Choose an accent, color scheme, and matching Home Screen icon.",
            group: .appearancePrivacyStorage,
            anchor: "general.appearance",
            symbol: "paintpalette.fill",
            keywords: "appearance theme tint color dark light icon glass material accent preset alternate"
        ),
        SettingsSearchEntry(
            id: "general.language",
            title: "Language, locale, and accessibility",
            detail: "Choose a locale, Arabic right-to-left direction, Liquid Glass intensity, and reduced motion.",
            group: .appearancePrivacyStorage,
            anchor: "general.appearance",
            symbol: "character.bubble",
            keywords: "language locale Arabic RTL right-to-left Spanish French German Japanese Korean Hindi "
                + "Portuguese Turkish Russian Chinese motion reduce accessibility glass intensity"
        ),
        SettingsSearchEntry(
            id: "general.tabs",
            title: "Tabs, visibility, and order",
            detail: "Today, Games, Apps, Signer, and Search stay in a fixed five-tab order; optional utility "
                + "destinations can be configured for supported fallback navigation.",
            group: .appearancePrivacyStorage,
            anchor: "general.tabs",
            symbol: "rectangle.3.group",
            keywords: "navigation tabs tab bar drag reorder visibility launch destination default pin"
        ),
        SettingsSearchEntry(
            id: "general.launch",
            title: "Launch destination",
            detail: "Choose one of the five storefront tabs to open when KagiStore launches.",
            group: .appearancePrivacyStorage,
            anchor: "general.navigation",
            symbol: "house",
            keywords: "startup launch home discover library certificates search studio updates"
        ),
        SettingsSearchEntry(
            id: "general.clipboard",
            title: "Clipboard import suggestions",
            detail: "Enable or disable typed URL and pairing suggestions from the pasteboard.",
            group: .general,
            anchor: "general.import",
            symbol: "doc.on.clipboard",
            keywords: "clipboard paste import IPA repository pairing"
        ),
        SettingsSearchEntry(
            id: "general.library-layout",
            title: "Library file layout",
            detail: "Keep the Library file browser in list or grid layout.",
            group: .general,
            anchor: "general.library",
            symbol: "square.grid.2x2",
            keywords: "library files density grid list layout"
        ),
        SettingsSearchEntry(
            id: "general.shortcuts",
            title: "Siri and Shortcuts",
            detail: "Browse supported app intents and shortcut actions.",
            group: .general,
            anchor: "general.shortcuts",
            symbol: "sparkles",
            keywords: "Siri Shortcuts automation keyboard"
        ),
        SettingsSearchEntry(
            id: "general.tools",
            title: "Tools and destinations",
            detail: "Open Studio, Games and JIT, Files, Updates, and Sources.",
            group: .general,
            anchor: "general.tools",
            symbol: "wrench.and.screwdriver",
            keywords: "developer tweak vault injection clone compatibility tools files sources"
        )
    ]
}

private enum AutomationSettingsSearchCatalog {
    static let entries: [SettingsSearchEntry] = [
        SettingsSearchEntry(
            id: "automation.background",
            title: "Background app refresh",
            detail: "Set the renewal window and request interval for eligible signed apps.",
            group: .signingProtection,
            anchor: "automation.background",
            symbol: "clock.arrow.circlepath",
            keywords: "automatic signing renewal refresh schedule background expiration"
        ),
        SettingsSearchEntry(
            id: "automation.signing-rules",
            title: "Signing rules",
            detail: "Auto Sign, install or delete after signing, and retain the newest signed archives safely.",
            group: .signingProtection,
            anchor: "automation.signing-rules",
            symbol: "signature",
            keywords: "auto sign install after signing delete cleanup archive ipa retention keep latest superseded automatic rules"
        ),
        SettingsSearchEntry(
            id: "automation.queues",
            title: "Updates and download queues",
            detail: "Open installed-app update policies and the managed download queue.",
            group: .sourcesNetworkAutomation,
            anchor: "automation.queues",
            symbol: "arrow.down.circle",
            keywords: "updates downloads queue retry prerelease source catalog"
        ),
        SettingsSearchEntry(
            id: "notifications.feedback",
            title: "Live Activities and haptics",
            detail: "Control download Live Activities and separate navigation, button, completion, and error haptics.",
            group: .sourcesNetworkAutomation,
            anchor: "notifications.feedback",
            symbol: "bell.badge",
            keywords: "notifications live activities haptic feedback sound"
        )
    ]
}

private enum PrivacySettingsSearchCatalog {
    static let entries: [SettingsSearchEntry] = [
        SettingsSearchEntry(
            id: "privacy.app-lock",
            title: "App Lock and timeout",
            detail: "Require device authentication and choose when the lock is applied.",
            group: .appearancePrivacyStorage,
            anchor: "security.app-lock",
            symbol: "faceid",
            keywords: "Face ID Touch ID passcode lock authentication biometric timeout"
        ),
        SettingsSearchEntry(
            id: "privacy.blur",
            title: "Sensitive-content blur",
            detail: "Blur the app surface while it is inactive.",
            group: .appearancePrivacyStorage,
            anchor: "security.app-lock",
            symbol: "eye.slash",
            keywords: "privacy blur background inactive app switcher"
        ),
        SettingsSearchEntry(
            id: "privacy.credentials",
            title: "Credential and keychain boundary",
            detail: "Review where identities and encrypted vault backups are stored.",
            group: .appearancePrivacyStorage,
            anchor: "security.credentials",
            symbol: "key.horizontal",
            keywords: "privacy secrets keychain credentials passphrase AES-GCM"
        )
    ]
}

private enum StorageSettingsSearchCatalog {
    static let entries: [SettingsSearchEntry] = [
        SettingsSearchEntry(
            id: "storage.breakdown",
            title: "Storage breakdown",
            detail: "Measure cache, imported and signed archives, tweak vault, and containers.",
            group: .appearancePrivacyStorage,
            anchor: "storage.breakdown",
            symbol: "internaldrive",
            keywords: "storage quota size bytes cache archive IPA container vault"
        ),
        SettingsSearchEntry(
            id: "storage.cleanup",
            title: "Cache and temporary-file cleanup",
            detail: "Clear the disposable cache or age out owned temporary workspace files.",
            group: .appearancePrivacyStorage,
            anchor: "storage.cleanup",
            symbol: "trash",
            keywords: "cleanup retention temporary workspace scratch cache"
        ),
        SettingsSearchEntry(
            id: "backup.vault",
            title: "Encrypted vault backup",
            detail: "Create or restore a passphrase-protected .kgbackup file.",
            group: .appearancePrivacyStorage,
            anchor: "backup.vault",
            symbol: "lock.doc",
            keywords: "backup restore export import encrypted passphrase"
        ),
        SettingsSearchEntry(
            id: "diagnostics.spotlight",
            title: "Spotlight indexing",
            detail: "Control metadata-only indexing for Library apps.",
            group: .sourcesNetworkAutomation,
            anchor: "diagnostics.spotlight",
            symbol: "magnifyingglass",
            keywords: "Spotlight search index Library metadata"
        ),
        SettingsSearchEntry(
            id: "diagnostics.ledger",
            title: "Activity ledger retention",
            detail: "Set the maximum number of fixed event labels kept in memory.",
            group: .sourcesNetworkAutomation,
            anchor: "diagnostics.ledger",
            symbol: "waveform.path.ecg",
            keywords: "logs history diagnostic retention memory capacity events"
        ),
        SettingsSearchEntry(
            id: "about.updates",
            title: "KagiStore updates",
            detail: "Check a release channel and verify the published package checksum.",
            group: .general,
            anchor: "about.updates",
            symbol: "arrow.triangle.2.circlepath",
            keywords: "version stable beta RC nightly prerelease update SHA-256"
        ),
        SettingsSearchEntry(
            id: "diagnostics.export",
            title: "Privacy-safe diagnostic export",
            detail: "View or share fixed activity labels and timestamps as text or Markdown.",
            group: .sourcesNetworkAutomation,
            anchor: "diagnostics.export",
            symbol: "square.and.arrow.up",
            keywords: "diagnostic report privacy text markdown export share clear"
        ),
        SettingsSearchEntry(
            id: "about.reset",
            title: "Reset app preferences",
            detail: "Restore settings defaults without deleting accounts, certificates, Library data, or backups.",
            group: .general,
            anchor: "about.reset",
            symbol: "arrow.counterclockwise",
            keywords: "reset preferences defaults factory restore settings"
        ),
        SettingsSearchEntry(
            id: "about.details",
            title: "About and support",
            detail: "Review build information, acknowledgements, and contact links.",
            group: .general,
            anchor: "about.details",
            symbol: "info.circle",
            keywords: "repository feedback support licenses acknowledgements"
        )
    ]
}

public enum SettingsSearchIndex {
    private static let entries: [SettingsSearchEntry] = [
        CoreSettingsSearchCatalog.entries,
        GeneralSettingsSearchCatalog.entries,
        AutomationSettingsSearchCatalog.entries,
        PrivacySettingsSearchCatalog.entries,
        StorageSettingsSearchCatalog.entries
    ].flatMap { $0 }

    public static func search(_ query: String, group: SettingsGroup? = nil) -> [SettingsSearchEntry] {
        let tokens = Self.normalize(query).split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !tokens.isEmpty else {
            return entries.filter { group == nil || $0.group == group }
        }
        return entries.filter { entry in
            guard group == nil || entry.group == group else { return false }
            let searchableText = Self.normalize(entry.searchableText)
            return tokens.allSatisfy { token in
                Self.aliases(for: token).contains { searchableText.contains($0) }
            }
        }
    }

    private static func normalize(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    private static func aliases(for token: String) -> [String] {
        let aliases: [String: [String]] = [
            "appleid": ["apple id", "account"],
            "wifi": ["wi-fi", "network"],
            "2fa": ["two-factor", "authentication"],
            "mfa": ["multi-factor", "authentication"],
            "logs": ["diagnostics", "activity"],
            "backup": ["export", "restore"],
            "restore": ["import", "backup"],
            "theme": ["appearance", "color"],
            "jit": ["just-in-time", "pairing"],
            "ocsp": ["certificate", "revocation"],
            "idfa": ["identifier", "app"]
        ]
        return [token] + (aliases[token] ?? [])
    }

}
