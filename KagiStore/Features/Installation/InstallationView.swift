//
//  InstallationView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// A practical installation hub. The authenticated RemotePairing install
/// transport is implemented, but availability depends on Apple's Network
/// Extension entitlement/profile and the provider being embedded.
struct InstallationView: View {
    @EnvironmentObject private var downloadStore: DownloadStore

    private var activeCount: Int {
        downloadStore.items.filter { $0.state.isActive }.count
    }

    private var failedCount: Int {
        downloadStore.items.filter {
            if case .failed = $0.state { return true }
            return false
        }.count
    }

    private var completedCount: Int {
        downloadStore.items.filter {
            if case .finished = $0.state { return true }
            return false
        }.count
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 0) {
                        metric("Active", value: activeCount, symbol: "arrow.down.circle")
                        Spacer(minLength: 8)
                        metric("Failed", value: failedCount, symbol: "exclamationmark.circle")
                        Spacer(minLength: 8)
                        metric("Completed", value: completedCount, symbol: "checkmark.circle")
                    }
                    .padding(.vertical, 4)
                    Text(
                        "Completed reflects the package, export, or OTA handoff outcome recorded by KagiStore. It is not confirmation that an app is installed on a device."
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                } header: {
                    Text("Activity overview")
                }

                Section {
                    FixConnectionEntryRow()
                } header: {
                    Text("Before you install")
                } footer: {
                    Text(
                        "If a handoff or signing operation fails, run the connection check first: it measures network-path availability, stored pairing-record state, the local UDP responder self-test and the Anisette endpoint. It does not verify a remote device connection."
                    )
                }

                FirstInstallationSection()

                InstallRoutePlanSection()

                InstallOperationSection()

                DevicePresenceSection()

                SignerHandoffSection()

                LiveContainerHandoffSection()

                InstallTargetSection()

                Section("Continue") {
                    NavigationLink {
                        DownloadsView(showsDoneButton: false)
                            .kagiEnvironment()
                    } label: {
                        Label("Downloads and installation history", systemImage: "arrow.down.circle")
                    }
                    NavigationLink {
                        DevicesView()
                            .kagiEnvironment()
                    } label: {
                        Label("Device Center", systemImage: "iphone.gen3")
                    }
                    NavigationLink {
                        SigningModeView()
                            .kagiEnvironment()
                    } label: {
                        Label("Signing Studio", systemImage: "signature")
                    }
                    NavigationLink {
                        UpdatesView()
                            .kagiEnvironment()
                    } label: {
                        Label("Review available updates", systemImage: "arrow.triangle.2.circlepath")
                    }
                }

                Section("Available delivery methods") {
                    Label("Signed IPA export", systemImage: "square.and.arrow.up")
                        .font(.subheadline.weight(.medium))
                    Text("Creates a verified copy in the Files-visible Exports folder. You choose what to do with that file.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Label("OTA handoff", systemImage: "dot.radiowaves.up.forward")
                        .font(.subheadline.weight(.medium))
                    Text(
                        "KagiStore can open an iOS install handoff for the signed package. iOS accepting that handoff does not confirm installation."
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    Label("Authenticated device installation", systemImage: "cable.connector")
                        .font(.subheadline.weight(.medium))
                    Text(
                        RemotePairingPacketTunnelController.providerExtensionIsEmbedded
                            ? "The RemotePairing Packet Tunnel transport is included. Direct installation becomes available only when the signed app has Apple's required Network Extension entitlement and provisioning profile, a trusted pairing record, and a live authenticated route."
                            : "The RemotePairing transport source is implemented, but its Packet Tunnel Provider is not embedded in this build. OTA handoff and verified IPA export remain available."
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Installation")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func metric(_ title: LocalizedStringKey, value: Int, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(title, systemImage: symbol)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value.formatted())
                .font(.title2.weight(.semibold).monospacedDigit())
        }
        .accessibilityElement(children: .combine)
    }
}
