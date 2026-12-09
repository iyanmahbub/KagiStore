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
            "zsign signing transport engine certificate apple id anisette tunnel local ca fallback container "
                + "auto standard fast native offline local direct ota external manifest"
        case .signing:
            "p12 team quota app id apple id ppq entitlement profile defaults app groups push domains extension ocsp "
                + "presets setup free paid account certificate"
        case .network: "network dynamic dns doh resolver bootstrap ips resolver test connection"
        case .installation: "root certificate manifest pairing altserver webdav lan port password"
        case .automation: "renewal background refresh stable beta rc nightly update download queue shortcuts"
        case .appearance:
            "theme accent color scheme alternate icon default launch home discover library certificates "
                + "tab navigation bottom-right floating action studio search settings"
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

    func breadcrumb(for query: String) -> String? {
        guard !query.isEmpty else { return nil }
        let normalized = query.localizedLowercase
        if normalized.contains("dns") || normalized.contains("doh") || normalized.contains("resolver") {
            return "Network › Dynamic DNS"
        }
        if normalized.contains("refresh") || normalized.contains("renew") {
            return "Automation › Auto-Refresh"
        }
        if normalized.contains("runtime") || normalized.contains("ellekit") || normalized.contains("substrate") {
            return "Engines › Tweak Runtime"
        }
        if normalized.contains("install") || normalized.contains("tunnel") || normalized.contains("ota") {
            return "Installation › Install Method"
        }
        if normalized.contains("lock") || normalized.contains("face id") || normalized.contains("touch id") {
            return "Privacy › App Lock"
        }
        return "\(title) › Settings"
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
