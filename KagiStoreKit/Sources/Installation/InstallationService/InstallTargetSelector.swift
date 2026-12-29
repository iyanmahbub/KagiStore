//
//  InstallTargetSelector.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The device an installation is aimed at.
///
/// Two kinds of entry exist and they are not interchangeable. A `.pairedRecord`
/// carries a pairing credential that a device transport could authenticate with.
/// An `.unverifiedIdentifier` is an identifier only — the legacy value older
/// builds stored, or a UDID typed by hand — and it is enough to scope a
/// provisioning profile but never enough to authorize a transport. Nothing here
/// promotes one to the other: that requires an actual pairing record and, later,
/// an authenticated session.
public struct InstallDeviceTarget: Sendable, Equatable, Identifiable {
    public enum Trust: String, Sendable, Equatable {
        /// Backed by an imported pairing record.
        case pairedRecord
        /// A device identifier with no pairing credential behind it.
        case unverifiedIdentifier
    }

    public let id: String
    public let udid: String
    public let name: String
    public let trust: Trust
    public let pairingFormat: PairingRecord.Format?
    public let identityKind: PairingRecord.IdentityKind?

    public init(
        id: String, udid: String, name: String, trust: Trust,
        pairingFormat: PairingRecord.Format? = nil,
        identityKind: PairingRecord.IdentityKind? = nil
    ) {
        self.id = id
        self.udid = udid
        self.name = name
        self.trust = trust
        self.pairingFormat = pairingFormat
        self.identityKind = identityKind
    }

    /// A target backed by an imported pairing record.
    public static func from(record: PairingRecord) -> InstallDeviceTarget {
        InstallDeviceTarget(
            id: record.id,
            udid: record.deviceUDID,
            name: record.deviceName,
            trust: .pairedRecord,
            pairingFormat: record.format,
            identityKind: record.identityKind)
    }

    /// A target for a bare identifier, or `nil` when it is not a usable one.
    public static func identifierOnly(udid: String, name: String? = nil) -> InstallDeviceTarget? {
        guard DeviceIdentifierPolicy.isValidUDID(udid) else { return nil }
        return InstallDeviceTarget(
            id: "identifier:\(udid)",
            udid: udid,
            name: name ?? udid,
            trust: .unverifiedIdentifier)
    }

    public var hasPairingCredential: Bool { trust == .pairedRecord }
}

/// What a channel needs and whether it can run right now.
public struct InstallChannelOption: Sendable, Equatable, Identifiable {
    public let channel: InstallRequest.Channel
    /// What the channel requires to work at all.
    public let requirement: String
    /// Why it cannot run now; `nil` when it can.
    public let unavailability: String?
    /// A fact the user should know even when the channel is available.
    public let note: String?

    public var id: String { channel.rawValue }
    public var isAvailable: Bool { unavailability == nil }

    public init(
        channel: InstallRequest.Channel, requirement: String,
        unavailability: String? = nil, note: String? = nil
    ) {
        self.channel = channel
        self.requirement = requirement
        self.unavailability = unavailability
        self.note = note
    }
}

/// The delivery state of the device selection and every channel.
public struct InstallTargetPlan: Sendable, Equatable {
    /// Every device the app knows about, selected one included.
    public let devices: [InstallDeviceTarget]
    public let selectedDevice: InstallDeviceTarget?
    /// Channel order matches the enum's declaration: tunnel, OTA, export.
    public let channels: [InstallChannelOption]

    public var availableChannels: [InstallRequest.Channel] {
        channels.filter(\.isAvailable).map(\.channel)
    }

    /// True when a signed package could be delivered somewhere right now.
    public var canDeliver: Bool { !availableChannels.isEmpty }

    /// The channel to preselect: the requested one when it is available,
    /// otherwise the first available one. Substituting is reported through
    /// `didSubstitute(requested:)` so a caller never switches silently.
    public func preselectedChannel(
        preferring requested: InstallRequest.Channel
    ) -> InstallRequest.Channel? {
        if availableChannels.contains(requested) { return requested }
        return availableChannels.first
    }

    /// True when the channel the user asked for is not the one that would run.
    public func didSubstitute(
        preferring requested: InstallRequest.Channel
    ) -> Bool {
        guard let preselected = preselectedChannel(preferring: requested) else {
            return false
        }
        return preselected != requested
    }
}

/// A validated target: the device, the channel, and whether a pairing
/// credential stands behind the device.
public struct InstallTarget: Sendable, Equatable {
    public let deviceUDID: String?
    public let deviceName: String?
    public let channel: InstallRequest.Channel
    public let usesPairingCredential: Bool
}

/// Why an installation cannot start. Every case carries the reason a user can
/// act on, and none of them is a silent fallback.
public enum InstallTargetError: Error, LocalizedError, Equatable {
    case channelUnavailable(channel: InstallRequest.Channel, reason: String)
    case noDeviceSelected
    case deviceUnknown(String)
    case pairingRequired(deviceName: String)
    case unsupportedPairingIdentity(deviceName: String, detail: String)

