//
//  DevicesView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Device management entry point. Pairing records are the currently supported
/// local device capability; Apple Developer Portal registration remains gated
/// until authenticated Apple session credentials are available.
struct DevicesView: View {
    @EnvironmentObject private var pairingStore: PairingStore
    @EnvironmentObject private var downloadStore: DownloadStore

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
                capabilityRow("Discovery", state: capabilityAssessment.discovery)
                capabilityRow("Device identity", state: capabilityAssessment.identity)
                capabilityRow("Pairing credential", state: capabilityAssessment.pairingRecord)
                capabilityRow("Authenticated transport", state: capabilityAssessment.authenticatedTransport)
                capabilityRow("Session", state: capabilityAssessment.authenticatedSession)
                capabilityRow("Device authorization", state: capabilityAssessment.deviceAuthorization)
                capabilityRow("Installation", state: capabilityAssessment.installation)
            } header: {
                Text("Connection readiness")
            } footer: {
                Text("These states are deliberately separate. Discovery and stored pairing data are not authenticated pairing, device authorization, installation capability, or an install result. Use the Pairing records page to scan or manage credentials; OTA and signed export remain distinct handoff options.")
            }

            Section {
                let activeCount = downloadStore.items.filter { isInProgress($0.state) }.count
                Label(
                    activeCount == 0
                        ? "No active installation or download jobs"
                        : "\(activeCount) active installation/download job(s)",
                    systemImage: activeCount == 0 ? "checkmark.circle" : "arrow.down.circle")
                Text("Installation history is shared with the Downloads queue. Export and OTA handoff outcomes are recorded separately and are not proof that the app is installed on a device.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                NavigationLink("Open installation activity and history") {
                    DownloadsView()
                }
            } header: {
                Text("Installation activity")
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

    private var capabilityAssessment: DeviceCapabilityAssessment {
        DeviceCapabilityAssessment(
            runtime: .current,
            evidence: DeviceCapabilityEvidence(
                pairingRecordAvailable: !pairingStore.records.isEmpty,
                transportConfigured: false))
    }

    private func isInProgress(_ state: DownloadState) -> Bool {
        switch state {
        case .queued, .running, .paused, .verifying: true
        case .finished, .failed, .cancelled: false
        }
    }

    private func capabilityRow(
        _ title: LocalizedStringKey,
        state: DeviceCapabilityState
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(state.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(stateColor(for: state))
            }
            Text(state.detail)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private func stateColor(for state: DeviceCapabilityState) -> Color {
        switch state {
        case .ready:
            Theme.success
        case .requiresPairing, .requiresAuthorization, .discoveredUnverified, .failed:
            Theme.warning
        case .unsupported, .unavailable, .temporarilyUnavailable, .credentialStored, .configured:
            .secondary
        }
    }
}
