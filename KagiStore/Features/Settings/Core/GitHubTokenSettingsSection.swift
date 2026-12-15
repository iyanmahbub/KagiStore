// Copyright (c) KagiStore. All rights reserved.

import Storage
import SwiftUI

/// Named GitHub API credentials with Keychain-backed values and explicit replacement on referenced deletes.
struct GitHubTokenSettingsSection: View {
    let container: AppContainer

    @State private var tokens: [GitHubTokenDescriptor] = []
    @State private var defaultTokenID: UUID?
    @State private var appReferences: [UUID: [UUID]] = [:]
    @State private var selectedReplacement: [UUID: UUID] = [:]
    @State private var editingID: UUID?
    @State private var tokenName = ""
    @State private var tokenValue = ""
    @State private var statusMessage: String?
    @State private var isSaving = false

    private var registry: GitHubTokenRegistry { GitHubTokenRegistry(vault: container.vault) }

    var body: some View {
        Section {
            TextField("Token name", text: $tokenName)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
            SecureField(editingID == nil ? "GitHub token" : "Replacement token (optional)", text: $tokenValue)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button(editingID == nil ? "Add GitHub token" : "Save token") {
                Task { await saveToken() }
            }
            .disabled(isSaving || tokenName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                      || (editingID == nil && tokenValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))

            if tokens.isEmpty {
                Text("No GitHub tokens saved. Public repositories can still be checked without a token.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(tokens) { token in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(token.name).font(.subheadline.weight(.medium))
                                Text(defaultTokenID == token.id ? "Default token" : "Saved in Keychain")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if defaultTokenID != token.id {
                                Button("Make Default") {
                                    Task { await setDefault(token.id) }
                                }
                                .font(.caption)
                            }
                        }
                        HStack {
                            Button("Edit") {
                                editingID = token.id
                                tokenName = token.name
                                tokenValue = ""
                            }
                            .font(.caption)
                            Spacer()
                            if !appReferences[token.id, default: []].isEmpty {
                                Picker("Replacement token", selection: replacementBinding(for: token.id)) {
                                    Text("Choose replacement…").tag(UUID?.none)
                                    ForEach(tokens.filter { $0.id != token.id }) { replacement in
                                        Text(replacement.name).tag(Optional(replacement.id))
                                    }
                                }
                                .font(.caption)
                                .accessibilityLabel("Replacement token for \(token.name)")
                            }
                            Button("Delete", role: .destructive) {
                                Task { await deleteToken(token.id) }
                            }
                            .font(.caption)
                            .disabled(!appReferences[token.id, default: []].isEmpty
                                      && selectedReplacement[token.id] == nil)
                        }
                        if !appReferences[token.id, default: []].isEmpty {
                            Text("Used by \(appReferences[token.id, default: []].count) app(s); choose a replacement before deleting.")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                    }
                    .padding(.vertical, 3)
                }
            }
            if editingID != nil {
                Button("Cancel editing", role: .cancel) {
                    editingID = nil
                    tokenName = ""
                    tokenValue = ""
                }
            }
            if let statusMessage {
                Text(statusMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("GitHub API Tokens")
        } footer: {
            Text("Token values are stored in the device Keychain. App overrides are retained and must be reassigned before a referenced token can be deleted.")
        }
        .id("github.tokens")
        .task { await reload() }
    }

    private func replacementBinding(for tokenID: UUID) -> Binding<UUID?> {
        Binding(
            get: { selectedReplacement[tokenID] },
            set: { selectedReplacement[tokenID] = $0 }
        )
    }

    @MainActor
    private func reload() async {
        let store = registry
        tokens = await store.tokens()
        defaultTokenID = await store.defaultTokenID()
        var references: [UUID: [UUID]] = [:]
        for token in tokens {
            let apps = await store.appsReferencingToken(token.id)
            if !apps.isEmpty { references[token.id] = apps }
        }
        appReferences = references
        selectedReplacement = selectedReplacement.filter { entry in
            entry.key != entry.value && tokens.contains(where: { $0.id == entry.value })
        }
    }

    @MainActor
    private func saveToken() async {
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        let cleanName = tokenName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanValue = tokenValue.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let store = registry
            if let editingID {
                if cleanValue.isEmpty {
                    try await store.rename(id: editingID, name: cleanName)
                } else {
                    try await store.replace(id: editingID, name: cleanName, token: cleanValue)
                }
                statusMessage = "Token updated."
            } else {
                _ = try await store.add(name: cleanName, token: cleanValue)
                statusMessage = "Token saved securely in Keychain."
            }
            editingID = nil
            tokenName = ""
            tokenValue = ""
            await reload()
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    @MainActor
    private func setDefault(_ id: UUID) async {
        do {
            try await registry.setDefault(id)
            await reload()
            statusMessage = "Default GitHub token updated."
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    @MainActor
    private func deleteToken(_ id: UUID) async {
        do {
            try await registry.delete(id: id, replacingWith: selectedReplacement[id])
            selectedReplacement[id] = nil
            await reload()
            statusMessage = "Token removed. Any app assignments were moved to the replacement."
        } catch {
            statusMessage = error.localizedDescription
        }
    }
}
