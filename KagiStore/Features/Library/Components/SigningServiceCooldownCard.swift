// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

struct SigningServiceCooldownCard: View {
    let until: Date
    let canSwitchOffline: Bool
    let onSwitchOffline: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            let remaining = max(0, Int(until.timeIntervalSince(timeline.date).rounded(.up)))
            if remaining > 0 {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Apple ID requests paused", systemImage: "clock.badge.exclamationmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("Try again in \(remaining / 60):\(String(format: "%02d", remaining % 60)). Your current signing choices are saved.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if canSwitchOffline {
                        Button("Switch to imported certificate", systemImage: "key.horizontal", action: onSwitchOffline)
                            .font(.caption.weight(.semibold))
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.orange.opacity(0.45), lineWidth: 1))
            }
        }
    }
}
