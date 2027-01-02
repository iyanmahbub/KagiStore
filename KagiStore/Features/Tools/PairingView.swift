//
//  PairingView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import UIKit
import Darwin
import UniformTypeIdentifiers
import KagiStoreKit

/// Pairing records: list, import, export, and connection status.
struct PairingView: View {
    @EnvironmentObject private var store: PairingStore
    @EnvironmentObject private var environment: AppEnvironment

    @State private var showImporter = false
    @State private var selectedRecord: PairingRecord?
    @State private var pendingRemovals: [PairingRemovalCandidate] = []
    @State private var exportPayload: String?
    @State private var exportName = ""
    @State private var showExport = false
    @State private var discoveryService = DeviceDiscoveryService()
    @State private var nearbyDevices: [DiscoveredDevice] = []
    @State private var isDiscovering = false
    @State private var discoveryError: String?
    @State private var trustCandidate: DiscoveredDevice?
    @State private var selfPairingHost: RemotePairingSelfPairingHost?
    @State private var selfPairingCode: String?
    @State private var selfPairingStatus: String?
    @State private var pendingSelfPairingDeviceUDID: String?
    @State private var isConnectingSelfPairing = false
    @State private var pairingPictureInPicture: RemotePairingPairingPictureInPicture?
    @State private var pairingKeepAlive = PairingKeepAlive()

    private var pairingGuideSection: some View {
        Section("Pairing guide") {
            Label("Pairing record setup", systemImage: "lock.shield")
                .font(.headline)
            Text(
                "KagiStore implements a computer-free RemotePairing host for iOS 27 and later. Settings interoperability and background hand-off still require physical-device verification. On earlier systems, import a RemotePairing file created by a supported host. Pairing records and authenticated peer keys are stored in the device-only Keychain."
            )
            .font(.footnote)
            Label("1. Start computer-free pairing or import a pairing file", systemImage: "1.circle")
            Label("2. Complete the device's pairing-code exchange", systemImage: "2.circle")
            Label("3. Authenticate a device session before operations", systemImage: "3.circle")
            Text(
                "The authenticated RemotePairing protocol, QUIC packet route, Packet Tunnel Provider target, shared Keychain credential handoff, and app-managed connection flow are implemented. Direct installation still requires Apple to grant the Network Extension entitlement and a signed provisioning profile. Discovery results remain untrusted until a peer key is independently verified and pinned. Use OTA handoff or IPA export if iOS rejects the provider configuration."
            )
            .font(.footnote)
            .foregroundStyle(.secondary)
            // The guide is where the four connection routes are written
            // out; a second copy here would drift from the site.
            if let loopbackGuide = PublishedGuides.loopbackURL {
                Link(destination: loopbackGuide) {
                    Label("Connection routes and the loopback bridge", systemImage: "book")
                        .font(.footnote)
                }
                .accessibilityIdentifier("pairing.guide.loopback")
            }
        }

    }

