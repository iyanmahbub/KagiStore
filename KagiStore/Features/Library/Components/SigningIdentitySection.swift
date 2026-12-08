// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreDomain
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
        Section("Signing Mode") {
            Picker("Identity Source", selection: $method) {
                ForEach(SigningMethod.allCases) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .pickerStyle(.segmented)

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
                    Text(
                        "\(selectedAccount.registeredAppIDCount) App IDs listed · "
                            + "limit \(selectedAccount.maxWeeklyAppIDs) new App IDs per week"
                    )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                TextField("Device UDID", text: $deviceUDID)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
            }
        }
    }
}
