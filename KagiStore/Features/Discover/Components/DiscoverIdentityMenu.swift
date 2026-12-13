// Copyright (c) KagiStore. All rights reserved.

import Storage
import SwiftData
import SwiftUI

/// Compact identity control that opens a quick account and signing-slot switcher.
struct DiscoverIdentityMenu: View {
    @Query(sort: \StoredAppleIDAccount.updatedAt, order: .reverse)
    private var accounts: [StoredAppleIDAccount]
    @Query(sort: \StoredCertificate.importedAt, order: .reverse)
    private var certificates: [StoredCertificate]
    @AppStorage("defaultSigningTeamID") private var selectedTeamID = ""
    @State private var isPresented = false
    let onOpenCertificates: () -> Void

    private var effectiveTeamID: String {
        selectedTeamID.isEmpty ? accounts.first?.teamIdentifier ?? "" : selectedTeamID
    }

    private var certificateHealthTint: Color {
        guard !certificates.isEmpty else { return .secondary.opacity(0.65) }
        if certificates.contains(where: {
            $0.ocspStatusRaw == "revoked" || $0.expirationDate.map { $0 <= .now } == true
        }) {
            return .red
        }
        if certificates.contains(where: { $0.ocspStatusRaw == "valid" }) { return .green }
        return .orange
    }

    var body: some View {
        Button {
            isPresented = true
        } label: {
            Text("K")
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .foregroundStyle(AppTheme.accent)
                .frame(width: 36, height: 36)
                .background(AppTheme.accent.opacity(0.13), in: Circle())
                .overlay { Circle().strokeBorder(certificateHealthTint, lineWidth: 2.5) }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityTitle)
        .accessibilityHint("Opens account and signing-slot settings")
        .sheet(isPresented: $isPresented) {
            NavigationStack {
                List {
                    if !accounts.isEmpty {
                        Section("Apple ID accounts") {
                            ForEach(accounts) { account in
                                Button {
                                    selectedTeamID = account.teamIdentifier
                                } label: {
                                    HStack(spacing: 12) {
                                        Label {
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(account.teamName)
                                                    .foregroundStyle(.primary)
                                                Text("\(account.appleIDEmail) · \(remainingSlots(for: account)) slots")
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                        } icon: {
                                            Image(systemName: account.teamIdentifier == effectiveTeamID
                                                ? "checkmark.circle.fill"
                                                : "person.crop.circle")
                                                .foregroundStyle(
                                                    account.teamIdentifier == effectiveTeamID
                                                        ? Color.accentColor
                                                        : Color.secondary
                                                )
                                        }
                                        Spacer()
                                        if account.teamIdentifier == effectiveTeamID {
                                            Image(systemName: "checkmark")
                                                .font(.caption.weight(.bold))
                                                .foregroundStyle(.tint)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    if !certificates.isEmpty {
                        Section("Signing certificates") {
                            ForEach(certificates) { certificate in
                                Button {
                                    selectedTeamID = certificate.teamIdentifier ?? ""
                                } label: {
                                    HStack {
                                        Label(certificate.name, systemImage: "checkmark.seal")
                                            .foregroundStyle(.primary)
                                        Spacer()
                                        Circle()
                                            .fill(tint(for: certificate))
                                            .frame(width: 8, height: 8)
                                        if certificate.teamIdentifier == effectiveTeamID {
                                            Image(systemName: "checkmark")
                                                .font(.caption.weight(.bold))
                                                .foregroundStyle(.tint)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    Section {
                        Button {
                            isPresented = false
                            onOpenCertificates()
                        } label: {
                            Label("Manage identities", systemImage: "person.crop.circle.badge.checkmark")
                        }
                    } footer: {
                        Text("The selected team is used as the preferred signing identity when available.")
                    }
                }
                .navigationTitle("Account & Slots")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { isPresented = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    private var accessibilityTitle: String {
        guard let account = accounts.first(where: { $0.teamIdentifier == effectiveTeamID }) ?? accounts.first else {
            return "Signing identity"
        }
        return "Signing identity for \(account.teamName)"
    }

    private func remainingSlots(for account: StoredAppleIDAccount) -> Int {
        max(0, account.maxWeeklyAppIDs - account.registeredAppIDCount)
    }

    private func tint(for certificate: StoredCertificate) -> Color {
        if certificate.ocspStatusRaw == "revoked" || certificate.expirationDate.map({ $0 <= .now }) == true {
            return .red
        }
        return certificate.ocspStatusRaw == "valid" ? .green : .orange
    }
}
