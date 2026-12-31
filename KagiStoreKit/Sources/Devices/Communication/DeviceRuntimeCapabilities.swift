//
//  DeviceRuntimeCapabilities.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Runtime OS family used by the shared device-capability policy.
public enum DeviceRuntimePlatform: Sendable, Equatable {
    case ios
    case other

    public static var current: Self {
        #if os(iOS)
            .ios
        #else
            .other
        #endif
    }
}

/// Why direct device delivery is or is not usable in this process.
/// An OS version, imported record, Bonjour result, or active VPN is not
/// sufficient evidence of an authenticated session or negotiated service.
public enum DirectDeviceInstallAvailability: Sendable, Equatable {
    case available
    case requiresIOSPlatform
    case transportNotConfigured
    case sessionNotAuthenticated
    case installCapabilityNotNegotiated

    public var message: String {
        switch self {
        case .available:
            return "An authenticated device session negotiated app installation."
        case .requiresIOSPlatform:
            return "Direct device delivery is available only on iOS."
        case .transportNotConfigured:
            return
                "This build has no embedded Packet Tunnel Provider extension. Importing a pairing record or finding a Bonjour service does not connect or authorize the device. Use OTA handoff or IPA export instead."
        case .sessionNotAuthenticated:
            return "The device identity and session have not been authenticated. No direct device operation can start."
        case .installCapabilityNotNegotiated:
            return "The authenticated device session did not negotiate app installation. Use OTA handoff or IPA export instead."
        }
    }
}

/// A capability state, not an operation result. `.ready` is meaningful only
/// for the specific row being reported. Discovery uses a separate
/// `.discoveredUnverified` state and never implies device trust.
public enum DeviceCapabilityState: Sendable, Equatable {
    case unsupported(String)
    case unavailable(String)
    case requiresPairing(String)
    case requiresAuthorization(String)
    case ready(String)
    case temporarilyUnavailable(String)
    case discoveredUnverified(String)
    case credentialStored(String)
    case configured(String)
    case failed(summary: String, recovery: String)

    public var title: String {
        switch self {
        case .unsupported: "Unsupported"
        case .unavailable: "Unavailable"
        case .requiresPairing: "Requires pairing"
        case .requiresAuthorization: "Requires authorization"
        case .ready: "Ready"
        case .temporarilyUnavailable: "Temporarily unavailable"
        case .discoveredUnverified: "Unverified advertisement"
        case .credentialStored: "Credential stored"
        case .configured: "Configured"
        case .failed: "Failed"
        }
    }

    public var detail: String {
        switch self {
        case .unsupported(let detail), .unavailable(let detail),
            .requiresPairing(let detail), .requiresAuthorization(let detail),
            .ready(let detail), .temporarilyUnavailable(let detail),
            .discoveredUnverified(let detail), .credentialStored(let detail),
            .configured(let detail):
            detail
        case .failed(let summary, let recovery):
            "\(summary) \(recovery)"
        }
    }
}

/// Evidence supplied by a concrete adapter. All trust booleans must come from
/// protocol verification, not Bonjour metadata or the presence of a file.
public struct DeviceCapabilityEvidence: Sendable, Equatable {
    public let endpointDiscovered: Bool
    public let pairingRecordAvailable: Bool
    public let transportConfigured: Bool
    public let peerIdentityVerified: Bool
    public let sessionAuthenticated: Bool
    public let deviceAuthorized: Bool
    /// `nil` means the authenticated service has not reported support yet.
    public let installCapabilityNegotiated: Bool?
    public let temporaryIssue: String?
    public let failureSummary: String?
    public let failureRecovery: String?

    public init(
        endpointDiscovered: Bool = false,
        pairingRecordAvailable: Bool = false,
        transportConfigured: Bool = false,
        peerIdentityVerified: Bool = false,
        sessionAuthenticated: Bool = false,
        deviceAuthorized: Bool = false,
        installCapabilityNegotiated: Bool? = nil,
        temporaryIssue: String? = nil,
        failureSummary: String? = nil,
        failureRecovery: String? = nil
    ) {
        self.endpointDiscovered = endpointDiscovered
        self.pairingRecordAvailable = pairingRecordAvailable
        self.transportConfigured = transportConfigured
        self.peerIdentityVerified = peerIdentityVerified
        self.sessionAuthenticated = sessionAuthenticated
        self.deviceAuthorized = deviceAuthorized
        self.installCapabilityNegotiated = installCapabilityNegotiated
        self.temporaryIssue = temporaryIssue
        self.failureSummary = failureSummary
        self.failureRecovery = failureRecovery
    }
}

/// A transport-neutral snapshot across the distinct discovery, identity,
/// pairing, transport, session, authorization and installation boundaries.
/// It never creates an adapter or performs pairing itself.
public struct DeviceCapabilityAssessment: Sendable, Equatable {
    public let discovery: DeviceCapabilityState
    public let identity: DeviceCapabilityState
    public let pairingRecord: DeviceCapabilityState
    public let authenticatedTransport: DeviceCapabilityState
    public let authenticatedSession: DeviceCapabilityState
    public let deviceAuthorization: DeviceCapabilityState
    public let installation: DeviceCapabilityState

