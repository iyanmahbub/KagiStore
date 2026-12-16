// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import SwiftUI
import UIKit

struct AddSourceSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var urlText = ""
    @State private var validationResults: [SourceFeedValidationResult] = []
    @State private var validationError: String?
    @State private var showingScanner = false
    @State private var isValidating = false
    let onAdd: ([SourceTransferEntry]) -> Void

    private var candidateCount: Int {
        (try? SourceListTransfer().parseLines(urlText).entries.count) ?? 0
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Optional name for a single source", text: $name)
                    TextEditor(text: $urlText)
                        .frame(minHeight: 130)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel("One repository link per line")
                    HStack {
                        Button("Paste from Clipboard", systemImage: "doc.on.clipboard") {
                            pasteClipboard()
                        }
                        Spacer()
                        Button("Scan QR", systemImage: "qrcode.viewfinder") {
                            showingScanner = true
                        }
                    }
                    .font(.subheadline)
                    Text("Accepts feed URLs, GitHub repositories, and supported source links. Duplicates are removed.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } header: { Text("Repository URLs") }

                if !validationResults.isEmpty {
                    Section {
                        ForEach(validationResults) { result in
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: result.isValid ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .foregroundStyle(result.isValid ? .green : .red)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(result.entry.name).font(.subheadline.weight(.medium))
                                    Text(validationMessage(for: result))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    } header: { Text("Feed validation") }
                }
                if let validationError {
                    Text(validationError).foregroundStyle(.red)
                }
            }
            .navigationTitle("Add Sources")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await validateAndAdd() }
                    } label: {
                        if isValidating {
                            ProgressView()
                        } else {
                            Text(validationResults.contains(where: { !$0.isValid })
                                 ? "Retry" : "Validate \(candidateCount)")
                        }
                    }
                    .disabled(candidateCount == 0 || isValidating)
                }
            }
        }
        .sheet(isPresented: $showingScanner) {
            SourceQRScannerSheet { scannedValue in
                appendScannedLink(scannedValue)
                showingScanner = false
            }
        }
        .onChange(of: urlText) { _, _ in
            validationResults = []
            validationError = nil
        }
        .presentationDetents([.medium, .large])
    }

    private func validationMessage(for result: SourceFeedValidationResult) -> String {
        if let message = result.message { return message }
        let route = result.usedMirror ? "Valid via mirror" : "Valid feed"
        return "\(route) · \(result.latencyMilliseconds ?? 0) ms"
    }

    private func pasteClipboard() {
        guard let pastedText = UIPasteboard.general.string,
              !pastedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            validationError = "The clipboard does not contain a repository link."
            return
        }
        urlText = [urlText, pastedText]
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: "\n")
    }

    private func appendScannedLink(_ value: String) {
        urlText = [urlText, value]
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: "\n")
    }

    private func validateAndAdd() async {
        guard let batch = try? SourceListTransfer().parseLines(urlText) else {
            validationError = "Enter at least one valid repository URL."
            return
        }
        var entries = batch.entries
        if entries.count == 1, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            entries[0] = SourceTransferEntry(
                name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                url: entries[0].url
            )
        }

        isValidating = true
        defer { isValidating = false }
        let results = await SourceFeedValidator().validate(entries)
        validationResults = results
        let validEntries = results.filter(\.isValid).map(\.entry)
        guard !validEntries.isEmpty else {
            validationError = "No source was added. Correct the failed links and try again."
            return
        }
        onAdd(validEntries)
        if results.allSatisfy(\.isValid) {
            dismiss()
        } else {
            validationError = "Added the valid feeds. Failed feeds were not added; review and retry them."
        }
    }
}
