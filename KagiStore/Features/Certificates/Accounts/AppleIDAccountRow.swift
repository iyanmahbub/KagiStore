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
            HStack(spacing: 8) {
                Label("\(account.registeredAppIDCount) App IDs registered", systemImage: "square.stack.3d.up")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Text("\(max(0, account.maxWeeklyAppIDs)) new / week")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .foregroundStyle(AppTheme.accent)
                    .background(AppTheme.accent.opacity(0.13), in: Capsule())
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
