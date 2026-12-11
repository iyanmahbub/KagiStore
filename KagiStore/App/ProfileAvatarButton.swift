// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import SwiftData
import SwiftUI

/// App Store-style account affordance used by the primary tabs.
struct ProfileAvatarButton: View {
    let action: () -> Void
    var activeAccountID: UUID? = nil

    @Query(sort: \StoredAppleIDAccount.updatedAt, order: .reverse)
    private var accounts: [StoredAppleIDAccount]

    private var activeAccount: StoredAppleIDAccount? {
        accounts.first(where: { $0.id == activeAccountID }) ?? accounts.first
    }

    var body: some View {
        Button(action: action) {
            Group {
                if let activeAccount {
                    Text(monogram(for: activeAccount.appleIDEmail))
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundStyle(AppTheme.accent)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(AppTheme.accent.opacity(0.14))
                } else {
                    Image("LaunchMark")
                        .resizable()
                        .scaledToFill()
                        .accessibilityHidden(true)
                }
            }
            .frame(width: 36, height: 36)
            .clipShape(Circle())
            .overlay {
                Circle()
                    .strokeBorder(AppTheme.accent.opacity(0.85), lineWidth: 1.5)
            }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint("Opens Settings")
    }

    private var accessibilityLabel: String {
        guard let activeAccount else { return "Settings" }
        return "Settings, signed in as \(activeAccount.appleIDEmail)"
    }

    private func monogram(for email: String) -> String {
        let localPart = email.split(separator: "@", maxSplits: 1).first.map(String.init) ?? email
        let words = localPart.split { character in
            character == "." || character == "_" || character == "-" || character == " "
        }
        let initials = words.prefix(2).compactMap(\.first).map(String.init).joined()
        let value = initials.isEmpty ? String(localPart.prefix(1)) : initials
        return value.isEmpty ? "A" : value.uppercased()
    }
}
