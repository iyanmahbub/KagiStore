//
//  SourceEditorSheet.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Edits the address and optional user label for one configured repository.
struct SourceEditorSheet: View {
    let record: SourceRecord
    let onSave: (URL, String) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var sourceStore: SourceStore
    @State private var urlText: String
    @State private var nameText: String
    @State private var isSaving = false
    @State private var localError: String?

    init(record: SourceRecord, onSave: @escaping (URL, String) async -> Bool) {
        self.record = record
        self.onSave = onSave
        _urlText = State(initialValue: record.feedURL.absoluteString)
        _nameText = State(
            initialValue: record.hasCustomDisplayName ? record.displayName : "")
    }

    private func pasteRepository(_ link: ClipboardLink) {
        localError = nil
        switch link {
        case .repository(let url), .deepLink(let url):
            urlText = url.absoluteString
        case .package:
            localError = "That link is an app package, not a source."
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Feed URL or GitHub repository", text: $urlText)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    ClipboardPasteButton(
                        onPaste: pasteRepository,
                        accessibilityIdentifier: "source.edit.paste"
                    ) { message in
                        localError = message
                    }
                    TextField("Display name (optional)", text: $nameText)
                        .textInputAutocapitalization(.words)
                } header: {
                    Text("Repository")
                } footer: {
                    Text("GitHub repository links are normalized to their releases feed. A custom name is kept when the feed refreshes.")
                }
                if let message = localError ?? sourceStore.importError {
                    Section {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(Theme.danger)
                    }
                }
            }
            .navigationTitle("Edit source")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(isSaving ? "Saving…" : "Save") {
                        save()
                    }
                    .disabled(isSaving)
                }
            }
        }
    }

    private func save() {
        let trimmed = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
            let scheme = url.scheme?.lowercased(),
            ["http", "https"].contains(scheme),
            url.host != nil,
            url.user == nil, url.password == nil
        else {
            localError = "Enter an HTTP or HTTPS URL without embedded credentials."
            return
        }
        isSaving = true
        localError = nil
        sourceStore.importError = nil
        Task { @MainActor in
            let saved = await onSave(url, nameText)
            isSaving = false
            if saved {
                dismiss()
            } else {
                localError = sourceStore.importError ?? "The source could not be updated."
            }
        }
    }
}
