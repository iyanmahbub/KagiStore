// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreNetwork
import Storage
import SwiftData
import SwiftUI

struct AddSourceSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var urlText = ""
    @State private var validationError: String?
    let onAdd: (String, URL) -> Void

    /// Both fields must carry non-whitespace content before submission is allowed.
    private var canAdd: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
            && !urlText.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Repository") {
                    TextField("Name", text: $name)
                    TextField("Repository JSON URL or owner/repo URL", text: $urlText)
                        .textInputAutocapitalization(.never).keyboardType(.URL).autocorrectionDisabled()
                }
                if let validationError { Text(validationError).foregroundStyle(.red) }
                Section {
                    Text(
                        "AltStore and ESign JSON feeds are supported. "
                            + "GitHub repository URLs load their latest releases."
                    )
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Add Source")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { addSource() }
                    .disabled(!canAdd)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func addSource() {
        let value = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        let githubRepository = try? SourceFeedParser().githubReleasesURL(forRepository: value)
        let githubPage = githubRepository.flatMap { _ in URL(string: "https://github.com/\(value)") }
        guard let url = githubPage ?? URL(string: value),
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme) else {
            validationError = "Enter an HTTP(S) feed URL or a GitHub owner/repository identifier."
            return
        }
        onAdd(name.trimmingCharacters(in: .whitespacesAndNewlines), url)
        dismiss()
    }
}
