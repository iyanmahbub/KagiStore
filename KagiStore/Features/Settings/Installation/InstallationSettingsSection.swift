// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// Shortcuts into the live installation and local-network transfer consoles.
struct InstallationSettingsSection: View {
    let container: AppContainer

    var body: some View {
        Section("Installation & Local Trust") {
            NavigationLink {
                FilesView(container: container)
            } label: {
                Label("Offline Local · HTTPS Installer & Files", systemImage: "lock.shield")
            }
            NavigationLink {
                FilesView(container: container)
            } label: {
                Label("Direct OTA · External Manifest", systemImage: "arrow.up.forward.app")
            }
            NavigationLink {
                VirtualContainerListView(container: container)
            } label: {
                Label("App Container", systemImage: "shippingbox")
            }
            NavigationLink {
                CertificateHandoffView(container: container)
            } label: {
                Label(
                    "Silent Tunnel · Pairing & Certificate Transfer",
                    systemImage: "point.3.connected.trianglepath.dotted"
                )
            }
        }

        Section("LAN / WebDAV Security") {
            Text(
                "The Files console controls transfer authentication and the server lifecycle. "
                    + "HTTP does not encrypt credentials or files; use a trusted local network."
            )
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}
