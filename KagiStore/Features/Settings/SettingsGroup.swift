// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

public enum SettingsGroup: String, CaseIterable, Identifiable, Hashable, Sendable {
    case coreConnectivity
    case generalAppearance
    case notificationsAutomation
    case privacySecurity
    case storageBackupsAbout

    public var id: String { rawValue }

    var title: String {
        switch self {
        case .coreConnectivity: "Core & Connectivity"
        case .generalAppearance: "General & Appearance"
        case .notificationsAutomation: "Notifications & Automation"
        case .privacySecurity: "Privacy & Security"
        case .storageBackupsAbout: "Storage, Backups & About"
        }
    }

    var subtitle: String {
        switch self {
        case .coreConnectivity: "Signing, installation routes, identity, and network services"
        case .generalAppearance: "Launch behavior, navigation, appearance, and app tools"
        case .notificationsAutomation: "Background refresh, download activity, and feedback"
        case .privacySecurity: "App lock, credential boundaries, and secure cleanup"
        case .storageBackupsAbout: "Storage, encrypted backups, diagnostics, and release details"
        }
    }

    var symbol: String {
        switch self {
        case .coreConnectivity: "cpu.fill"
        case .generalAppearance: "slider.horizontal.3"
        case .notificationsAutomation: "bell.badge.fill"
        case .privacySecurity: "hand.raised.fill"
        case .storageBackupsAbout: "externaldrive.fill"
        }
    }

    /// The two-color tile follows the native Settings palette while keeping each group distinct.
    var iconColors: [Color] {
        switch self {
        case .coreConnectivity: [.blue, .cyan]
        case .generalAppearance: [.purple, .pink]
        case .notificationsAutomation: [.orange, .red]
        case .privacySecurity: [.green, .teal]
        case .storageBackupsAbout: [.indigo, .blue]
        }
    }

    func matches(_ query: String) -> Bool {
        SettingsSearchIndex.search(query, group: self).isEmpty == false
    }
}

struct SettingsGroupRow: View {
    let group: SettingsGroup
    var breadcrumb: String?

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: group.symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(LinearGradient(
                            colors: group.iconColors,
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ))
                }
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(group.title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(breadcrumb ?? group.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
    }
}
