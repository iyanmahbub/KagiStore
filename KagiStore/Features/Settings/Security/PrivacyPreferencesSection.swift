// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// Explains the app's credential boundary and the privacy-safe data model.
struct PrivacyPreferencesSection: View {
    var body: some View {
        Section {
            Label("Certificates and Apple ID secrets stay in the device Keychain.", systemImage: "key.horizontal")
            Label("Vault backups are passphrase-protected with AES-GCM.", systemImage: "lock.doc")
            Label("Library search indexing contains app metadata only.", systemImage: "magnifyingglass")
                .font(.subheadline)
            Text(
                "KagiStore does not export Keychain secrets unless you create an encrypted backup. "
                    + "The Storage, Backups & About group contains backup and diagnostics controls."
            )
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: { Text("Credential Boundaries") }
        .id("security.credentials")
    }
}
