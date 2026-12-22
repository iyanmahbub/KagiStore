//
//  DevicesView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI

/// Device management entry point. Pairing records are the currently supported
/// local device capability; Apple Developer Portal registration remains gated
/// until authenticated Apple session credentials are available.
struct DevicesView: View {
    var body: some View {
        List {
            Section {
                NavigationLink {
                    AnyView(PairingView())
                } label: {
                    Label("Pairing records", systemImage: "cable.connector")
                }
                Text("Import and manage device pairing records stored in the device Keychain.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Local device access")
            }

            Section {
                Label("Developer Portal registration is unavailable", systemImage: "lock.shield")
                    .font(.subheadline)
                Text(
                    "Device registration requires an authenticated Apple developer session. No relay token or imported pairing record is used as an Apple account credential."
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
            } header: {
                Text("Apple registration")
            }
        }
        .navigationTitle("Devices")
        .navigationBarTitleDisplayMode(.inline)
    }
}
