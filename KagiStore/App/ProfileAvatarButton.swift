// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import SwiftData
import SwiftUI

/// App Store-style account affordance used by the primary tabs.
struct ProfileAvatarButton: View {
    let action: () -> Void
    var activeAccountID: UUID?

    @Query(sort: \StoredAppleIDAccount.updatedAt, order: .reverse)
    private var accounts: [StoredAppleIDAccount]
    @Query(sort: \StoredCertificate.importedAt, order: .reverse)
    private var certificates: [StoredCertificate]
    @AppStorage("defaultSigningTeamID") private var defaultTeamID = ""
    @AppStorage("defaultCertificateID") private var defaultCertificateID = ""
    @AppStorage("privacyBlurWhenInactive") private var privacyMask = false

    private var activeAccount: StoredAppleIDAccount? {
        accounts.first(where: { $0.id == activeAccountID })
            ?? accounts.first(where: { matchesDefaultTeam($0.teamIdentifier) })
            ?? accounts.first
    }

    private var preferredCertificate: StoredCertificate? {
        if let id = UUID(uuidString: defaultCertificateID),
           let selected = certificates.first(where: { $0.id == id }) {
            return selected
        }
        return certificates.first(where: { matchesDefaultTeam($0.teamIdentifier ?? "") })
            ?? certificates.first
    }

    private enum HealthState {
        case healthy
        case needsCheck
        case unavailable
        case issue
    }

    private var healthState: HealthState {
        if let certificate = preferredCertificate {
            guard (certificate.expirationDate ?? .distantFuture) > .now else { return .issue }
            switch certificate.revocationStatus {
            case .revoked: return .issue
            case .valid: return .healthy
            case .unknown, .checkFailed: return .needsCheck
            }
        }
        if let activeAccount {
            return activeAccount.expirationDate > .now ? .healthy : .issue
        }
        return .unavailable
    }

    private var healthColor: Color {
        switch healthState {
        case .healthy: .green
        case .needsCheck: .orange
        case .unavailable: .secondary
        case .issue: .red
        }
    }

    private var healthDescription: String {
        switch healthState {
        case .healthy: "Signing identity healthy"
        case .needsCheck: "Signing identity needs a health check"
        case .unavailable: "No signing identity configured"
        case .issue: "Signing identity expired or revoked"
        }
    }

    private func matchesDefaultTeam(_ teamIdentifier: String) -> Bool {
        !defaultTeamID.isEmpty && teamIdentifier.caseInsensitiveCompare(defaultTeamID) == .orderedSame
    }

    var body: some View {
        Button(action: action) {
            Group {
                if let activeAccount, !privacyMask {
                    Text(monogram(for: activeAccount.appleIDEmail))
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(uiColor: .secondarySystemBackground))
                } else {
                    Image("LaunchMark")
                        .resizable()
                        .scaledToFill()
                        .accessibilityHidden(true)
                }
            }
            .frame(width: 32, height: 32)
            .clipShape(Circle())
            .overlay {
                Circle()
                    .strokeBorder(healthColor, lineWidth: 2)
                    .padding(-2)
            }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .frame(width: 44, height: 44)
        .contentShape(Circle())
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint("Opens Settings")
    }

    private var accessibilityLabel: String {
        guard !privacyMask else { return "Settings. Signing identity hidden by Privacy Mask." }
        let identity = activeAccount.map { ", signed in as \($0.appleIDEmail)" } ?? ""
        return "Settings\(identity). \(healthDescription)."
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