    public var errorDescription: String? {
        switch self {
        case .channelUnavailable(let channel, let reason):
            "\(InstallTargetSelector.name(for: channel)) is unavailable: \(reason)"
        case .noDeviceSelected:
            "Select a device before starting a direct installation."
        case .deviceUnknown(let detail):
            "The selected device is no longer available: \(detail)"
        case .pairingRequired(let deviceName):
            """
            \(deviceName) has an identifier but no pairing record, so no device \
            transport can authenticate with it. Import its pairing record to use a \
            direct channel, or export the signed package.
            """
        case .unsupportedPairingIdentity(let deviceName, let detail):
            """
            The pairing record for \(deviceName) is not usable for this channel: \(detail)
            """
        }
    }
}

/// Decides whether a package can be delivered, to which device, by which
/// channel — and refuses with a stated reason when it cannot.
///
/// Callers pass the facts they actually have: the pairing records on file, the
/// legacy identifier an older build stored, the direct-install capability the
/// device reports, and whether the local install server is running. The selector
/// never invents availability and never upgrades an identifier to a credential.
///
/// Availability is computed from those facts on every call, so a caller that
/// revalidates immediately before delivery sees the current answer rather than
/// whatever the UI last displayed.
public enum InstallTargetSelector {
    /// Facts that decide channel availability.
    public struct Facts: Sendable, Equatable {
        /// What the device runtime reports about direct device installation.
        public var tunnel: DirectDeviceInstallAvailability
        /// Whether the loopback install server is running. OTA delivery starts it
        /// on demand, so this is reported rather than used as a gate.
        public var localServerRunning: Bool

        public init(
            tunnel: DirectDeviceInstallAvailability,
            localServerRunning: Bool
        ) {
            self.tunnel = tunnel
            self.localServerRunning = localServerRunning
        }

        /// The facts this build reports: no authenticated transport is shipped.
        public static var current: Facts {
            Facts(
                tunnel: DeviceRuntimeCapabilities.current.directDeviceInstallAvailability(
                    transportConfigured: false),
                localServerRunning: false)
        }
    }

    /// The channel order used everywhere in the UI.
    public static let channelOrder: [InstallRequest.Channel] = [.tunnel, .ota, .export]

    public static func name(for channel: InstallRequest.Channel) -> String {
        switch channel {
        case .tunnel: "Direct device installation"
        case .ota: "OTA handoff"
        case .export: "Signed IPA export"
        }
    }

    /// Builds the plan the UI shows and the pre-delivery check reuses.
    ///
    /// - Parameters:
    ///   - devices: pairing records currently on file, in the user's order.
    ///   - selectedDeviceID: the record identifier the user picked, if any.
    ///   - legacyIdentifier: the identifier an older build stored for this device.
    ///   - facts: current capability and server state.
    public static func plan(
        devices: [PairingRecord],
        selectedDeviceID: String?,
        legacyIdentifier: String?,
        facts: Facts
    ) -> InstallTargetPlan {
        var targets = devices.map(InstallDeviceTarget.from(record:))

        // The legacy identifier stays visible and usable for profile scoping, but
        // only when no pairing record already covers the same device.
        let migration = LegacyDeviceIdentifierMigration.migrate(
            legacyIdentifier: legacyIdentifier, existing: targets)
        if let legacyDevice = migration.device {
            targets.append(legacyDevice)
        }

        let selected: InstallDeviceTarget?
        if let selectedDeviceID {
            selected = targets.first { $0.id == selectedDeviceID }
        } else {
            selected = nil
        }

        return InstallTargetPlan(
            devices: targets,
            selectedDevice: selected,
            channels: channelOrder.map { option(for: $0, selected: selected, facts: facts) })
    }

    /// One channel's requirement and current availability.
    public static func option(
        for channel: InstallRequest.Channel,
        selected: InstallDeviceTarget?,
        facts: Facts
    ) -> InstallChannelOption {
        switch channel {
        case .tunnel:
            let requirement = """
                A paired device with a RemotePairing host identity, an authenticated \
                session, and a negotiated install capability.
                """
            guard facts.tunnel == .available else {
                return InstallChannelOption(
                    channel: channel, requirement: requirement,
                    unavailability: facts.tunnel.message)
            }
            guard let selected else {
                return InstallChannelOption(
                    channel: channel, requirement: requirement,
                    unavailability: "Select a paired device first.")
            }
            guard selected.hasPairingCredential else {
                return InstallChannelOption(
                    channel: channel, requirement: requirement,
                    unavailability: """
                        \(selected.name) has an identifier but no pairing record, so no \
                        authenticated session can be established.
                        """)
            }
            guard selected.identityKind == .remotePairingHostIdentifier else {
                return InstallChannelOption(
                    channel: channel, requirement: requirement,
                    unavailability: """
                        The stored record for \(selected.name) is a lockdown record, not a \
                        RemotePairing host identity, so it cannot open a device session.
                        """)
            }
            return InstallChannelOption(channel: channel, requirement: requirement)
        case .ota:
            return InstallChannelOption(
                channel: channel,
                requirement: """
                    The loopback install server and a signed package. iOS opens the \
                    handoff; accepting the prompt is not an installation result.
                    """,
                note: facts.localServerRunning
                    ? "The local install server is running."
                    : "The local install server starts on demand when the handoff is delivered.")
        case .export:
            return InstallChannelOption(
                channel: channel,
                requirement: "A signed package and a writable Exports folder in Files.",
                note: "Always available; the exported file is verified before it is published.")
        }
    }

