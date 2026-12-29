//
//  Components.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// A titled section with optional trailing action.
struct SectionHeader: View {
    let title: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(LocalizedStringKey(title))
                .font(.title3.weight(.semibold))
            Spacer()
            if let actionTitle, let action {
                Button(action: action) {
                    Text(LocalizedStringKey(actionTitle))
                        .font(.subheadline)
                }
                .buttonStyle(.plain)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                .accessibilityLabel(LocalizedStringKey(actionTitle))
            }
        }
        // A consistent header rhythm across Today, Apps, Games and shared
        // editorial shelves, including headers without a trailing action.
        .frame(minHeight: 44, alignment: .center)
    }
}

/// Empty-state placeholder with an icon, title, and hint.
struct EmptyStateView: View {
    let icon: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(Theme.accent)
            Text(LocalizedStringKey(title))
                .font(.headline)
            Text(LocalizedStringKey(message))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
        .padding(.horizontal, 24)
    }
}

/// Primary call-to-action button.
struct PrimaryButton: View {
    let title: String
    var systemImage: String?
    var isEnabled: Bool = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                if let systemImage {
                    Image(systemName: systemImage)
                }
                Text(title)
                    .fontWeight(.semibold)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        }
        .buttonStyle(.borderedProminent)
        .tint(Theme.accent)
        .disabled(!isEnabled)
    }
}

/// A pill showing a status color plus label.
struct StatusPill: View {
    let text: String
    let color: Color

    var body: some View {
        Text(LocalizedStringKey(text))
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }
}

/// Expiry health pill derived from an optional date.
struct ExpiryPill: View {
    let expiry: Date?

    var body: some View {
        if let expiry {
            let health = ExpiryCalculator.health(for: expiry)
            switch health {
            case .valid:
                StatusPill(text: Theme.relativeExpiry(expiry), color: Theme.success)
            case .expiringSoon:
                StatusPill(text: Theme.relativeExpiry(expiry), color: Theme.warning)
            case .expired:
                StatusPill(text: "expired", color: Theme.danger)
            }
        } else {
            StatusPill(text: "no profile", color: .secondary)
        }
    }
}

/// Download or install progress bar with a stage caption.
struct StageProgressBar: View {
    let progress: InstallProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ProgressView(value: progress.fraction)
                .tint(Theme.accent)
            HStack {
                Text(progress.stage.displayName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if let detail = progress.detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
    }
}

/// Icon tile used by the Tools grid.
struct ToolTile: View {
    let icon: String
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(Theme.accent)
            Text(title)
                .font(.headline)
                .foregroundStyle(.primary)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()
    }
}
