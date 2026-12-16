// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Storage
import SwiftUI

/// Reusable card that stages a signed app into the device's `/PublicStaging` directory over an
/// authorized pairing tunnel and asks `installd` to install it.
///
/// Used by the Games console today; kept free of `GamesView` state so any domain that owns a
/// pairing record and a signed archive can present the same flow.
struct PairingTunnelInstallCard: View {
    /// Apps available to install, newest first.
    let libraryApps: [StoredLibraryApp]
    @Binding var selectedAppID: UUID?
    /// Whether a validated pairing record is available.
    let hasPairingRecord: Bool
    @Binding var state: AFCTunnelInstallState?
    let isWorking: Bool
    let onInstall: () -> Void

    var body: some View {
        Section {
            Picker("Signed app", selection: $selectedAppID) {
                Text("Choose a signed app").tag(nil as UUID?)
                ForEach(libraryApps) { app in
                    Text("\(app.name) \(app.version)").tag(Optional(app.id))
                }
            }
            .disabled(isWorking)

            Button("Install to this device", action: onInstall)
                .disabled(isWorking || !hasPairingRecord || selectedAppID == nil)

            if let state {
                Text(Self.description(for: state))
                    .font(.footnote)
                    .foregroundStyle(state == .completed ? Color.green : Color.secondary)
            } else {
                Text(
                    """
                    Uploads the signed IPA to \(AFCTunnelInstaller.stagingDirectory) on \
                    \(AFCTunnelInstaller.defaultHost) and installs it with installation_proxy.
                    """
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
        } header: { Text("Install over Device Tunnel") }
    }

    /// Human-readable progress copy for each tunnel state.
    static func description(for state: AFCTunnelInstallState) -> String {
        switch state {
        case .validatingPairing: "Validating pairing record…"
        case .connecting: "Connecting to the device tunnel…"
        case .uploading(let progress): "Uploading IPA… \(Int(progress * 100))%"
        case .installing: "Installing with installd…"
        case .renewingProfile: "Renewing provisioning profile…"
        case .completed: "Installed successfully."
        case .failed(let reason): "Install failed: \(reason)"
        }
    }
}