    /// Recomputes availability from current facts and returns the validated
    /// target, or the first reason delivery cannot proceed.
    ///
    /// Nothing is substituted here. A caller that wants a fallback asks
    /// `plan.preselectedChannel(preferring:)` and shows the switch itself.
    public static func validate(
        channel: InstallRequest.Channel,
        deviceID selectedDeviceID: String?,
        devices: [InstallDeviceTarget],
        facts: Facts
    ) -> Result<InstallTarget, InstallTargetError> {
        let selected: InstallDeviceTarget?
        if let selectedDeviceID {
            guard let match = devices.first(where: { $0.id == selectedDeviceID }) else {
                return .failure(.deviceUnknown(selectedDeviceID))
            }
            selected = match
        } else {
            selected = nil
        }

        switch channel {
        case .tunnel:
            // Channel-level capability first, then the device's own standing, so
            // the reported reason is the one the caller can act on.
            guard facts.tunnel == .available else {
                return .failure(
                    .channelUnavailable(channel: channel, reason: facts.tunnel.message))
            }
            guard let selected else { return .failure(.noDeviceSelected) }
            guard selected.hasPairingCredential else {
                return .failure(.pairingRequired(deviceName: selected.name))
            }
            guard selected.identityKind == .remotePairingHostIdentifier else {
                return .failure(
                    .unsupportedPairingIdentity(
                        deviceName: selected.name,
                        detail: "a lockdown record cannot authenticate a device session"))
            }
            return .success(
                InstallTarget(
                    deviceUDID: selected.udid, deviceName: selected.name,
                    channel: channel, usesPairingCredential: true))
        case .ota, .export:
            // These channels run on this device. A selected device only scopes the
            // provisioning profile, so it travels with the request when known.
            return .success(
                InstallTarget(
                    deviceUDID: selected?.udid,
                    deviceName: selected?.name,
                    channel: channel,
                    usesPairingCredential: selected?.hasPairingCredential ?? false))
        }
    }
}

/// How an identifier stored by an older build is carried forward.
///
/// The legacy value is a UDID with no pairing material, so migration creates an
/// identifier-only device entry at most. It never fabricates a pairing record,
/// never marks a device trusted, and never deletes the stored value: the caller
/// keeps it until the new entry is persisted and verified.
public enum LegacyDeviceIdentifierMigration {
    public enum Outcome: String, Sendable, Equatable {
        /// Nothing was stored.
        case absent
        /// A device with this identifier was already known.
        case alreadyTracked
        /// The identifier is usable and was carried forward.
        case migrated
        /// The stored value is empty or not a device identifier.
        case invalidIdentifier
    }

    public struct Result: Sendable, Equatable {
        public let outcome: Outcome
        /// The identifier-only device to add, when migration produced one.
        public let device: InstallDeviceTarget?

        public init(outcome: Outcome, device: InstallDeviceTarget?) {
            self.outcome = outcome
            self.device = device
        }
    }

    public static func migrate(
        legacyIdentifier: String?,
        existing: [InstallDeviceTarget]
    ) -> Result {
        guard let raw = legacyIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty
        else {
            return Result(outcome: .absent, device: nil)
        }
        guard DeviceIdentifierPolicy.isValidUDID(raw) else {
            return Result(outcome: .invalidIdentifier, device: nil)
        }
        if existing.contains(where: { $0.udid.compare(raw, options: .caseInsensitive) == .orderedSame }) {
            return Result(outcome: .alreadyTracked, device: nil)
        }
        guard let device = InstallDeviceTarget.identifierOnly(udid: raw) else {
            return Result(outcome: .invalidIdentifier, device: nil)
        }
        return Result(outcome: .migrated, device: device)
    }
}

/// Validates device identifiers without assuming what a UDID looks like beyond
/// the character set every Apple device identifier shares.
public enum DeviceIdentifierPolicy {
    /// Device identifiers are alphanumeric with dashes, at most 64 characters.
    public static func isValidUDID(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 64 else { return false }
        return trimmed.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
    }

    /// Trims a stored identifier, returning `nil` when nothing usable remains.
    public static func normalized(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return isValidUDID(trimmed) ? trimmed : nil
    }
}
