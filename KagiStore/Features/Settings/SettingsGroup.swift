// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

enum SettingsGroup: String, CaseIterable, Identifiable {
    case engines
    case signing
    case network
    case installation
    case automation
    case appearance
    case privacy
    case diagnostics

    var id: String { rawValue }

    var title: String {
        switch self {
        case .engines: "Core Engines & Modes"
        case .signing: "Signing & Accounts"
        case .network: "Network & Dynamic DNS"
        case .installation: "Installation, Tunnel & Transfer"
        case .automation: "Automation & Updates"
        case .appearance: "Appearance & Navigation"
        case .privacy: "Privacy, Security & Storage"
        case .diagnostics: "Diagnostics, Shortcuts & About"
        }
    }

    var subtitle: String {
        switch self {
        case .engines: "Signing, tweak runtime, and installation methods"
        case .signing: "Identity defaults, entitlements, and certificate health"
        case .network: "Dynamic DNS, DoH URL, and bootstrap IPs"
        case .installation: "Local CA, device handoff, and LAN transfer"
        case .automation: "Renewal schedules, release channels, and queues"
        case .appearance: "Themes, alternate icons, and launch destination"
        case .privacy: "Keychain boundaries, DNS privacy, cleanup, and backups"
        case .diagnostics: "Logs, Shortcuts, developer tools, and licenses"
        }
    }

    var symbol: String {
        switch self {
        case .engines: "cpu.fill"
        case .signing: "signature"
        case .network: "network"
        case .installation: "point.3.connected.trianglepath.dotted"
        case .automation: "clock.arrow.circlepath"
        case .appearance: "paintpalette.fill"
        case .privacy: "hand.raised.fill"
        case .diagnostics: "stethoscope"
        }
    }

    var tint: Color {
        switch self {
        case .engines: .blue
        case .signing: .purple
        case .network: .cyan
        case .installation: .teal
        case .automation: .orange
        case .appearance: .pink
        case .privacy: .green
        case .diagnostics: .indigo
        }
    }

    var searchTerms: String {
        switch self {
        case .engines:
            "signing transport engine certificate apple id anisette tunnel local ca fallback container "
                + "auto standard native offline local direct ota external manifest"
        case .signing:
            "p12 team quota app id apple id ppq entitlement profile defaults app groups push domains extension ocsp "
                + "presets setup free paid account certificate"
        case .network: "network dynamic dns doh resolver bootstrap ips resolver test connection"
        case .installation: "root certificate manifest pairing altserver webdav lan port password"
        case .automation: "renewal background refresh stable beta rc nightly update download queue shortcuts"
        case .appearance:
            "theme accent color scheme alternate icon default launch home discover library certificates "
                + "tab navigation reorder visibility pin sidebar bottom-right floating action studio search settings"
        case .privacy:
            "keychain secure credential encrypted backup aes-gcm dns profile cleanup temporary files "
                + "app lock face id touch id authentication biometric"
        case .diagnostics: "live activities spotlight siri shortcuts keyboard logs developer onboarding gpl license"
        }
    }

    func matches(_ query: String) -> Bool {
        let terms = query.split(whereSeparator: { $0.isWhitespace })
        guard !terms.isEmpty else { return true }
        let searchableText = "\(title) \(subtitle) \(searchTerms)"
        return terms.allSatisfy { searchableText.localizedCaseInsensitiveContains(String($0)) }
    }

    private static let breadcrumbRules: [(terms: [String], destination: String)] = [
        (["dns", "doh", "resolver"], "Network › Dynamic DNS"),
        (["refresh", "renew"], "Automation › Auto-Refresh"),
        (["runtime", "ellekit", "substrate"], "Engines › Tweak Runtime"),
        (["install", "tunnel", "ota"], "Installation › Install Method"),
        (["quota", "app id", "apple id"], "Signing › Apple ID & Quotas"),
        (["certificate", "p12", "profile", "ocsp"], "Signing › Certificates & Profiles"),
        (
            ["theme", "accent", "icon", "navigation", "tab", "pin", "reorder", "visibility"],
            "Appearance › Theme & Navigation"
        ),
        (["backup", "keychain", "storage"], "Privacy › Security & Storage"),
        (["lock", "face id", "touch id"], "Privacy › App Lock"),
        (["shortcut", "keyboard", "logs"], "Diagnostics › Shortcuts & Logs")
    ]

    func breadcrumb(for query: String) -> String? {
        guard !query.isEmpty else { return nil }
        let normalized = query.localizedLowercase
        let match = Self.breadcrumbRules.first { rule in
            rule.terms.contains { normalized.contains($0) }
        }
        return match?.destination ?? "\(title) › Settings"
    }
}

struct SettingsGroupRow: View {
    let group: SettingsGroup
    var breadcrumb: String?

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(group.tint.opacity(0.16))
                .frame(width: 29, height: 29)
                .overlay {
                    Image(systemName: group.symbol)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(group.tint)
                }
            VStack(alignment: .leading, spacing: 3) {
                Text(group.title).font(.subheadline.weight(.semibold))
                Text(breadcrumb ?? group.subtitle).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }
}
