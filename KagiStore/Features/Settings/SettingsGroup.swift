// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

public enum SettingsGroup: String, CaseIterable, Identifiable, Hashable, Sendable {
    case general
    case signingProtection
    case connectivityServer
    case sourcesNetworkAutomation
    case appearancePrivacyStorage

    public var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .signingProtection: "Signing & Protection"
        case .connectivityServer: "Connectivity & Server"
        case .sourcesNetworkAutomation: "Sources, Network & Automation"
        case .appearancePrivacyStorage: "Appearance, Privacy & Storage"
        }
    }

    var subtitle: String {
        switch self {
        case .general: "App details, updates, and core preferences"
        case .signingProtection: "Signing identities, protection, and automation"
        case .connectivityServer: "Anisette, pairing, installation, and network services"
        case .sourcesNetworkAutomation: "Downloads, source workflows, and diagnostics"
        case .appearancePrivacyStorage: "Personalization, privacy, backups, and storage"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .signingProtection: "checkmark.shield.fill"
        case .connectivityServer: "network"
        case .sourcesNetworkAutomation: "arrow.triangle.2.circlepath"
        case .appearancePrivacyStorage: "paintpalette.fill"
        }
    }

    var iconColors: [Color] {
        switch self {
        case .general: [.blue, .cyan]
        case .signingProtection: [.green, .teal]
        case .connectivityServer: [.indigo, .blue]
        case .sourcesNetworkAutomation: [.orange, .red]
        case .appearancePrivacyStorage: [.purple, .pink]
        }
    }

    func matches(_ query: String) -> Bool {
        SettingsSearchIndex.search(query, group: self).isEmpty == false
    }
}