    private var selfPairingSection: some View {
        Section("Computer-free pairing") {
            if #available(iOS 27.0, *) {
                if selfPairingHost == nil {
                    Button {
                        Task { await startSelfPairing() }
                    } label: {
                        Label("Start pairing with this iPhone", systemImage: "iphone.and.arrow.forward")
                    }
                    if pendingSelfPairingDeviceUDID != nil {
                        Button {
                            Task { await retrySelfPairingConnection() }
                        } label: {
                            Label(
                                isConnectingSelfPairing ? "Reconnecting…" : "Retry connection to paired device",
                                systemImage: "arrow.clockwise"
                            )
                        }
                        .disabled(isConnectingSelfPairing)
                    }
                } else {
                    Label("Pairing host lifecycle", systemImage: "dot.radiowaves.left.and.right")
                        .foregroundStyle(.secondary)
                    if let selfPairingCode, !selfPairingCode.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Enter this code in Settings")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(selfPairingCode)
                                .font(.system(size: 34, weight: .semibold, design: .rounded).monospacedDigit())
                                .textSelection(.enabled)
                                .accessibilityIdentifier("pairing.self.code")
                        }
                    } else {
                        Text("Waiting for the device to choose “Pair with KagiStore” in Settings…")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Button {
                        pairingPictureInPicture?.requestStart()
                    } label: {
                        Label("Show pairing code over Settings", systemImage: "pip")
                    }
                    .disabled(pairingPictureInPicture == nil)
                    Button("Stop pairing", role: .cancel) {
                        stopSelfPairing()
                    }
                }
                if let selfPairingStatus {
                    Text(selfPairingStatus)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Text(
                    "Picture-in-Picture can keep the pairing code visible over Settings. iOS still controls background network scheduling; keep both devices awake and treat automatic hand-off as unverified until tested on a physical iOS 27 device."
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
            } else {
                Text(
                    "Computer-free pairing requires iOS 27 or later on the device initiating pairing. On earlier iOS versions, import a RemotePairing file created by a supported host."
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
        }
    }

    private var nearbyServicesSection: some View {
        Section("Nearby RemotePairing services") {
            Button {
                Task { await discoverDevices() }
            } label: {
                Label(isDiscovering ? "Scanning local network…" : "Scan local network", systemImage: "dot.radiowaves.left.and.right")
            }
            .disabled(isDiscovering)
            if isDiscovering {
                Button("Cancel scan", role: .cancel) {
                    discoveryService.cancel()
                }
            }
            if let discoveryError {
                Text(discoveryError)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(nearbyDevices) { device in
                Button {
                    trustCandidate = device
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(device.serviceName)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        Text("\(device.serviceType) · \(device.domain) · unverified advertisement")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Label(
                            device.authTag == nil
                                ? "No authentication tag advertised"
                                : "Authentication tag advertised",
                            systemImage: device.authTag == nil ? "questionmark.circle" : "checkmark.seal"
                        )
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        Text("Review peer identity and add a manually verified trust pin")
                            .font(.caption2)
                            .foregroundStyle(.tint)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Text(
                "Bonjour discovery only observes a network advertisement. Verify the device through Apple pairing before trusting its identity."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }

    }

    private var savedRecordsSection: some View {
        Section {
            if store.records.isEmpty {
                ContentUnavailableView(
                    "No pairing records",
                    systemImage: "cable.connector",
                    description: Text(
                        "Import a pairing record produced by a supported host. Importing a file does not connect to or authenticate the device."
                    ))
            } else {
                ForEach(store.records) { record in
                    PairingRow(record: record)
                        .contentShape(Rectangle())
                        .onTapGesture { selectedRecord = record }
                        .contextMenu {
                            Button("Export pairing file…", systemImage: "square.and.arrow.up") {
                                exportPayload(record)
                            }
                            Button("Use as preferred", systemImage: "star") {
                                store.setPreferred(record)
                            }
                        }
                }
                .onDelete { offsets in
                    pendingRemovals = offsets.sorted().map { offset in
                        let record = store.records[offset]
                        return PairingRemovalCandidate(
                            id: record.id, deviceName: record.deviceName)
                    }
                }
            }
            Button("Export pairing file…") {
                exportPayload(store.records.first)
            }
            .disabled(store.records.isEmpty)
        } header: {
            Text("Saved pairing records")
        } footer: {
            Text("Pairing records contain device secrets. Share them only with devices you trust.")
        }
    }

    var body: some View {
        ZStack {
            screenBackground()
            List {
                pairingGuideSection

                selfPairingSection

                nearbyServicesSection

                LoopbackVPNSection()

                savedRecordsSection
            }
        }
        .navigationTitle("Pairing")
        .navigationBarTitleDisplayMode(.inline)
        .task { await store.reload() }
        .onDisappear { stopSelfPairing() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showImporter = true
                } label: {
                    Label("Import", systemImage: "square.and.arrow.down")
                }
            }
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.data],
            allowsMultipleSelection: false
        ) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            store.importFrom(url)
        }
        .sheet(item: $selectedRecord) { record in
            PairingDetailSheet(
                record: record, store: store,
                vault: environment.credentialVault,
                downloadStore: environment.downloadStore)
        }
        .sheet(item: $trustCandidate) { device in
            RemotePairingTrustConfirmationSheet(
                device: device,
                records: store.records,
                vault: environment.credentialVault
            )
        }
        .sheet(
            isPresented: Binding(
                get: { exportPayload != nil },
                set: { if !$0 { exportPayload = nil } }
            )
        ) {
            if let exportPayload {
                PairingExportSheet(payload: exportPayload, fileName: exportName)
            }
        }
        .alert(
            "Pairing record",
            isPresented: Binding(
                get: { store.errorMessage != nil },
                set: { if !$0 { store.errorMessage = nil } }
            )
        ) {
            Button("OK") { store.errorMessage = nil }
        } message: {
            Text(store.errorMessage ?? "The pairing operation could not be completed.")
        }
        .confirmationDialog(
            Text(
                pendingRemovals.isEmpty
                    ? "Replace the saved pairing credential?"
                    : "Remove saved pairing credential(s)?"),
            isPresented: Binding(
                get: { !pendingRemovals.isEmpty || store.pendingReplacement != nil },
                set: {
                    if !$0 {
                        pendingRemovals = []
                        if store.pendingReplacement?.originDescription == "Computer-free RemotePairing Pair-Setup" {
                            pendingSelfPairingDeviceUDID = nil
                        }
                        store.cancelReplacement()
                    }
                }
            ),
            titleVisibility: .visible
        ) {
            if !pendingRemovals.isEmpty {
                Button(
                    pendingRemovals.count == 1 ? "Remove credential" : "Remove credentials",
                    role: .destructive
                ) {
                    for candidate in pendingRemovals {
                        store.remove(id: candidate.id)
                    }
                    pendingRemovals = []
                }
                Button("Keep credentials", role: .cancel) {
                    pendingRemovals = []
                }
            } else {
                Button("Replace credential", role: .destructive) {
                    store.confirmReplacement()
                    if store.pendingReplacement == nil,
                        store.errorMessage == nil,
                        let deviceUDID = pendingSelfPairingDeviceUDID
                    {
                        Task { @MainActor in
                            await connectSavedSelfPairing(deviceUDID: deviceUDID)
                        }
                    }
                }
                Button("Keep existing", role: .cancel) {
                    store.cancelReplacement()
                }
            }
        } message: {
            if !pendingRemovals.isEmpty {
                Text(removalConfirmationMessage)
            } else if let candidate = store.pendingReplacement {
                if candidate.originDescription == "Computer-free RemotePairing Pair-Setup" {
                    Text(
                        "A new authenticated Pair-Setup credential is available for "
                            + "\(candidate.deviceName). Confirming replaces its saved host record and the peer trust pin derived from the new signed M5 identity."
                    )
                } else {
                    Text(
                        "A different credential for this same imported identity is already stored for "
                            + "\(candidate.deviceName). Replacement affects only this credential; "
                            + "it does not verify or revoke device trust.")
                }
            } else {
                Text("The existing credential will remain unchanged unless replacement is confirmed.")
            }
        }
    }

    private var removalConfirmationMessage: String {
        let names = pendingRemovals.map(\.deviceName).joined(separator: ", ")
        return
            "Remove the saved credential for \(names)? This removes only local Keychain pairing data; Library and installation history are unchanged."
    }

    @MainActor
    private func startSelfPairing() async {
        guard selfPairingHost == nil else { return }
        selfPairingStatus = nil
        selfPairingCode = nil
        do {
            // Each new Settings Pair-Setup gets a fresh host key and
            // identifier; only the install-scoped advertisement IRK is retained.
            let identity = try await store.makeSelfPairingHostIdentity(
                name: "KagiStore",
                model: PairingHardwareModel.identifier)
            let host = RemotePairingSelfPairingHost(
                identity: identity,
                onCodeIssued: { code in
                    Task { @MainActor in
                        if code.isEmpty {
                            selfPairingCode = nil
                            selfPairingStatus = "That code was not accepted. Start pairing again in Settings to request a new code."
                            pairingPictureInPicture?.update(
                                detail: "The previous code was rejected. Request a new code in Settings.", code: nil)
                        } else {
                            selfPairingCode = code
                            selfPairingStatus = "Enter the six-digit code in the device's Settings pairing prompt."
                            pairingPictureInPicture?.update(detail: "Enter this six-digit code in Settings.", code: code)
                        }
                    }
                },
                onCompleted: { result in
                    Task { @MainActor in
                        selfPairingHost?.stop()
                        pairingKeepAlive.stop()
                        selfPairingHost = nil
                        pairingPictureInPicture?.stop()
                        pairingPictureInPicture = nil
                        selfPairingCode = nil
                        switch result {
                        case .success(let pairingResult):
                            if store.storeSelfPairing(pairingResult) {
                                if let storageNotice = store.errorMessage {
                                    // The host credential is retained locally, but
                                    // direct transport must not be attempted when the
                                    // extension cannot read the shared Keychain group.
                                    selfPairingStatus = storageNotice
                                    pendingSelfPairingDeviceUDID = pairingResult.pairingRecord.deviceUDID
                                    return
                                }
                                selfPairingStatus = "Pairing saved securely. Finding the paired device service…"
                                Task { @MainActor in
                                    await connectAfterSelfPairing(pairingResult)
                                }
                            } else if store.pendingReplacement?.originDescription == "Computer-free RemotePairing Pair-Setup" {
                                selfPairingStatus =
                                    "A new authenticated pairing is ready. Confirm replacement of the saved host credential and peer trust before reconnecting."
                                pendingSelfPairingDeviceUDID = pairingResult.pairingRecord.deviceUDID
                            } else {
                                selfPairingStatus = store.errorMessage ?? "Pairing completed, but the credential could not be saved."
                            }
                        case .failure(let error):
                            selfPairingStatus = error.localizedDescription
                        }
                    }
                },
                onStatus: { message in
                    Task { @MainActor in
                        selfPairingStatus = message
                    }
                })
            try host.start()
            selfPairingHost = host
            pairingKeepAlive.start()
            let pictureInPicture = RemotePairingPairingPictureInPicture()
            pictureInPicture.onStatus = { status in
                selfPairingStatus = status
            }
            pictureInPicture.start()
            pairingPictureInPicture = pictureInPicture
            selfPairingStatus =
                "Pairable host is starting. Waiting for Wi-Fi and Bonjour registration. You can show the pairing card over Settings with Picture-in-Picture."
        } catch {
            selfPairingStatus = error.localizedDescription
        }
    }

    @MainActor
    private func connectAfterSelfPairing(
        _ result: RemotePairingPairSetupSession.Result
    ) async {
        pendingSelfPairingDeviceUDID = result.pairingRecord.deviceUDID
        await connectSavedSelfPairing(deviceUDID: result.pairingRecord.deviceUDID)
    }

    @MainActor
    private func retrySelfPairingConnection() async {
        guard let deviceUDID = pendingSelfPairingDeviceUDID else { return }
        await connectSavedSelfPairing(deviceUDID: deviceUDID)
    }

    /// Reconnects from the persisted host credential and authenticated peer pin.
    /// A failed Bonjour scan never requires repeating Pair-Setup or replacing keys.
    @MainActor
    private func connectSavedSelfPairing(deviceUDID: String) async {
        guard !isConnectingSelfPairing else { return }
        guard
            let record = store.records.first(where: {
                $0.deviceUDID.caseInsensitiveCompare(deviceUDID) == .orderedSame
                    && $0.format == .remotePairing
                    && $0.identityKind == .deviceIdentifier
            })
        else {
            selfPairingStatus = "The saved RemotePairing credential could not be found. Pair again or import the correct credential."
            return
        }

        isConnectingSelfPairing = true
        defer { isConnectingSelfPairing = false }
        do {
            let trustStore = RemotePairingPeerTrustStore(vault: environment.credentialVault)
            let trustPin = try trustStore.load(deviceUDID: record.deviceUDID)
            selfPairingStatus = "Pairing saved. Waiting for the paired device's Bonjour service…"
            let device = try await discoverPairedDeviceWithRetry(
                pairingRecord: record)
            selfPairingStatus = "Paired device found. Authenticating its RemotePairing session…"
            try await RemotePairingPacketTunnelController().start(
                device: device,
                pairingRecord: record,
                trustPin: trustPin,
                vault: environment.credentialVault)
            pendingSelfPairingDeviceUDID = nil
            selfPairingStatus = "Pairing and authenticated device connection completed."
        } catch {
            switch RemotePairingTransportFailure.code(for: error) {
            case .pairingRejected:
                selfPairingStatus =
                    "The device explicitly rejected this saved pairing. Start a new computer-free Pair-Setup in Settings; the old credential remains stored until you replace it."
            case .peerIdentityMismatch, .peerAuthenticationFailed:
                selfPairingStatus =
                    "The discovered device did not prove the Pair-Setup identity. Connection was refused; verify the device and trust state before retrying."
            case .protocolFailure:
                selfPairingStatus = "The authenticated device protocol could not complete: " + error.localizedDescription
            case nil:
                selfPairingStatus =
                    "Pairing was saved securely, but the device connection could not complete. Retry after checking both devices are awake and on the same local network: "
                    + error.localizedDescription
            }
        }
    }

    /// Retries only transient Bonjour absence/failure after Pair-Setup.
    /// It never probes guessed ports and never repeats Pair-Setup or changes
    /// the saved peer identity. Ambiguous or malformed identity results fail closed.
    @MainActor
    private func discoverPairedDeviceWithRetry(
        pairingRecord: PairingRecord
    ) async throws -> DiscoveredDevice {
        let backoffNanoseconds: [UInt64] = [0, 1_000_000_000, 2_000_000_000, 4_000_000_000]
        var lastTransientError: DeviceDiscoveryError = .peerNotFound

        for (attempt, delay) in backoffNanoseconds.enumerated() {
            try Task.checkCancellation()
            if delay > 0 {
                try await Task.sleep(nanoseconds: delay)
            }
            do {
                return try await discoveryService.discover(
                    pairingRecord: pairingRecord,
                    timeout: attempt == 0 ? 5 : 7)
            } catch DeviceDiscoveryError.peerNotFound {
                lastTransientError = .peerNotFound
            } catch DeviceDiscoveryError.failed {
                lastTransientError = .failed
            }
        }
        throw lastTransientError
    }

    @MainActor
    private func stopSelfPairing() {
        pairingKeepAlive.stop()
        selfPairingHost?.stop()
        selfPairingHost = nil
        pairingPictureInPicture?.stop()
        pairingPictureInPicture = nil
        selfPairingCode = nil
    }

    @MainActor
    private func discoverDevices() async {
        guard !isDiscovering else { return }
        isDiscovering = true
        nearbyDevices = []
        discoveryError = nil
        defer { isDiscovering = false }
        do {
            nearbyDevices = try await discoveryService.discover()
            if nearbyDevices.isEmpty {
                discoveryError =
                    "No RemotePairing advertisements were found. Confirm the device is on the same local network and has its supported pairing service enabled."
            }
        } catch is CancellationError {
            discoveryError = "The local-network scan was cancelled."
        } catch {
            discoveryError = error.localizedDescription
        }
    }

    private func exportPayload(_ record: PairingRecord?) {
        guard let record, let data = store.exportData(record) else { return }
        exportName = record.exportFileName
        exportPayload = data.base64EncodedString()
    }
}

/// Returns the concrete hardware identifier (for example, "iPhone16,2")
/// used by RemotePairing metadata. UIDevice.model is only a generic family
/// label and is not suitable as the protocol's model field.
private enum PairingHardwareModel {
    static var identifier: String {
        var requiredSize = 0
        guard sysctlbyname("hw.machine", nil, &requiredSize, nil, 0) == 0,
            requiredSize > 1
        else {
            return UIDevice.current.model
        }

        var machine = [CChar](repeating: 0, count: requiredSize)
        let status = machine.withUnsafeMutableBufferPointer { buffer in
            sysctlbyname("hw.machine", buffer.baseAddress, &requiredSize, nil, 0)
        }
        guard status == 0, let terminator = machine.firstIndex(of: 0), terminator > 0 else {
            return UIDevice.current.model
        }
        return String(decoding: machine[..<terminator].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}

/// Collects a peer key through an independent trusted channel and requires
/// the complete SHA-256 fingerprint before storing it. Bonjour metadata is
/// never used as the source of the key or identity.
private struct RemotePairingTrustConfirmationSheet: View {
    let device: DiscoveredDevice
    let records: [PairingRecord]
    let vault: CredentialVault

    @Environment(\.dismiss) private var dismiss
    @State private var selectedRecordID = ""
    @State private var peerIdentifier = ""
    @State private var deviceUDID = ""
    @State private var publicKeyBase64 = ""
    @State private var typedFingerprint = ""
    @State private var displayedFingerprint: String?
    @State private var errorMessage: String?
    @State private var saved = false
    @State private var isConnecting = false
    @State private var connectionStatus: String?

    private var eligibleRecords: [PairingRecord] {
        records.filter {
            $0.format == .remotePairing && $0.identityKind == .deviceIdentifier
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Discovered service") {
                    LabeledContent("Name", value: device.serviceName)
                    LabeledContent("Service", value: device.serviceType)
                    Text("This Bonjour result is only a network locator. It does not authenticate the peer.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("Host pairing record") {
                    if eligibleRecords.isEmpty {
                        ContentUnavailableView(
                            "No compatible RemotePairing record",
                            systemImage: "lock.slash",
                            description: Text(
                                "Import a RemotePairing record that includes a paired device identifier before creating a trust pin.")
                        )
                    } else {
                        Picker("Pairing record", selection: $selectedRecordID) {
                            ForEach(eligibleRecords) { record in
                                Text("\(record.deviceName) · \(record.deviceUDID)")
                                    .tag(record.id)
                            }
                        }
                    }
                }
                Section("Peer identity from an independent trusted channel") {
                    TextField("Device UDID", text: $deviceUDID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Peer identifier", text: $peerIdentifier)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("32-byte Ed25519 public key (Base64)", text: $publicKeyBase64, axis: .vertical)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .lineLimit(2...4)
                    Button("Calculate fingerprint") {
                        calculateFingerprint()
                    }
                    .disabled(publicKeyBase64.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if let displayedFingerprint {
                        Text(displayedFingerprint)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                        TextField("Type the complete fingerprint to confirm", text: $typedFingerprint)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                    }
                    Text(
                        "Obtain the public key and expected fingerprint independently from the device owner or another trusted channel. Never copy them from this Bonjour advertisement."
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
                if saved {
                    Section("Direct device connection") {
                        Button {
                            Task { await startDirectConnection() }
                        } label: {
                            if isConnecting {
                                Label("Connecting…", systemImage: "arrow.triangle.2.circlepath")
                            } else {
                                Label("Connect to this device", systemImage: "network")
                            }
                        }
                        .disabled(isConnecting)
                        Button("Disconnect", role: .destructive) {
                            Task { await stopDirectConnection() }
                        }
                        .disabled(isConnecting)
                        if let connectionStatus {
                            Text(connectionStatus)
                                .font(.footnote)
                                .foregroundStyle(connectionStatus.hasPrefix("Connected") ? Theme.success : Theme.warning)
                        }
                        Text(
                            "KagiStore transfers the selected pairing record and confirmed peer pin to its Packet Tunnel extension through a device-only shared Keychain group. iOS may ask you to approve the VPN configuration. Connection succeeds only after Pair-Verify, CDTunnel, QUIC and RSD checks complete."
                        )
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    }
                }
                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(Theme.warning)
                    }
                }
            }
            .navigationTitle("Verify peer identity")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(saved ? "Saved" : "Save trust pin") {
                        savePin()
                    }
                    .disabled(saved || eligibleRecords.isEmpty || displayedFingerprint == nil)
                }
            }
            .onAppear {
                if selectedRecordID.isEmpty, let first = eligibleRecords.first {
                    selectedRecordID = first.id
                    deviceUDID = first.deviceUDID
                }
            }
            .onChange(of: selectedRecordID) { _, newValue in
                if let record = eligibleRecords.first(where: { $0.id == newValue }) {
                    deviceUDID = record.deviceUDID
                }
            }
        }
        .presentationDetents([.large])
    }

    private func calculateFingerprint() {
        guard let key = Data(base64Encoded: publicKeyBase64.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            errorMessage = "The public key is not valid Base64."
            displayedFingerprint = nil
            return
        }
        do {
            displayedFingerprint = try RemotePairingPeerTrustPin.fingerprint(for: key)
            errorMessage = nil
        } catch {
            displayedFingerprint = nil
            errorMessage = "The public key must be exactly 32 bytes of valid Ed25519 key material."
        }
    }

    @MainActor
    private func startDirectConnection() async {
        guard let record = eligibleRecords.first(where: { $0.id == selectedRecordID }),
            let key = Data(base64Encoded: publicKeyBase64.trimmingCharacters(in: .whitespacesAndNewlines))
        else {
            connectionStatus = "Select a compatible pairing record and valid peer public key."
            return
        }
        isConnecting = true
        connectionStatus = nil
        defer { isConnecting = false }
        do {
            let pin = try RemotePairingPeerTrustPin.confirm(
                deviceUDID: deviceUDID,
                peerIdentifier: peerIdentifier,
                publicKey: key,
                typedFingerprint: typedFingerprint
            )
            try await RemotePairingPacketTunnelController().start(
                device: device,
                pairingRecord: record,
                trustPin: pin,
                vault: vault
            )
            connectionStatus = "Connected. iOS reports the authenticated Packet Tunnel as active."
        } catch {
            connectionStatus = "Connection failed: \(error.localizedDescription)"
        }
    }

    @MainActor
    private func stopDirectConnection() async {
        guard let record = eligibleRecords.first(where: { $0.id == selectedRecordID }) else {
            connectionStatus = "Select the saved pairing record for the device to disconnect."
            return
        }
        do {
            try await RemotePairingPacketTunnelController().stop(
                deviceUDID: record.deviceUDID)
            connectionStatus = "Disconnected. The Packet Tunnel has been asked to stop."
        } catch {
            connectionStatus = "Disconnect failed: \(error.localizedDescription)"
        }
    }

    private func savePin() {
        guard let record = eligibleRecords.first(where: { $0.id == selectedRecordID }),
            let key = Data(base64Encoded: publicKeyBase64.trimmingCharacters(in: .whitespacesAndNewlines))
        else {
            errorMessage = "Select a compatible pairing record and enter a valid public key."
            return
        }
        do {
            let pin = try RemotePairingPeerTrustPin.confirm(
                deviceUDID: deviceUDID,
                peerIdentifier: peerIdentifier,
                publicKey: key,
                typedFingerprint: typedFingerprint
            )
            guard pin.deviceUDID.caseInsensitiveCompare(record.deviceUDID) == .orderedSame else {
                errorMessage = "The peer UDID must match the selected pairing record."
                return
            }
            let localTrustStore = RemotePairingPeerTrustStore(vault: vault)
            let sharedStore = try RemotePairingSharedCredentialStore()
            let previousLocalPin = try? localTrustStore.load(deviceUDID: record.deviceUDID)
            let previousSharedRecord = try? sharedStore.loadPairingRecord(
                deviceUDID: record.deviceUDID)
            let previousSharedPin = try? sharedStore.loadTrustPin(
                deviceUDID: record.deviceUDID)

            // Stage the extension-visible pair first. If the app-local trust
            // write fails, restore the previous shared pair so the UI never
            // reports a failed save while leaving a new provider credential.
            try sharedStore.stage(pairingRecord: record, trustPin: pin)
            do {
                try localTrustStore.save(pin)
            } catch {
                do {
                    if let previousSharedRecord, let previousSharedPin {
                        try sharedStore.stage(
                            pairingRecord: previousSharedRecord,
                            trustPin: previousSharedPin)
                    } else {
                        try sharedStore.remove(deviceUDID: record.deviceUDID)
                    }
                } catch {
                    throw RemotePairingSharedCredentialStore.StoreError.rollbackFailed
                }
                if let previousLocalPin {
                    try localTrustStore.save(previousLocalPin)
                } else {
                    try? localTrustStore.remove(deviceUDID: record.deviceUDID)
                }
                throw error
            }
            saved = true
            errorMessage = nil
        } catch {
            errorMessage = "Trust pin was not saved: \(error.localizedDescription)"
        }
    }
}

private struct PairingRemovalCandidate: Identifiable {
    let id: String
    let deviceName: String
}

private struct PairingRow: View {
    let record: PairingRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: "iphone.gen3")
                    .foregroundStyle(Theme.accent)
                Text(record.deviceName)
                    .font(.subheadline.weight(.medium))
                Spacer()
                StatusPill(
                    text: "credential only",
                    color: Theme.warning)
            }
            Text("\(record.identityKind == .deviceIdentifier ? "device ID" : "host identity") · \(record.format.rawValue) · \(record.tag)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.vertical, 2)
    }
}

private struct PairingDetailSheet: View {
    let record: PairingRecord
    let store: PairingStore
    let vault: CredentialVault
    let downloadStore: DownloadStore

