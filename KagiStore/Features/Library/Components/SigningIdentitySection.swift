// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Signing
import Storage
import SwiftUI

/// Signing identity controls, including the multi-team Apple ID switcher.
enum SigningMethod: String, CaseIterable, Identifiable {
    case certificate = "Certificate (.p12)"
    case appleID = "Free Apple ID"

    var id: String { rawValue }
}

struct SigningIdentitySection: View {
    let certificates: [StoredCertificate]
    let appleIDAccounts: [StoredAppleIDAccount]
    @Binding var method: SigningMethod
    @Binding var selectedCertificateID: UUID?
    @Binding var selectedAppleIDAccountID: UUID?
    @Binding var deviceUDID: String
    let allowMultipleAppleIDs: Bool

    var body: some View {
        Section {
            HStack(spacing: 10) {
                identityButton(.appleID, title: "Free Apple ID", symbol: "person.crop.circle.badge.checkmark")
                identityButton(.certificate, title: "Paid .p12", symbol: "key.horizontal.fill")
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .contain)

            if method == .certificate {
                if certificates.isEmpty {
                    Text("No certificates imported yet. Add a .p12 + .mobileprovision in Certificates.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Picker("Certificate", selection: $selectedCertificateID) {
                        ForEach(certificates) { certificate in
                            Text("\(certificate.name) (\(certificate.revocationStatus.displayTitle))")
                                .tag(Optional(certificate.id))
                        }
                    }
                }
            } else if appleIDAccounts.isEmpty {
                Text("No Free Apple ID connected yet. Sign in from Certificates.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                if allowMultipleAppleIDs {
                    Picker("Apple ID Account", selection: $selectedAppleIDAccountID) {
                        ForEach(appleIDAccounts) { account in
                            Text("\(account.appleIDEmail) · \(account.teamIdentifier)")
                                .tag(Optional(account.id))
                        }
                    }
                } else if let selectedAccount = appleIDAccounts.first(where: { $0.id == selectedAppleIDAccountID }) {
                    LabeledContent("Apple ID", value: selectedAccount.appleIDEmail)
                }
                if let selectedAccount = appleIDAccounts.first(where: { $0.id == selectedAppleIDAccountID }) {
                    let weeklyLimit = AppleIDAppIDUsageLedger.weeklyLimit
                    let remaining = AppleIDAppIDUsageLedger.status(
                        teamIdentifier: selectedAccount.teamIdentifier
                    ).remaining
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("\(remaining)/\(weeklyLimit) App IDs left")
                            Spacer()
                            Text("\(selectedAccount.registeredAppIDCount) registered")
                                .foregroundStyle(.secondary)
                        }
                        .font(.caption)
                        ProgressView(value: Double(remaining), total: Double(max(weeklyLimit, 1)))
                            .tint(remaining == 0 ? .orange : .green)
                    }
                }
                TextField("Device UDID", text: $deviceUDID)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
            }
        } header: { Text("Active Signing Identity") }
    }
    private var appleIDStatusLabel: some View {
        let isReady = !appleIDAccounts.isEmpty
        let title = isReady ? "Ready" : "Not connected"
        let color: Color = isReady ? .green : .secondary
        return Label(title, systemImage: "checkmark.circle")
            .font(.caption2)
            .foregroundStyle(color)
    }

    private var selectedCertificateStatusLabel: some View {
        let status = selectedCertificateStatus
        let color: Color = status.localizedCaseInsensitiveContains("revok") ? .red : .secondary
        return Label(status, systemImage: certificateStatusSymbol(status))
            .font(.caption2)
            .foregroundStyle(color)
    }

    private var selectedCertificateStatus: String {
        guard let selectedCertificateID else { return "No certificate" }
        return certificates.first(where: { $0.id == selectedCertificateID })?.revocationStatus.displayTitle
            ?? "No certificate"
    }

    private func identityButton(_ identity: SigningMethod, title: String, symbol: String) -> some View {
        let isSelected = method == identity
        return Button {
            method = identity
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                Label(title, systemImage: symbol)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                if identity == .certificate {
                    selectedCertificateStatusLabel
                } else {
                    appleIDStatusLabel
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(isSelected ? Color.accentColor.opacity(0.13) : Color.secondary.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 1.5)
            }
        }
        .disabled(identity == .appleID ? appleIDAccounts.isEmpty : certificates.isEmpty)
        .accessibilityLabel("Switch signing identity to \(title)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func certificateStatusSymbol(_ status: String) -> String {
        status.localizedCaseInsensitiveContains("revok") ? "xmark.shield.fill" : "checkmark.shield.fill"
    }

}
