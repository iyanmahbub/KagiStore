// Copyright (c) KagiStore. All rights reserved.

import KagiFoundation
import LocalAuthentication
import Signing
import Storage
import SwiftUI
import Foundation

struct SigningIdentityCard: View {
    let method: SigningMethod
    let certificate: StoredCertificate?
    let account: StoredAppleIDAccount?
    let liveRevocationStatus: RevocationStatus?
    let onTap: () -> Void

    private var identityName: String {
        method == .certificate ? (certificate?.name ?? "Choose a certificate") : (account?.appleIDEmail ?? "Choose an Apple ID")
    }

    private var teamLine: String {
        let team = method == .certificate ? certificate?.teamIdentifier : account?.teamIdentifier
        let name = method == .certificate ? certificate?.teamName : account?.teamName
        guard let team, !team.isEmpty else { return "No developer team selected" }
        return "\(name ?? "Developer Team") · \(team)"
    }

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Image(systemName: method == .certificate ? "person.crop.square.badge.checkmark" : "person.crop.circle.badge.checkmark")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(SigningContrast.foreground(on: AppTheme.accent))
                        .frame(width: 42, height: 42)
                        .background(AppTheme.accent.gradient, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(identityName)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(method == .certificate ? "Certificate (.p12)" : "Apple ID")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text(teamLine)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 16) {
                    if let account {
                        let quota = AppleIDAppIDUsageLedger.status(teamIdentifier: account.teamIdentifier)
                        SigningIdentityProgressRing(
                            title: "App IDs",
                            value: quota.remaining,
                            total: AppleIDAppIDUsageLedger.weeklyLimit,
                            tint: quota.remaining <= 2 ? .orange : .green,
                            accessibilityValue: "\(quota.remaining) of \(AppleIDAppIDUsageLedger.weeklyLimit) weekly App IDs remaining"
                        )
                    } else {
                        let days = max(0, Int((certificate?.expirationDate ?? .now).timeIntervalSinceNow / 86_400))
                        SigningIdentityProgressRing(
                            title: "Days left",
                            value: min(days, 30),
                            total: 30,
                            tint: days < 2 ? .red : (days < 7 ? .orange : .green),
                            accessibilityValue: "\(days) certificate days remaining"
                        )
                    }
                    if let account {
                        let days = max(0, Int(account.expirationDate.timeIntervalSinceNow / 86_400))
                        SigningIdentityProgressRing(
                            title: "Days left",
                            value: min(days, 30),
                            total: 30,
                            tint: days < 2 ? .red : (days < 7 ? .orange : .green),
                            accessibilityValue: "\(days) certificate days remaining"
                        )
                    } else {
                        statusBadge
                        Label("WWDR chain · on sign", systemImage: "questionmark.shield.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("WWDR intermediate chain is checked by the signing engine when signing")
                    }
                    Spacer(minLength: 0)
                }
            }
            .padding(14)
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(IdentityCardPressStyle())
        .crystalSurface(cornerRadius: 20, tint: AppTheme.accent)
        .accessibilityLabel("Signing identity, \(identityName), \(teamLine). Change identity.")
        .accessibilityHint("Opens the searchable Apple ID and certificate switcher.")
    }

    @ViewBuilder
    private var statusBadge: some View {
        let status = liveRevocationStatus ?? certificate?.revocationStatus ?? .unknown
        let title: String = switch status {
        case .valid: "Valid"
        case .revoked: "Revoked"
        case .unknown: "Unknown"
        case .checkFailed: "Couldn't check"
        }
        let tint: Color = switch status {
        case .valid: .green
        case .revoked: .red
        case .unknown, .checkFailed: .orange
        }
        Label(title, systemImage: status == .valid ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(tint.opacity(0.14), in: Capsule())
            .accessibilityLabel("OCSP status: \(title)")
    }
}

private struct SigningIdentityProgressRing: View {
    let title: String
    let value: Int
    let total: Int
    let tint: Color
    let accessibilityValue: String

