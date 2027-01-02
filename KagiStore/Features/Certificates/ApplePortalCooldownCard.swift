//
//  ApplePortalCooldownCard.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import KagiStoreKit
import SwiftUI

/// The live countdown shown while Apple's developer portal has asked for a pause.
///
/// A `503` is not an error the user can fix by tapping again — tapping again is
/// what keeps the endpoint busy — so the card says how long the pause has left,
/// counts down every second, and disappears on its own when it reaches zero.
struct ApplePortalCooldownCard: View {
    let until: Date

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            let remaining = max(0, Int(until.timeIntervalSince(timeline.date).rounded(.up)))
            if remaining > 0 {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Apple's portal is busy", systemImage: "clock.badge.exclamationmark")
                        .font(.subheadline.weight(.semibold))
                    Text(
                        "Try again in \(remaining / 60):\(String(format: "%02d", remaining % 60)). Nothing was lost — your Apple ID session and your choices are kept, and KagiStore will not send another request until the pause ends."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.45), lineWidth: 1)
                )
                .accessibilityIdentifier("certificates.portalCooldown")
            }
        }
    }
}
