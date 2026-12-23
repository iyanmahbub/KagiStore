//
//  GitHubSettingsView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI

/// GitHub token entry. The credential itself is written to the
/// Keychain by the caller; this view only collects and displays the
/// field state.
struct GitHubSettingsView: View {
    @Binding var tokenDraft: String
    let isSaved: Bool
    let onSave: () -> Void
    let onRemove: () -> Void

    var body: some View {
        Section("GitHub") {
            SecureField("Personal access token", text: $tokenDraft)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            HStack(spacing: 12) {
                Button("Save token", action: onSave)
                if isSaved {
                    Label("Saved", systemImage: "checkmark")
                        .font(.caption)
                        .foregroundStyle(Theme.success)
                }
                Spacer()
                if !isSaved || !tokenDraft.isEmpty {
                    Button("Remove", role: .destructive, action: onRemove)
                        .disabled(!isSaved && tokenDraft.isEmpty)
                }
            }
            .font(.subheadline)
            Text("Optional. Attached only to requests for GitHub hosts so private release feeds and higher rate limits work.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
