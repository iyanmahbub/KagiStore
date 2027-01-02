//
//  OnDeviceView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI

/// Truthful delivery and device routes. Pairing or discovery never enables
/// direct installation; only existing export and OTA handoff are advertised.
struct OnDeviceView: View {
    var body: some View {
        List {
            Section("Available delivery methods") {
                Label("Signed IPA export", systemImage: "square.and.arrow.up")
                    .accessibilityIdentifier("quick.on-device.export")
                Text("Creates a verified copy in the Files-visible Exports folder. You choose what to do with that file.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Label("OTA handoff", systemImage: "dot.radiowaves.up.forward")
                    .accessibilityIdentifier("quick.on-device.ota")
                Text(
                    "KagiStore can open an iOS install handoff for the signed package. iOS accepting that handoff does not confirm installation."
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            Section("Direct device installation") {
                Label("Unavailable in this build", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Theme.warning)
                    .accessibilityIdentifier("quick.on-device.unavailable")
                Text(
                    "No validated authenticated Apple-device install transport is configured. Pairing records and nearby advertisements alone cannot enable it."
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            Section("Continue") {
                NavigationLink {
                    DevicesView().kagiEnvironment()
                } label: {
                    Label("Device Center", systemImage: "iphone.gen3")
                }
                NavigationLink {
                    SigningModeView().kagiEnvironment()
                } label: {
                    Label("Signing Studio", systemImage: "signature")
                }
                NavigationLink {
                    DownloadsView(showsDoneButton: false).kagiEnvironment()
                } label: {
                    Label("Downloads and installation history", systemImage: "arrow.down.circle")
                }
            }
        }
        .navigationTitle("On-Device")
    }
}
