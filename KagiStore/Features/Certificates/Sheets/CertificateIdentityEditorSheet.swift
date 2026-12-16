// Copyright (c) KagiStore. All rights reserved.

import Storage
import SwiftUI

/// Edits nickname, tag color, and private local notes for one certificate.
struct CertificateIdentityEditorSheet: View {
    let certificate: StoredCertificate
    @Binding var profile: CertificateIdentityProfile
    @Environment(\.dismiss) private var dismiss

    private let colors = ["blue", "purple", "teal", "green", "orange", "red"]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Nickname", text: $profile.nickname)
                        .textInputAutocapitalization(.words)
                    TextField("Identity Group", text: $profile.groupName)
                        .textInputAutocapitalization(.words)
                    Picker("Color Tag", selection: $profile.colorTag) {
                        ForEach(colors, id: \.self) { color in
                            Label(color.capitalized, systemImage: "circle.fill")
                                .tag(color)
                        }
                    }
                    TextField("Private notes", text: $profile.notes, axis: .vertical)
                        .lineLimit(3...6)
                } header: { Text("Identity") }
                Section {
                    LabeledContent("Identity", value: certificate.name)
                    LabeledContent("Team", value: certificate.teamName ?? certificate.teamIdentifier ?? "—")
                } header: { Text("Certificate") }
                Section {
                    Text("Nickname, group, color, and notes are stored on this device only.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Edit Identity")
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
