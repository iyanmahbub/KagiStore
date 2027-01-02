//
//  StoreEditorialEmptyState.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI

/// The first screen a new install shows: an editorial card with the three ways
/// to start, instead of a grey sentence pointing at a menu.
///
/// A source feed, the guided setup, and a package from Files are the only three
/// beginning states this app has, so an empty tab offers all three and states
/// which one it is for. The card is coloured from the active accent, which
/// keeps it distinct in each visual theme without a fixed palette.
struct StoreEditorialEmptyState: View {
    /// One thing the card offers.
    struct Action: Identifiable {
        let id: String
        let title: String
        let systemImage: String
        var isProminent = false
        let handler: () -> Void
    }

    let eyebrow: String
    let title: String
    let message: String
    let systemImage: String
    let actions: [Action]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 48, height: 48)
                    .background(
                        .white.opacity(0.18),
                        in: RoundedRectangle(
                            cornerRadius: Theme.Radius.compactCard, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(LocalizedStringKey(eyebrow))
                        .font(.caption.weight(.semibold))
                        .textCase(.uppercase)
                        .foregroundStyle(.white.opacity(0.75))
                    Text(LocalizedStringKey(title))
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.white)
                }
            }
            Text(LocalizedStringKey(message))
                .font(.callout)
                .foregroundStyle(.white.opacity(0.88))
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 8) {
                ForEach(actions) { action in
                    Button(action: action.handler) {
                        Label(LocalizedStringKey(action.title), systemImage: action.systemImage)
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(
                                action.isProminent ? Color.white : Color.white.opacity(0.16),
                                in: Capsule()
                            )
                            .foregroundStyle(action.isProminent ? Theme.accent : Color.white)
                    }
                    .buttonStyle(.plain)
                    // Keep the capsule appearance while ensuring every action
                    // meets the 44-point touch target used elsewhere in Store.
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                    .accessibilityLabel(LocalizedStringKey(action.title))
                    .accessibilityIdentifier("empty.action.\(action.id)")
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: Theme.Radius.cardWide, style: .continuous)
                .fill(Theme.appStoreGradient)
                .overlay {
                    RoundedRectangle(cornerRadius: Theme.Radius.cardWide, style: .continuous)
                        .fill(Theme.websiteGlow)
                }
        }
        .padding(.vertical, 8)
    }
}
