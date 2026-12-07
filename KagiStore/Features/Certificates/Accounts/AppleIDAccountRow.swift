// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreDomain
import LocalAuthentication
import Signing
import Storage
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct AppleIDAccountRow: View {
    let account: StoredAppleIDAccount

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(account.appleIDEmail, systemImage: "person.crop.circle.badge.checkmark")
                    .font(.headline)
                Spacer()
                Text("7-Day Dev")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.blue.opacity(0.14), in: Capsule())
                    .foregroundStyle(.blue)
            }
            HStack(spacing: 12) {
                Text("Team: \(account.teamIdentifier)")
                Text("Renews \(account.expirationDate, style: .relative)")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            HStack(spacing: 6) {
                Text("\(account.registeredAppIDCount) App IDs listed · \(account.maxWeeklyAppIDs) new App IDs per week")
                Text("·")
                Text(account.anisetteServerURL.host ?? "Custom Anisette server")
                    .lineLimit(1)
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
    }
}
