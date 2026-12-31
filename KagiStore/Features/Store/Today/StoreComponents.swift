//
//  StoreComponents.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import UIKit
import KagiStoreKit

/// One app row in the Store list: icon, name, developer, version.
struct StoreAppRow: View {
    let entry: SourceCatalog.Entry

    var body: some View {
        HStack(spacing: Theme.Spacing.medium) {
            AppIconView(url: entry.app.iconURL, size: 52)

            VStack(alignment: .leading, spacing: Theme.Spacing.xSmall) {
                HStack(spacing: Theme.Spacing.xSmall) {
                    Text(entry.app.name)
                        .font(.headline)
                        .lineLimit(1)
                    if entry.app.featured == true {
                        Image(systemName: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(Theme.warning)
                            .accessibilityLabel("Featured")
                    }
                }
                if let subtitle = entry.app.subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if let developer = entry.app.developerName {
                    Text(developer)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    if let version = entry.newestVersion {
                        Text(version.versionString)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    if let badge = entry.verificationBadge {
                        StatusPill(
                            text: badge,
                            color: Theme.warning
                        )
                        .accessibilityLabel(
                            "The newest version publishes no SHA-256, so it will not be "
                                + "downloaded")
                    }
                    if entry.sources.count > 1 {
                        StatusPill(
                            text: "\(entry.sources.count) sources",
                            color: Theme.accentSoft)
                    }
                }
            }

            Spacer()

            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(Theme.Spacing.storeRow)
        .background(
            Theme.cardBackground,
            in: RoundedRectangle(
                cornerRadius: Theme.Radius.compactCard,
                style: .continuous))
    }
}

/// One category filter chip in a store browse surface.
struct CategoryChip: View {
    let title: String
    let isSelected: Bool
    var identifier: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(LocalizedStringKey(title))
                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                .padding(.horizontal, Theme.Spacing.medium)
                .padding(.vertical, Theme.Spacing.small)
                .background(
                    isSelected ? Theme.accent : Theme.cardBackground,
                    in: Capsule()
                )
                .foregroundStyle(isSelected ? .white : .primary)
        }
        .buttonStyle(ThemePressButtonStyle())
        // Preserve the compact capsule visually while giving touch and pointer
        // users a platform-sized target and exposing the active filter state.
        .frame(minHeight: Theme.Control.minimumHitTarget)
        .contentShape(Rectangle())
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(identifier ?? "store.category.\(title)")
    }
}
