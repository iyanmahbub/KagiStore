// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Storage
import SwiftUI

struct DiscoverLinkResolverSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""
    let onResolve: (String) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Paste a link", text: $link, axis: .vertical)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                    PasteButton(payloadType: String.self) { values in
                        link = values.first ?? ""
                    }
                    .labelStyle(.titleAndIcon)
                } header: { Text("App Store or IPA link") }
                Section {
                    Text(
                        "App Store links are matched to listings from your configured sources. "
                            + "Direct IPA links can be queued as downloads."
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Resolve Link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Resolve") {
                        onResolve(link)
                    }
                    .disabled(link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

struct SourceEncryptionKeySheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var keyText = ""
    @State private var hasSavedKey = false
    @State private var errorMessage: String?
    let source: StoredRepoSource
    let vault: KeychainVault
    let onSave: () -> Void

    private var keyData: Data? { Self.decodeKey(keyText) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Hex, base64, or raw key", text: $keyText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Text("Use a 16-, 24-, or 32-byte AES key. The key stays in the device Keychain.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if hasSavedKey {
                        Label("A key is saved for this source", systemImage: "lock.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                } header: { Text("AES-GCM feed key") }
                if hasSavedKey {
                    Section {
                        Button("Remove saved key", role: .destructive) {
                            Task { await removeKey() }
                        }
                    }
                }
            }
            .navigationTitle(source.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await saveKey() } }
                        .disabled(keyData == nil)
                }
            }
            .task { await loadSavedKeyState() }
        }
        .presentationDetents([.medium, .large])
    }

    private func loadSavedKeyState() async {
        hasSavedKey = (try? await vault.data(for: SourceFeedKeychainKey.key(for: source.id))) != nil
    }

    private func saveKey() async {
        guard let keyData else { return }
        let candidate = SourceTransferEntry(
            name: source.name,
            url: source.url,
            mirrorURL: source.mirrorURL
        )
        let validation = await SourceFeedValidator().validate([candidate], decryptionKey: keyData).first
        guard validation?.isValid == true else {
            errorMessage = validation?.message ?? "The feed could not be validated with this key."
            return
        }
        do {
            try await vault.save(keyData, for: SourceFeedKeychainKey.key(for: source.id))
            onSave()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func removeKey() async {
        do {
            try await vault.delete(SourceFeedKeychainKey.key(for: source.id))
            hasSavedKey = false
            keyText = ""
            onSave()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private static func decodeKey(_ value: String) -> Data? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let hex = trimmed.replacingOccurrences(of: "0x", with: "", options: .caseInsensitive)
            .filter { !$0.isWhitespace && $0 != ":" && $0 != "-" }
        if !hex.isEmpty, hex.count.isMultiple(of: 2), hex.allSatisfy(\.isHexDigit) {
            var bytes: [UInt8] = []
            var index = hex.startIndex
            while index < hex.endIndex {
                let next = hex.index(index, offsetBy: 2)
                guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
                bytes.append(byte)
                index = next
            }
            let data = Data(bytes)
            if [16, 24, 32].contains(data.count) { return data }
        }
        if let data = Data(base64Encoded: trimmed), [16, 24, 32].contains(data.count) { return data }
        let raw = Data(trimmed.utf8)
        return [16, 24, 32].contains(raw.count) ? raw : nil
    }
}
