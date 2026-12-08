// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

enum SettingsGroup: String, CaseIterable, Identifiable {
    case engines
    case signing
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
        case .installation: "Installation, Tunnel & Transfer"
        case .automation: "Automation & Updates"
        case .appearance: "Appearance & Navigation"
        case .privacy: "Privacy, Security & Storage"
        case .diagnostics: "Diagnostics, Shortcuts & About"
        }
    }

    var subtitle: String {
        switch self {
        case .engines: "Certificate and Apple ID signing with Anisette v3"
        case .signing: "Identity defaults, entitlements, and certificate health"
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
        case .installation: .teal
        case .automation: .orange
        case .appearance: .pink
        case .privacy: .green
        case .diagnostics: .indigo
        }
    }

    var searchTerms: String {
        switch self {
        case .engines: "zsign signing transport engine certificate apple id anisette tunnel local ca fallback container"
        case .signing: "p12 team quota app id ppq entitlement profile defaults app groups push domains extension ocsp"
        case .installation: "root certificate manifest pairing altserver webdav lan port password"
        case .automation: "renewal background refresh stable beta rc nightly update download queue shortcuts"
        case .appearance: "theme accent color scheme alternate icon default launch home discover library certificates"
        case .privacy: "keychain secure credential encrypted backup aes-gcm dns profile cleanup temporary files"
        case .diagnostics: "live activities spotlight siri shortcuts keyboard logs developer onboarding gpl license"
        }
    }

    func matches(_ query: String) -> Bool {
        title.localizedCaseInsensitiveContains(query) || searchTerms.localizedCaseInsensitiveContains(query)
    }
}

struct SettingsGroupRow: View {
    let group: SettingsGroup

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(group.tint.opacity(0.16))
                .frame(width: 40, height: 40)
                .overlay {
                    Image(systemName: group.symbol)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(group.tint)
                }
            VStack(alignment: .leading, spacing: 3) {
                Text(group.title).font(.subheadline.weight(.semibold))
                Text(group.subtitle).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }
}
