// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import SwiftUI

struct AppleIDAccountRow: View {
    let account: StoredAppleIDAccount

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                ExpiryCountdownRing(expirationDate: account.expirationDate, size: 34)
                Label(account.appleIDEmail, systemImage: "person.crop.circle.badge.checkmark")
                    .font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 4)
                ExpiryStatusPill(expirationDate: account.expirationDate)
            }
            Text("\(account.teamName) · Team \(account.teamIdentifier)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            let weeklyLimit = max(0, account.maxWeeklyAppIDs)
            let remaining = max(0, weeklyLimit - account.registeredAppIDCount)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("\(remaining)/\(weeklyLimit) App IDs left")
                        .font(.caption2.weight(.semibold))
                    Spacer(minLength: 4)
                    Text("\(account.registeredAppIDCount) registered")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                ProgressView(value: Double(remaining), total: Double(max(weeklyLimit, 1)))
                    .tint(remaining == 0 ? .orange : AppTheme.accent)
            }
            HStack(spacing: 8) {
                Label(account.anisetteServerURL.host ?? "Anisette server", systemImage: "server.rack")
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("Team count is separate from the weekly creation cap.")
                    .multilineTextAlignment(.trailing)
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 5)
    }
}
