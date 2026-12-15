// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

struct CertificatesImportToolbarMenu: View {
    let onImportCertificate: () -> Void
    let onImportArchive: () -> Void
    let onAppleID: () -> Void
    let onPairingRecord: () -> Void
    let onVaultBackup: () -> Void
    let onSwitchIdentity: () -> Void

    var body: some View {
        Menu {
            Button("Import Certificate (.p12 / .mobileprovision)", systemImage: "signature", action: onImportCertificate)
            Button("Import Certificate (.zip)", systemImage: "archivebox", action: onImportArchive)
            Button("Sign in with Apple ID", systemImage: "person.badge.key", action: onAppleID)
            Button("Import Pairing Record", systemImage: "iphone.gen3.badge.key", action: onPairingRecord)
            Button("Import / Export Encrypted Vault Backup", systemImage: "lock.doc", action: onVaultBackup)
            Button(
                "Switch signing identity",
                systemImage: "person.crop.circle.badge.checkmark",
                action: onSwitchIdentity
            )
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 38, height: 38)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.12), lineWidth: 1))
        }
        .accessibilityLabel("Add or import identity")
    }
}
