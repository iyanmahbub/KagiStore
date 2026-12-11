// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

extension AppleIDSignInSheet {
    var certificateReplacementSection: some View {
        Section {
            Toggle(
                "Replace existing development certificate automatically",
                isOn: $replaceExistingCertificateAutomatically
            )
            .tint(AppTheme.accent)
            .disabled(isSigningIn)
        } footer: {
            Text("If Apple reports an existing development certificate without a local signing key, "
                 + "KagiStore can revoke it and request a fresh one. This may invalidate apps signed "
                 + "with the replaced certificate.")
        }
    }
}