    @State private var trustPin: RemotePairingPeerTrustPin?
    @State private var trustPinError: String?
    @State private var providerStatus = "Checking…"
    @State private var recoveryNotice: String?
    @State private var recoveryOperationID: UUID?
    @State private var recoveryEntry: RemotePairingInstallRecoveryJournal.Entry?
    @State private var recoveryConfirmed = false
    @State private var showInterruptedResolutionConfirmation = false
    @State private var showIPAImporter = false
    @State private var installStatus: String?
    @State private var isInstalling = false
    @State private var installTask: Task<Void, Never>?
    @State private var installProgress: Double?
    @State private var installProgressStage: String?
    @State private var isRefreshingApps = false
    @State private var installedApps: [DeviceAppRecord] = []
    @State private var listingStatus: String?
    @State private var pendingUninstallBundleID: String?
    @State private var showProfileImporter = false
    @State private var isRefreshingProfiles = false
    @State private var deviceProfiles: [RemotePairingProvisioningProfileSummary] = []
    @State private var profileStatus: String?
    @State private var pendingProfileRemoval: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Device") {
                    LabeledContent("Name", value: record.deviceName)
                    LabeledContent(
                        record.identityKind == .deviceIdentifier
                            ? "Record device ID (unverified)"
                            : "RemotePairing host ID (not device UDID)",
                        value: record.deviceUDID)
                    LabeledContent("Tag", value: record.tag)
                    LabeledContent("Format", value: record.format.rawValue)
                    LabeledContent("Created", value: Theme.shortDate(record.createdAt))
                    if let origin = record.originDescription {
                        LabeledContent("Origin", value: origin)
                    }
                }
                Section("Peer trust") {
                    if let trustPin {
                        LabeledContent("Status", value: "User-confirmed peer key")
                        Text(trustPin.fingerprint)
                            .font(.system(.caption2, design: .monospaced))
                            .textSelection(.enabled)
                        LabeledContent("Confirmed", value: trustPin.confirmedAt.formatted(date: .abbreviated, time: .shortened))
                        Button("Remove peer trust pin", role: .destructive) {
                            Task { await revokePeerTrust() }
                        }
                    } else {
                        Text("No user-confirmed peer key is stored for this record.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if let trustPinError {
                        Text(trustPinError)
                            .font(.footnote)
                            .foregroundStyle(Theme.warning)
                    }
                }
                Section("Authenticated connection") {
                    LabeledContent("Provider session", value: providerStatus)
                    if let recoveryNotice {
                        Text(recoveryNotice)
                            .font(.footnote)
                            .foregroundStyle(
                                recoveryNotice.hasPrefix("Last direct install was confirmed")
                                    || recoveryNotice.hasPrefix("Recovered install history confirmed")
                                    ? Theme.success : Theme.warning)
                    }
                    if providerStatus == "connected" {
                        if let recoveryEntry, recoveryEntry.state == "interrupted" {
                            Button("I verified no installation is still running…", role: .destructive) {
                                showInterruptedResolutionConfirmation = true
                            }
                        }
                        Button {
                            Task { await refreshInstalledApps() }
                        } label: {
                            if isRefreshingApps {
                                Label("Refreshing apps…", systemImage: "arrow.clockwise")
                            } else {
                                Label("Refresh installed apps", systemImage: "list.bullet")
                            }
                        }
                        .disabled(isRefreshingApps)
                        if let listingStatus {
                            Text(listingStatus)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        if !recoveryConfirmed,
                            let recoveryEntry,
                            recoveryEntry.state == "installed",
                            let bundleIdentifier = recoveryEntry.bundleIdentifier,
                            let installed = installedApps.first(where: {
                                $0.bundleIdentifier.caseInsensitiveCompare(bundleIdentifier) == .orderedSame
                                    && !$0.versionString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            })
                        {
                            Button("Confirm recovered installation") {
                                Task {
                                    let confirmed = await downloadStore.confirmRecoveredDeviceInstall(
                                        operationID: recoveryEntry.operationID,
                                        deviceUDID: recoveryEntry.deviceUDID,
                                        bundleIdentifier: bundleIdentifier,
                                        version: installed.versionString)
                                    if confirmed {
                                        recoveryConfirmed = true
                                        recoveryNotice = "Recovered install history confirmed by the live device app listing."
                                    } else {
                                        recoveryNotice = "The recovered install could not be matched to a retained interrupted queue job."
                                    }
                                }
                            }
                        }
                        ForEach(installedApps, id: \.bundleIdentifier) { app in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(app.name).font(.subheadline.weight(.medium))
                                Text("\(app.bundleIdentifier) · \(app.versionString)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .contextMenu {
                                Button("Uninstall", role: .destructive) {
                                    pendingUninstallBundleID = app.bundleIdentifier
                                }
                            }
                        }
                        Button {
                            showIPAImporter = true
                        } label: {
                            if isInstalling {
                                Label("Installing…", systemImage: "arrow.down.circle")
                            } else {
                                Label("Install IPA on device…", systemImage: "arrow.down.app")
                            }
                        }
                        .disabled(
                            isInstalling || recoveryEntry?.state == "interrupted"
                        )
                        if recoveryEntry?.state == "interrupted" {
                            Text("Resolve the interrupted operation and verify the device before starting another installation.")
                                .font(.caption)
                                .foregroundStyle(Theme.warning)
                        }
                        if isInstalling {
                            Button("Cancel installation", role: .cancel) {
                                installTask?.cancel()
                            }
                        }
                    } else {
                        Text(
                            "Open Nearby RemotePairing services, verify the peer fingerprint, and connect. The provider must complete Pair-Verify, CDTunnel, QUIC and RSD before iOS reports a connected session."
                        )
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    }
                    if providerStatus != "disconnected" && providerStatus != "Checking…" {
                        Button("Disconnect device tunnel", role: .destructive) {
                            Task { await disconnectProvider() }
                        }
                    }
                    if isInstalling, let installProgress {
                        ProgressView(value: installProgress)
                        Text("\(installProgressStage ?? "Preparing") · \(Int(installProgress * 100))%")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let installStatus {
                        Text(installStatus)
                            .font(.footnote)
                            .foregroundStyle(installStatus.hasPrefix("Installed") ? Theme.success : Theme.warning)
                    }
                    Text(
                        "A connected tunnel is not an installation result. Each IPA is copied into the protected App Group transfer directory, SHA-256 verified by the provider, and sent through InstallationProxy."
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
                Section("Provisioning profiles") {
                    if providerStatus == "connected" {
                        Button {
                            Task { await refreshProvisioningProfiles() }
                        } label: {
                            if isRefreshingProfiles {
                                Label("Loading profiles…", systemImage: "arrow.clockwise")
                            } else {
                                Label("Refresh device profiles", systemImage: "arrow.clockwise")
                            }
                        }
                        .disabled(isRefreshingProfiles)
                        Button {
                            showProfileImporter = true
                        } label: {
                            Label("Install Apple-issued profile…", systemImage: "person.crop.rectangle.stack")
                        }
                        ForEach(deviceProfiles) { profile in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(profile.name)
                                        .font(.subheadline.weight(.medium))
                                    Spacer()
                                    StatusPill(
                                        text: profile.signatureVerified ? "verified" : "unverified",
                                        color: profile.signatureVerified ? Theme.success : Theme.warning)
                                }
                                Text(profile.uuid)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                Text("\(profile.teamName ?? "Unknown team") · expires \(Theme.shortDate(profile.expirationDate))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .contextMenu {
                                Button("Remove profile", role: .destructive) {
                                    pendingProfileRemoval = profile.uuid
                                }
                            }
                        }
                        if let profileStatus {
                            Text(profileStatus)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        Text(
                            "Only CMS-signature-verified, currently valid Apple-issued profiles can be installed. This manages profiles already issued by Apple; it does not renew or create them."
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    } else {
                        Text("Connect the authenticated device tunnel to inspect or manage its provisioning profiles.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Section {
                    Button("Use as preferred") {
                        store.setPreferred(record)
                    }
                } footer: {
                    Text(
                        "Preferred record is a convenience for future authenticated adapters; it does not make this record current or trusted."
                    )
                }
            }
            .navigationTitle(record.deviceName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { selectedDone() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .task {
            loadTrustPin()
            await downloadStore.prepareInstallQueue()
            await refreshProviderStatus()
            await monitorRecoveredInstallation()
        }
        .confirmationDialog(
            "Remove this provisioning profile?",
            isPresented: Binding(
                get: { pendingProfileRemoval != nil },
                set: { if !$0 { pendingProfileRemoval = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Remove profile", role: .destructive) {
                guard let identifier = pendingProfileRemoval else { return }
                pendingProfileRemoval = nil
                Task { await removeProvisioningProfile(identifier: identifier) }
            }
            Button("Cancel", role: .cancel) { pendingProfileRemoval = nil }
        } message: {
            Text(
                "This removes the selected profile from the connected device. It does not revoke the Apple certificate or create a replacement profile."
            )
        }
        .confirmationDialog(
            "Uninstall this app from the device?",
            isPresented: Binding(
                get: { pendingUninstallBundleID != nil },
                set: { if !$0 { pendingUninstallBundleID = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Uninstall", role: .destructive) {
                guard let identifier = pendingUninstallBundleID else { return }
                pendingUninstallBundleID = nil
                Task { await uninstallApp(bundleIdentifier: identifier) }
            }
            Button("Cancel", role: .cancel) { pendingUninstallBundleID = nil }
        } message: {
            Text(pendingUninstallBundleID ?? "The selected application will be removed.")
        }
        .confirmationDialog(
            "Resolve interrupted installation?",
            isPresented: $showInterruptedResolutionConfirmation,
            titleVisibility: .visible
        ) {
            Button("Confirm no installation is running", role: .destructive) {
                Task { await resolveInterruptedInstall() }
            }
            Button("Keep recovery record", role: .cancel) {}
        } message: {
            Text(
                "Only continue after checking the device and confirming that no installation is still running. KagiStore will mark the old operation as abandoned and clean up its staging file. This does not prove whether the app was installed; verify the app before retrying."
            )
        }
        .fileImporter(
            isPresented: $showProfileImporter,
            allowedContentTypes: [.data],
            allowsMultipleSelection: false
        ) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            Task { await installProvisioningProfile(at: url) }
        }
        .fileImporter(
            isPresented: $showIPAImporter,
            allowedContentTypes: [.data],
            allowsMultipleSelection: false
        ) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            installTask = Task { @MainActor in
                await installIPA(at: url)
                installTask = nil
            }
        }
    }

    @MainActor
    private func revokePeerTrust() async {
        do {
            try await RemotePairingPacketTunnelController().stop(
                deviceUDID: record.deviceUDID)
            try RemotePairingPeerTrustStore(vault: vault).remove(
                deviceUDID: record.deviceUDID
            )
            try RemotePairingSharedCredentialStore().removeTrustPin(
                deviceUDID: record.deviceUDID
            )
            trustPin = nil
            trustPinError = nil
            providerStatus = "disconnected"
        } catch {
            trustPinError = "The tunnel could not be stopped or the trust pin could not be revoked: \(error.localizedDescription)"
        }
    }

    private func loadTrustPin() {
        guard record.format == .remotePairing,
            record.identityKind == .deviceIdentifier
        else { return }
        trustPin = try? RemotePairingPeerTrustStore(vault: vault).load(
            deviceUDID: record.deviceUDID)
    }

    @MainActor
    private func refreshProviderStatus() async {
        let controller = RemotePairingPacketTunnelController()
        do {
            providerStatus = try await controller.providerStatus(
                deviceUDID: record.deviceUDID)
        } catch {
            providerStatus = "disconnected"
        }
        guard record.identityKind == .deviceIdentifier else { return }
        guard let entry = await controller.recoverInstallation(deviceUDID: record.deviceUDID) else {
            recoveryOperationID = nil
            recoveryEntry = nil
            recoveryConfirmed = false
            recoveryNotice = nil
            return
        }
        applyRecoveryEntry(entry)
    }

    @MainActor
    private func monitorRecoveredInstallation() async {
        guard record.identityKind == .deviceIdentifier,
            let operationID = recoveryOperationID
        else { return }
        let controller = RemotePairingPacketTunnelController()
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard let entry = await controller.recoverInstallation(deviceUDID: record.deviceUDID),
                entry.operationID == operationID
            else { return }
            applyRecoveryEntry(entry)
            if entry.state != "installing" && entry.state != "cancelling" { return }
        }
    }

    @MainActor
    private func applyRecoveryEntry(_ entry: RemotePairingInstallRecoveryJournal.Entry) {
        recoveryEntry = entry
        recoveryConfirmed = downloadStore.hasConfirmedDeviceInstallHistory(
            operationID: entry.operationID)
        recoveryOperationID = entry.operationID
        let date = entry.startedAt.formatted(date: .abbreviated, time: .shortened)
        switch entry.state {
        case "installed":
            recoveryNotice = "Last direct install was confirmed by InstallationProxy on \(date)."
        case "installing":
            recoveryNotice = "\(entry.progressStage) · \(Int(entry.progressFraction * 100))%. Keep this device connected."
        case "interrupted":
            recoveryNotice =
                "A previous installation was interrupted. Verify the app on the device before retrying; KagiStore will not assume it failed or succeeded."
        case "failed", "cancelled":
            recoveryNotice = "Previous installation \(entry.state) on \(date). \(entry.message ?? "")"
        case "abandoned":
            recoveryNotice =
                "The previous install was manually reconciled as no longer running. Its final outcome remains unknown; verify the app on the device before retrying."
        default:
            recoveryNotice = nil
        }
    }

    @MainActor
    private func resolveInterruptedInstall() async {
        guard let entry = recoveryEntry, entry.state == "interrupted" else { return }
        do {
            try await RemotePairingPacketTunnelController().resolveInterruptedInstall(
                operationID: entry.operationID,
                deviceUDID: record.deviceUDID)
            recoveryNotice =
                "The old operation is no longer marked active. Its final outcome remains unknown; verify the app on the device before retrying."
            await refreshProviderStatus()
        } catch {
            recoveryNotice = "Interrupted install recovery failed: \(error.localizedDescription)"
        }
    }

    @MainActor
    private func refreshInstalledApps() async {
        isRefreshingApps = true
        defer { isRefreshingApps = false }
        let listing = await RemotePairingPacketTunnelController().installedApps(
            deviceUDID: record.deviceUDID
        )
        switch listing {
        case .listed(let page):
            installedApps = page.apps
            listingStatus = "Listed \(page.apps.count) apps from the authenticated device session."
        case .unavailable(let reason, _, _):
            installedApps = []
            listingStatus = reason.explanation
        }
    }

    @MainActor
    private func uninstallApp(bundleIdentifier: String) async {
        do {
            try await RemotePairingPacketTunnelController().uninstallApplication(
                bundleIdentifier: bundleIdentifier,
                deviceUDID: record.deviceUDID
            )
            installedApps.removeAll { $0.bundleIdentifier == bundleIdentifier }
            listingStatus = "Uninstalled \(bundleIdentifier) from the device."
        } catch {
            listingStatus = "Uninstall failed: \(error.localizedDescription)"
        }
    }

    @MainActor
    private func refreshProvisioningProfiles() async {
        isRefreshingProfiles = true
        defer { isRefreshingProfiles = false }
        do {
            deviceProfiles = try await RemotePairingPacketTunnelController()
                .provisioningProfiles(deviceUDID: record.deviceUDID)
            profileStatus = "Loaded \(deviceProfiles.count) provisioning profiles from the authenticated device."
        } catch {
            deviceProfiles = []
            profileStatus = "Could not load device profiles: \(error.localizedDescription)"
        }
    }

    @MainActor
    private func installProvisioningProfile(at url: URL) async {
        do {
            try await RemotePairingPacketTunnelController().installProvisioningProfile(
                at: url, deviceUDID: record.deviceUDID)
            profileStatus = "Apple-issued provisioning profile installed. Refresh to confirm the device inventory."
            await refreshProvisioningProfiles()
        } catch {
            profileStatus = "Profile installation failed: \(error.localizedDescription)"
        }
    }

    @MainActor
    private func removeProvisioningProfile(identifier: String) async {
        do {
            try await RemotePairingPacketTunnelController().removeProvisioningProfile(
                identifier: identifier, deviceUDID: record.deviceUDID)
            deviceProfiles.removeAll { $0.uuid.caseInsensitiveCompare(identifier) == .orderedSame }
            profileStatus = "Removed provisioning profile \(identifier)."
        } catch {
            profileStatus = "Profile removal failed: \(error.localizedDescription)"
        }
    }

    @MainActor
    private func installIPA(at url: URL) async {
        isInstalling = true
        installProgress = 0
        installProgressStage = "Preparing transfer"
        installStatus = nil
        defer { isInstalling = false }
        do {
            try await RemotePairingPacketTunnelController().installPackage(
                at: url,
                deviceUDID: record.deviceUDID
            ) { fraction, stage in
                Task { @MainActor in
                    installProgress = fraction
                    installProgressStage = stage
                }
            }
            installProgress = 1
            installStatus = "Installed. InstallationProxy completed the device install request."
        } catch is CancellationError {
            installStatus = "Installation cancelled. The provider stopped the active operation."
        } catch {
            installStatus = "Installation failed: \(error.localizedDescription)"
        }
    }

    @MainActor
    private func disconnectProvider() async {
        do {
            try await RemotePairingPacketTunnelController().stop(
                deviceUDID: record.deviceUDID)
            providerStatus = "disconnected"
        } catch {
            installStatus = "Disconnect failed: \(error.localizedDescription)"
        }
    }

    private func selectedDone() {
        dismissDetail()
    }

    private func dismissDetail() { dismiss() }
}

private struct PairingExportSheet: View {
    let payload: String
    let fileName: String

    @State private var copied = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(fileName)
                        .font(.subheadline.weight(.medium))
                    Text(payload)
                        .font(.system(.caption2, design: .monospaced))
                        .textSelection(.enabled)
                }
                .padding()
            }
            .navigationTitle("Pairing file")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                PrimaryButton(
                    title: copied ? "Copied" : "Copy payload",
                    systemImage: copied ? "checkmark" : "doc.on.doc"
                ) {
                    UIPasteboard.general.string = payload
                    copied = true
                }
                .padding()
                .adaptiveMaterialBackground(SurfaceMaterials.bar)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
