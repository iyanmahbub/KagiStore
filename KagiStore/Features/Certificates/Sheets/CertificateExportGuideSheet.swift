// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// Short, privacy-focused guide for exporting a signing identity from a trusted computer.
struct CertificateExportGuideSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label("Open Keychain Access and select your signing certificate.", systemImage: "1.circle")
                    Label("Export the certificate and private key as a .p12 file.", systemImage: "2.circle")
                    Label("Choose a strong export password and keep it separate.", systemImage: "3.circle")
                    Label(
                        "Export the matching .mobileprovision profile from your developer account.",
                        systemImage: "4.circle"
                    )
                } header: {
                    Text("On a trusted Mac")
                }
                Section {
                    Label(
                        "Confirm the profile is an iOS Development profile that can sign this app.",
                        systemImage: "1.circle"
                    )
                    Label(
                        "Check that this device's UDID is included in the profile's device list.",
                        systemImage: "2.circle"
                    )
                    Label(
                        "Set the device clock to automatic date and time, then verify the profile is not expired.",
                        systemImage: "3.circle"
                    )
                } header: {
                    Text("Integrity could not be verified")
                }
                Section {
                    Text(
                        "A .p12 file contains a private signing key. Import it only into a trusted device, "
                            + "use a unique password, and remove temporary copies after transfer."
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                } header: {
                    Text("Protect your identity")
                }
            }
            .navigationTitle("Export a .p12")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
