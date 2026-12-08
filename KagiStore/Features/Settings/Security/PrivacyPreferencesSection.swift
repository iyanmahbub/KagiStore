// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// Explains the app's credential boundary and links users to its real cleanup controls.
struct PrivacyPreferencesSection: View {
    var body: some View {
        Section("Privacy & Security") {
            Label("Certificates and Apple ID secrets stay in the device Keychain.", systemImage: "key.horizontal")
            Label("Credential backups are passphrase-protected with AES-GCM.", systemImage: "lock.doc")
            Label("Library search indexing contains app metadata only.", systemImage: "magnifyingglass")
                .font(.subheadline)
            Text(
                "Use the controls below to export an encrypted backup, manage the removable DNS profile, "
                    + "or purge temporary files."
            )
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}
