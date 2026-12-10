// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// Short, privacy-focused guide for exporting a signing identity from a trusted computer.
struct CertificateExportGuideSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("On a trusted Mac") {
                    Label("Open Keychain Access and select your signing certificate.", systemImage: "1.circle")
                    Label("Export the certificate and private key as a .p12 file.", systemImage: "2.circle")
                    Label("Choose a strong export password and keep it separate.", systemImage: "3.circle")
                    Label(
                        "Export the matching .mobileprovision profile from your developer account.",
                        systemImage: "4.circle"
                    )
                }
                Section("Protect your identity") {
                    Text(
                        "A .p12 file contains a private signing key. Import it only into a trusted device, "
                            + "use a unique password, and remove temporary copies after transfer."
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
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