    var body: some View {
        VStack(spacing: 3) {
            ZStack {
                Circle().stroke(Color.secondary.opacity(0.22), lineWidth: 3)
                Circle()
                    .trim(from: 0, to: total > 0 ? min(max(Double(value) / Double(total), 0), 1) : 0)
                    .stroke(tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(value)")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(.primary)
            }
            .frame(width: 32, height: 32)
            Text(title)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityValue)
    }
}

private struct IdentityCardPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.985 : 1)
            .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.74), value: configuration.isPressed)
    }
}

struct SigningIdentitySwitcherSheet: View {
    let certificates: [StoredCertificate]
    let appleIDAccounts: [StoredAppleIDAccount]
    let currentMethod: SigningMethod
    let currentCertificateID: UUID?
    let currentAppleIDAccountID: UUID?
    let onSelect: (SigningMethod, UUID) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""
    @State private var identityFilter = IdentityFilter.all
    @State private var teamFilter = "All Teams"
    @State private var pinnedIdentityKeys = Set(
        (UserDefaults.standard.stringArray(forKey: "signingPinnedIdentityKeys") ?? [])
    )
    @State private var errorMessage: String?

    private enum IdentityFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case appleID = "Apple ID"
        case certificate = "Certificate (.p12)"
        var id: String { rawValue }
    }

    private var teams: [String] {
        Array(Set(certificates.compactMap(\.teamIdentifier) + appleIDAccounts.map(\.teamIdentifier))).sorted()
    }

    var body: some View {
        NavigationStack {
            List {
                if let errorMessage {
                    Label(errorMessage, systemImage: "lock.shield")
                        .foregroundStyle(.red)
                }
                if identityFilter != .certificate {
                    Section {
                        ForEach(filteredAccounts) { account in
                            identityRow(
                                title: account.appleIDEmail,
                                subtitle: "\(account.teamName) · \(account.teamIdentifier)",
                                detail: "\(AppleIDAppIDUsageLedger.status(teamIdentifier: account.teamIdentifier).remaining) weekly App IDs left",
                                key: "apple-id:\(account.id.uuidString)",
                                selected: currentMethod == .appleID && currentAppleIDAccountID == account.id,
                                symbol: "person.crop.circle.badge.checkmark",
                                tint: .blue
                            ) {
                                Task { await select(.appleID, id: account.id, team: account.teamIdentifier) }
                            }
                            let sameTeamCertificates = certificates.filter { $0.teamIdentifier == account.teamIdentifier }
                            if !sameTeamCertificates.isEmpty {
                                Menu {
                                    ForEach(sameTeamCertificates) { certificate in
                                        Button("\(certificate.name) · \(certificate.teamIdentifier ?? "")") {
                                            Task { await select(.certificate, id: certificate.id, team: certificate.teamIdentifier ?? "") }
                                        }
                                    }
                                } label: {
                                    Label("Use Existing Certificate", systemImage: "key.horizontal")
                                        .font(.caption.weight(.semibold))
                                }
                            }
                        }
                    } header: { Text("Apple ID") }
                }
                if identityFilter != .appleID {
                    Section {
                        ForEach(filteredCertificates) { certificate in
                            identityRow(
                                title: certificate.name,
                                subtitle: "\(certificate.teamName ?? "Developer Team") · \(certificate.teamIdentifier ?? "Unknown team")",
                                detail: certificate.expirationDate.map { "Expires \($0.formatted(date: .abbreviated, time: .omitted))" } ?? "Expiration not available",
                                key: "certificate:\(certificate.id.uuidString)",
                                selected: currentMethod == .certificate && currentCertificateID == certificate.id,
                                symbol: "key.horizontal.fill",
                                tint: certificate.revocationStatus == .valid ? .green : .orange
                            ) {
                                Task { await select(.certificate, id: certificate.id, team: certificate.teamIdentifier ?? "") }
                            }
                        }
                    } header: { Text("Certificates") }
                }
            }
            .searchable(text: $searchText, prompt: "Search name, email, or team")
            .navigationTitle("Signing Identity")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .principal) {
                    Menu {
                        Picker("Type", selection: $identityFilter) {
                            ForEach(IdentityFilter.allCases) { filter in Text(filter.rawValue).tag(filter) }
                        }
                        Picker("Team", selection: $teamFilter) {
                            Text("All Teams").tag("All Teams")
                            ForEach(teams, id: \.self) { Text($0).tag($0) }
                        }
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                            .accessibilityLabel("Filter identities by type or developer team")
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var filteredAccounts: [StoredAppleIDAccount] {
        appleIDAccounts.filter { account in
            (teamFilter == "All Teams" || account.teamIdentifier == teamFilter)
                && (searchText.isEmpty || "\(account.appleIDEmail) \(account.teamIdentifier) \(account.teamName)".localizedCaseInsensitiveContains(searchText))
        }.sorted { lhs, rhs in
            let leftPinned = pinnedIdentityKeys.contains("apple-id:\(lhs.id.uuidString)")
            let rightPinned = pinnedIdentityKeys.contains("apple-id:\(rhs.id.uuidString)")
            return leftPinned == rightPinned ? lhs.updatedAt > rhs.updatedAt : leftPinned
        }
    }

    private var filteredCertificates: [StoredCertificate] {
        certificates.filter { certificate in
            (teamFilter == "All Teams" || certificate.teamIdentifier == teamFilter)
                && (searchText.isEmpty || "\(certificate.name) \(certificate.teamIdentifier ?? "") \(certificate.teamName ?? "")".localizedCaseInsensitiveContains(searchText))
        }.sorted { lhs, rhs in
            let leftPinned = pinnedIdentityKeys.contains("certificate:\(lhs.id.uuidString)")
            let rightPinned = pinnedIdentityKeys.contains("certificate:\(rhs.id.uuidString)")
            return leftPinned == rightPinned ? (lhs.expirationDate ?? .distantFuture) > (rhs.expirationDate ?? .distantFuture) : leftPinned
        }
    }

    private func identityRow(
        title: String,
        subtitle: String,
        detail: String,
        key: String,
        selected: Bool,
        symbol: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 10) {
            Button(action: action) {
                HStack(spacing: 10) {
                    Image(systemName: symbol).foregroundStyle(tint).frame(width: 28)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                        Text(subtitle).font(.caption).foregroundStyle(.secondary)
                        Text(detail).font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button {
                if pinnedIdentityKeys.contains(key) { pinnedIdentityKeys.remove(key) } else { pinnedIdentityKeys.insert(key) }
                UserDefaults.standard.set(pinnedIdentityKeys.sorted(), forKey: "signingPinnedIdentityKeys")
            } label: {
                Image(systemName: pinnedIdentityKeys.contains(key) ? "pin.fill" : "pin")
                    .foregroundStyle(pinnedIdentityKeys.contains(key) ? AppTheme.accent : Color.gray)
                    .frame(minWidth: 36, minHeight: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(pinnedIdentityKeys.contains(key) ? "Unpin identity" : "Pin identity")
        }
        .padding(.vertical, 3)
    }

    @MainActor
    private func select(_ method: SigningMethod, id: UUID, team: String) async {
        let activeTeam = currentMethod == .appleID
            ? appleIDAccounts.first(where: { $0.id == currentAppleIDAccountID })?.teamIdentifier
            : certificates.first(where: { $0.id == currentCertificateID })?.teamIdentifier
        if method == .appleID, let activeTeam, activeTeam != team {
            let context = LAContext()
            var evaluationError: NSError?
            guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &evaluationError) else {
                errorMessage = evaluationError?.localizedDescription ?? "Device-owner authentication is unavailable."
                return
            }
            do {
                try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Switch signing to a different developer team")
            } catch {
                errorMessage = "Authentication was not completed. The active signing identity was not changed."
                return
            }
        }
        onSelect(method, id)
        dismiss()
    }
}
