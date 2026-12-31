//
//  InstallTargetSection.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// The installation target: which device, by which channel, and what is
/// actually possible right now.
///
/// Everything shown here comes from `InstallTargetSelector`, which recomputes
/// availability from current capability facts on every read. Selecting a record
/// persists it (so installs target that device) and choosing a channel writes the
/// preference the deep-link install path uses; an unavailable channel offers no
/// action at all rather than a disabled promise.
struct InstallTargetSection: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var pairingStore: PairingStore
    @EnvironmentObject private var settingsStore: SettingsStore

    private var plan: InstallTargetPlan {
        InstallTargetResolver.plan(environment: environment)
    }

    var body: some View {
        let currentPlan = plan
        Section {
            if currentPlan.devices.isEmpty {
                Label("No device on file", systemImage: "iphone.slash")
                    .font(.subheadline.weight(.medium))
                Text(
                    """
                    Installs carry a device identifier so the provisioning profile can be \
                    scoped to it. Import a pairing record in Device Center, or import a \
                    profile that names exactly one device. OTA handoff and export work \
                    without a device on file.
                    """
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
            } else {
                ForEach(currentPlan.devices) { device in
                    deviceRow(device, isSelected: device.id == currentPlan.selectedDevice?.id)
                }
                if currentPlan.devices.contains(where: { !$0.hasPairingCredential }) {
                    Text(
                        """
                        An identifier without a pairing record scopes a profile and nothing \
                        else. It cannot authenticate a device session, and it is never \
                        promoted to a paired device by appearing here.
                        """
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }

            ForEach(currentPlan.channels) { option in
                channelRow(option)
            }
        } header: {
            Text("Install target")
        } footer: {
            Text(readiness(currentPlan))
        }
    }

    // MARK: - Device

    private func deviceRow(
        _ device: InstallDeviceTarget, isSelected: Bool
    ) -> some View {
        let record = pairingStore.records.first { $0.id == device.id }
        return Button {
            if let record { pairingStore.setPreferred(record) }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(device.name)
                        .font(.subheadline.weight(.medium))
                    Text("\(trustLabel(device)) · …\(device.udid.suffix(6))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Theme.success)
                        .accessibilityLabel("Selected device")
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(record == nil)
        .accessibilityHint(
            record == nil
                ? "An identifier without a pairing record cannot be selected for installation."
                : "Selects this device for installation.")
    }

    private func trustLabel(_ device: InstallDeviceTarget) -> String {
        switch device.trust {
        case .pairedRecord:
            device.identityKind == .remotePairingHostIdentifier
                ? "Paired · RemotePairing identity"
                : "Paired · lockdown record"
        case .unverifiedIdentifier:
            "Identifier only, no pairing record"
        }
    }

    // MARK: - Channel

    private func channelRow(_ option: InstallChannelOption) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label(
                    InstallTargetSelector.name(for: option.channel),
                    systemImage: icon(for: option.channel)
                )
                .font(.subheadline.weight(.medium))
                Spacer(minLength: 8)
                Text(option.isAvailable ? "Available" : "Unavailable")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(option.isAvailable ? Theme.success : Theme.warning)
            }
            Text(option.requirement)
                .font(.caption)
                .foregroundStyle(.secondary)
            if let unavailability = option.unavailability {
                Text(unavailability)
                    .font(.caption)
                    .foregroundStyle(Theme.warning)
            }
            if let note = option.note {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if option.isAvailable {
                Button {
                    settingsStore.preferredChannel = option.channel
                } label: {
                    HStack(spacing: 4) {
                        Image(
                            systemName: settingsStore.preferredChannel == option.channel
                                ? "checkmark.circle.fill" : "circle")
                        Text(
                            settingsStore.preferredChannel == option.channel
                                ? "Preferred for new installations"
                                : "Use for new installations")
                    }
                    .font(.caption)
                }
                .buttonStyle(.borderless)
                .disabled(settingsStore.preferredChannel == option.channel)
            }
        }
        .padding(.vertical, 2)
    }

    private func icon(for channel: InstallRequest.Channel) -> String {
        switch channel {
        case .tunnel: "cable.connector"
        case .ota: "dot.radiowaves.up.forward"
        case .export: "square.and.arrow.up"
        }
    }

    // MARK: - Readiness

    private func readiness(_ plan: InstallTargetPlan) -> String {
        let available = plan.availableChannels.map(InstallTargetSelector.name(for:))
        guard !available.isEmpty else {
            return "No delivery channel is available in this build."
        }
        var lines = ["Ready to deliver a signed package: \(available.joined(separator: ", "))."]
        if plan.didSubstitute(preferring: settingsStore.preferredChannel) {
            let requested = InstallTargetSelector.name(for: settingsStore.preferredChannel)
            lines.append(
                """
                \(requested) is unavailable, so it is not used. Choose one of the available \
                channels above; nothing switches on its own.
                """)
        }
        lines.append(
            """
            Handing an OTA URL to iOS opens the install prompt. Whether the prompt is \
            accepted, and whether the app then runs, is decided by iOS and the device, not \
            by KagiStore.
            """)
        return lines.joined(separator: "\n\n")
    }
}
