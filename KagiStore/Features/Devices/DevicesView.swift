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
    @State private var authenticatedDeviceUDID: String?
    @State private var negotiatedDeviceCapabilities: DeviceLinkCapabilities = []

    var body: some View {
        List {
            Section {
                NavigationLink {
                    AnyView(PairingView())
                        .kagiEnvironment()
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
                if pairingStore.deviceRegistry.devices.isEmpty {
                    Label(
                        "No devices yet. Importing a pairing record adds the device it belongs to.",
                        systemImage: "iphone.slash"
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                } else {
                    ForEach(pairingStore.deviceRegistry.devices) { device in
                        deviceRow(device)
                    }
                }
                if let notice = pairingStore.deviceNotice {
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(Theme.warning)
                }
                ForEach(pairingStore.recordsNeedingAttention) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        Label("This pairing record cannot support a session", systemImage: "exclamationmark.triangle")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.warning)
                        Text(entry.issues.map(\.description).joined(separator: " "))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Text("The file was kept so nothing is lost. Re-import a record exported from the device to replace it.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            } header: {
                Text("Devices")
            } footer: {
                Text(
                    "A device appears here once a pairing credential is stored for it, and stays listed after its last credential is deleted so the loss is visible. These labels describe stored credentials and past attempts; none of them is an open session."
                )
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
                Text(
                    "These states are deliberately separate. Discovery and stored pairing data are not authenticated pairing, device authorization, installation capability, or an install result. Use the Pairing records page to scan or manage credentials; OTA and signed export remain distinct handoff options."
                )
            }

            Section {
                let activeCount = downloadStore.items.filter { isInProgress($0.state) }.count
                Label(
                    activeCount == 0
                        ? "No active installation or download jobs"
                        : "\(activeCount) active installation/download job(s)",
                    systemImage: activeCount == 0 ? "checkmark.circle" : "arrow.down.circle")
                Text(
                    "Installation history is shared with the Downloads queue. Export and OTA handoff outcomes are recorded separately and are not proof that the app is installed on a device."
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
                NavigationLink("Open installation activity and history") {
                    DownloadsView(showsDoneButton: false)
                        .kagiEnvironment()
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
                        if isRegisteringDevice { ProgressView("Registering…") } else { Text("Register development device with Apple") }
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
                Text(
                    "Uses Apple's documented App Store Connect Devices API with the API key configured in Settings. The UDID is user-supplied; KagiStore does not infer it from Bonjour or a pairing record. Registration may consume one of the team's device slots and does not create a provisioning profile, sign an app, install it, or confirm device connectivity."
                )
            }
        }
        .navigationTitle("Devices")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            hasAppStoreConnectKey = (try? AppStoreConnectAPIKeyVault(vault: environment.credentialVault).load()) != nil
            Task { await refreshProviderEvidence() }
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
            Text(
                "Apple may count a newly registered UDID against the team's device limit. This does not install an app or generate a provisioning profile."
            )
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

    @MainActor
    private func refreshProviderEvidence() async {
        do {
            let controller = RemotePairingPacketTunnelController()
            guard try await controller.providerStatus() == "connected" else {
                authenticatedDeviceUDID = nil
                negotiatedDeviceCapabilities = []
                return
            }
            authenticatedDeviceUDID = try await controller.activeDeviceUDID()
            negotiatedDeviceCapabilities = try await controller.providerCapabilities()
        } catch {
            authenticatedDeviceUDID = nil
            negotiatedDeviceCapabilities = []
        }
    }

    private var capabilityAssessment: DeviceCapabilityAssessment {
        let authenticated = authenticatedDeviceUDID != nil
        let installAvailable = negotiatedDeviceCapabilities.contains(.installPackage)
        let matchingCredential =
            authenticatedDeviceUDID.map { identifier in
                pairingStore.records.contains {
                    $0.deviceUDID.caseInsensitiveCompare(identifier) == .orderedSame
                }
            } ?? !pairingStore.records.isEmpty
        return DeviceCapabilityAssessment(
            runtime: .current,
            evidence: DeviceCapabilityEvidence(
                endpointDiscovered: authenticated,
                pairingRecordAvailable: matchingCredential,
                transportConfigured: RemotePairingPacketTunnelController.providerExtensionIsEmbedded,
                peerIdentityVerified: authenticated,
                sessionAuthenticated: authenticated,
                deviceAuthorized: installAvailable,
                installCapabilityNegotiated: authenticated ? installAvailable : nil))
    }

    /// One device, as the store knows it.
    ///
    /// The wording is deliberately careful: "credential held" is not "connected", and
    /// "used before" is not "connected now".
    @ViewBuilder
    private func deviceRow(_ device: DeviceRegistry.Device) -> some View {
        Button {
            pairingStore.selectDevice(id: device.id)
        } label: {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(device.name)
                        .foregroundStyle(.primary)
                    Text(detail(for: device))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(stateTitle(for: device))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(stateColor(for: device))
                if pairingStore.deviceRegistry.activeID == device.id {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Theme.accent)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            "\(device.name), \(stateTitle(for: device)). \(detail(for: device))"
        )
        .accessibilityAddTraits(
            pairingStore.deviceRegistry.activeID == device.id ? [.isSelected] : [])
    }

    private func stateTitle(for device: DeviceRegistry.Device) -> String {
        switch device.credentialState {
        case .credentialMissing: "Needs credential"
        case .credentialHeld: device.hasEverConnected ? "Used before" : "Credential held"
        }
    }

    private func stateColor(for device: DeviceRegistry.Device) -> Color {
        switch device.credentialState {
        case .credentialMissing: Theme.warning
        case .credentialHeld: device.hasEverConnected ? Theme.success : .secondary
        }
    }

    private func detail(for device: DeviceRegistry.Device) -> String {
        let transport = device.transport == .lockdown ? "Lockdown record" : "RemotePairing identity"
        var parts = [transport, device.identifier]
        if let last = device.lastSuccessfulConnection {
            parts.append("last confirmed \(last.formatted(date: .abbreviated, time: .shortened))")
        }
        return parts.joined(separator: " · ")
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
