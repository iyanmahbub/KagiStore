//
//  SourceAddSheet.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Adds one repository feed from the corner button on the storefront tabs.
///
/// `SourceEditorSheet` edits a record that already exists; this is the other
/// half — the screen the user gets when there is nothing to edit yet. It calls
/// the same `SourceStore.addSource` the Sources screen does, so a feed added
/// from Today and a feed added from Settings are the same feed.
struct SourceAddSheet: View {
    @EnvironmentObject private var sourceStore: SourceStore
    @Environment(\.dismiss) private var dismiss

    @State private var urlText = ""
    @State private var nameText = ""
    @State private var isSaving = false
    @State private var localError: String?

    private var trimmedURL: String {
        urlText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedName: String {
        nameText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var candidateURL: URL? {
        guard let url = URL(string: trimmedURL),
            let scheme = url.scheme?.lowercased(),
            scheme == "https" || scheme == "http",
            url.host != nil
        else { return nil }
        return url
    }

    /// Fills the field from an explicitly pasted link, and says so when the
    /// clipboard holds a package instead of a feed — the two are one tap apart
    /// in a browser's share sheet.
    private func pasteRepository(_ link: ClipboardLink) {
        localError = nil
        switch link {
        case .repository(let url):
            urlText = url.absoluteString
        case .package:
            localError =
                "That link is an app package, not a source. Install it from Install from URL / GitHub or the import button."
        case .deepLink(let url):
            urlText = url.absoluteString
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://example.com/feed.json", text: $urlText)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("source.add.url")
                    // Reads the clipboard only for the tap that lands here.
                    ClipboardPasteButton(
                        onPaste: pasteRepository,
                        accessibilityIdentifier: "source.add.paste"
                    ) { message in
                        localError = message
                    }
                    TextField("Display name (optional)", text: $nameText)
                        .textInputAutocapitalization(.words)
                        .accessibilityIdentifier("source.add.name")
                } header: {
                    Text("Repository")
                } footer: {
                    Text(
                        "A GitHub repository link is normalized to its releases feed. Sources merge into one catalog, deduplicated by bundle identifier."
                    )
                }

                if let message = localError ?? sourceStore.importError {
                    Section {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(Theme.danger)
                    }
                }
            }
            .navigationTitle("Add Source")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(isSaving ? "Adding…" : "Add") { add() }
                        .disabled(candidateURL == nil || isSaving)
                        .accessibilityIdentifier("source.add.submit")
                }
            }
        }
    }

    private func add() {
        guard let url = candidateURL else {
            localError = "Enter a valid http(s) URL, for example https://example.com/feed.json."
            return
        }
        guard !sourceStore.isValidatingSource else { return }
        localError = nil
        isSaving = true
        let name = trimmedName
        Task {
            await sourceStore.addSource(url: url)
            if !name.isEmpty,
                let record = sourceStore.records.first(where: { $0.feedURL == url })
            {
                _ = await sourceStore.updateSource(
                    id: record.feedURL, url: url, displayName: name)
            }
            isSaving = false
            if sourceStore.importError == nil {
                dismiss()
            } else {
                localError = sourceStore.importError
            }
        }
    }
}
