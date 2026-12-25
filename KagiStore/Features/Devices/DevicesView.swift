//
//  DevicesView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Device management entry point. Pairing records support local discovery and
/// Apple App Store Connect Team API credentials support development-device
/// registration. Neither capability implies direct installation.
struct DevicesView: View {
    @EnvironmentObject private var pairingStore: PairingStore
    @EnvironmentObject private var downloadStore: DownloadStore
    @EnvironmentObject private var environment: AppEnvironment
    @State private var registrationUDID = ""
    @State private var registrationName = ""
    @State private var hasAppStoreConnectKey = false
    @State private var isRegisteringDevice = false
    @State private var showingRegistrationConfirmation = false
    @State private var registrationStatus: String?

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
                    DownloadsView(showsDoneButton: false)
                }
            } header: {
                Text("Installation activity")
            }

            Section {
                TextField("Device UDID", text: $registrationUDID)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                TextField("Device name", text: $registrationName)
                    .textContentType(.name)
                if hasAppStoreConnectKey {
                    Button {
                        showingRegistrationConfirmation = true
                    } label: {
                        if isRegisteringDevice { ProgressView("Registering…") }
                        else { Text("Register development device with Apple") }
                    }
                    .disabled(isRegisteringDevice || registrationUDID.isEmpty || registrationName.isEmpty)
                } else {
                    Label("Configure an App Store Connect API key in Settings first.", systemImage: "key")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if let registrationStatus {
                    Text(registrationStatus)
                        .font(.footnote)
                        .foregroundStyle(registrationStatus.hasPrefix("Registered") ? Theme.success : Theme.warning)
                }
            } header: {
                Text("Apple development-device registration")
            } footer: {
                Text("Uses Apple's documented App Store Connect Devices API with the API key configured in Settings. The UDID is user-supplied; KagiStore does not infer it from Bonjour or a pairing record. Registration may consume one of the team's device slots and does not create a provisioning profile, sign an app, install it, or confirm device connectivity.")
            }
        }
        .navigationTitle("Devices")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            hasAppStoreConnectKey = (try? AppStoreConnectAPIKeyVault(vault: environment.credentialVault).load()) != nil
        }
        .confirmationDialog(
            "Register this development device with Apple?",
            isPresented: $showingRegistrationConfirmation,
            titleVisibility: .visible
        ) {
            Button("Register device", role: .destructive) {
                Task { await registerDevice() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Apple may count a newly registered UDID against the team's device limit. This does not install an app or generate a provisioning profile.")
        }
    }

    @MainActor
    private func registerDevice() async {
        isRegisteringDevice = true
        defer { isRegisteringDevice = false }
        do {
            let apiKey = try AppStoreConnectAPIKeyVault(vault: environment.credentialVault).load()
            let device = try await AppStoreConnectAPI(apiKey: apiKey).registerDevice(
                udid: registrationUDID, name: registrationName)
            registrationStatus = "Registered or already present: \(device.name) (\(device.id))."
        } catch {
            registrationStatus = error.localizedDescription
        }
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