    public init(runtime: DeviceRuntimeCapabilities, evidence: DeviceCapabilityEvidence) {
        if evidence.endpointDiscovered {
            discovery = .discoveredUnverified(
                "A network advertisement was observed. It is unverified and grants no device access.")
        } else {
            discovery = .unavailable("No endpoint is currently selected. Discovery must be user initiated.")
        }
        if evidence.transportConfigured && evidence.peerIdentityVerified
            && evidence.sessionAuthenticated
        {
            identity = .ready("Peer identity was verified within an authenticated session.")
        } else {
            identity = .unavailable("An advertisement or imported pairing record does not verify peer identity.")
        }
        if evidence.pairingRecordAvailable {
            pairingRecord = .credentialStored(
                "A pairing credential is stored locally; current device trust has not been checked.")
        } else {
            pairingRecord = .requiresPairing(
                "No local pairing credential is available. Pair using a supported Apple workflow first.")
        }
        if evidence.transportConfigured {
            authenticatedTransport = .configured(
                "A transport adapter is configured; a live authenticated session is reported separately.")
        } else {
            authenticatedTransport = .unavailable("No Apple-device transport adapter is configured in this build.")
        }
        if evidence.transportConfigured && evidence.sessionAuthenticated
            && evidence.peerIdentityVerified
        {
            authenticatedSession = .ready("Session and peer identity are authenticated.")
        } else if evidence.transportConfigured {
            authenticatedSession = .requiresAuthorization(
                "Connect through the adapter and verify the peer before device operations.")
        } else {
            authenticatedSession = .unavailable("No authenticated device-session transport is available.")
        }
        if evidence.transportConfigured && evidence.sessionAuthenticated
            && evidence.peerIdentityVerified
        {
            if evidence.deviceAuthorized {
                deviceAuthorization = .ready("The authenticated device has authorized this operation.")
            } else {
                deviceAuthorization = .requiresAuthorization(
                    "The authenticated device has not authorized installation.")
            }
        } else {
            deviceAuthorization = .requiresAuthorization(
                "Device authorization can only be evaluated after peer authentication.")
        }

        if let summary = evidence.failureSummary {
            installation = .failed(
                summary: summary,
                recovery: evidence.failureRecovery ?? "Review connection diagnostics before retrying.")
        } else if let temporaryIssue = evidence.temporaryIssue {
            installation = .temporarilyUnavailable(temporaryIssue)
        } else if !runtime.supportsCoreDeviceFallbacks {
            installation = .unsupported("Direct device operations require a supported iOS runtime.")
        } else if !evidence.transportConfigured {
            installation = .unavailable("No Packet Tunnel Provider extension is embedded. Use OTA handoff or signed export.")
        } else if !evidence.endpointDiscovered {
            installation = .unavailable("Select a device endpoint before attempting a connection.")
        } else if !evidence.pairingRecordAvailable {
            installation = .requiresPairing("Pair the device through a supported Apple workflow, then import its pairing credential.")
        } else if !evidence.peerIdentityVerified || !evidence.sessionAuthenticated {
            installation = .requiresAuthorization(
                "Authenticate the peer and establish a fresh device session; discovery and record import are insufficient.")
        } else if !evidence.deviceAuthorized {
            installation = .requiresAuthorization("The authenticated device must authorize app installation before it can begin.")
        } else if evidence.installCapabilityNegotiated == nil {
            installation = .unavailable("The authenticated session has not reported its installation capability.")
        } else if evidence.installCapabilityNegotiated == false {
            installation = .unsupported("The authenticated device did not negotiate app installation.")
        } else {
            installation = .ready(
                "The authenticated provider session verified the peer, authorized the device, and exposed the installation service. Each install still requires a matching signed package and a device-authoritative InstallationProxy receipt."
            )
        }
    }
}

/// iOS 17-compatible capability policy. OS support is only one dimension;
/// a future adapter must separately prove its authenticated session and
/// negotiated service capability before direct installation can be enabled.
public struct DeviceRuntimeCapabilities: Sendable, Equatable {
    public static let minimumSupportedIOSMajorVersion = 17

    public let platform: DeviceRuntimePlatform
    public let osMajorVersion: Int

    public init(platform: DeviceRuntimePlatform, osMajorVersion: Int) {
        self.platform = platform
        self.osMajorVersion = osMajorVersion
    }

    public static var current: Self {
        Self(
            platform: .current,
            osMajorVersion: ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
    }

    /// Pairing-record management and existing OTA/export flows are supported
    /// by this app from iOS 17; this says nothing about remote pairing.
    public var supportsCoreDeviceFallbacks: Bool {
        platform == .ios && osMajorVersion >= Self.minimumSupportedIOSMajorVersion
    }

    public func directDeviceInstallAvailability(
        transportConfigured: Bool,
        sessionAuthenticated: Bool = false,
        installCapabilityNegotiated: Bool = false
    ) -> DirectDeviceInstallAvailability {
        guard platform == .ios else { return .requiresIOSPlatform }
        guard transportConfigured else { return .transportNotConfigured }
        guard sessionAuthenticated else { return .sessionNotAuthenticated }
        guard installCapabilityNegotiated else { return .installCapabilityNotNegotiated }
        return .available
    }
}
