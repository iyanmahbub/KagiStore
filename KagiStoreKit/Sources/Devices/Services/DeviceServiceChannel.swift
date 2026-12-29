//
//  DeviceServiceChannel.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// A device-side service this build knows how to address.
///
/// The names are the services' own, because a caller that asks for "install" should
/// know which channel carries it: `installation_proxy` installs applications,
/// `misagent` installs provisioning profiles, AFC copies files. Treating them as one
/// service is how a caller ends up reporting an installation that only copied bytes.
public enum DeviceService: String, Codable, Sendable, CaseIterable {
    case installationProxy
    case misagent
    case afc

    /// The link capability a session must have negotiated before this service may be
    /// used at all.
    public var requiredCapability: DeviceLinkCapabilities {
        switch self {
        case .installationProxy: .installPackage
        case .misagent: .renewProvisioningProfile
        case .afc: .installPackage
        }
    }
}

/// One application the device reported.
public struct DeviceApplication: Codable, Equatable, Sendable {
    public let bundleIdentifier: String
    public let version: String?
    public let name: String?

    public init(bundleIdentifier: String, version: String? = nil, name: String? = nil) {
        self.bundleIdentifier = bundleIdentifier
        self.version = version
        self.name = name
    }
}

/// What a caller is asking a device to do.
public struct DeviceServiceRequest: Equatable, Sendable {
    public enum Operation: Equatable, Sendable {
        /// Install a signed package already staged on the device side.
        case installPackage(bundleIdentifier: String?, path: String)
        case listApplications
        case removeApplication(bundleIdentifier: String)
        /// Install provisioning-profile bytes through `misagent`.
        case installProfile(bytes: Data)
        /// Copy bytes to a device path through AFC.
        case copyFile(devicePath: String, bytes: Data)
    }

    public let service: DeviceService
    public let operation: Operation
    /// How long the caller is willing to wait. `nil` means the channel's own default.
    public let timeout: TimeInterval?

    public init(service: DeviceService, operation: Operation, timeout: TimeInterval? = 30) {
        self.service = service
        self.operation = operation
        self.timeout = timeout
    }
}

/// What the device said. Every case is an answer, never an assumption.
public struct DeviceServiceResponse: Equatable, Sendable {
    public enum Payload: Equatable, Sendable {
        /// The service reported the application installed, with the identifier it
        /// installed.
        case installed(bundleIdentifier: String)
        case applications([DeviceApplication])
        case removed(bundleIdentifier: String)
        case profileInstalled(profileIdentifier: String)
        case fileCopied(devicePath: String)
    }

    public let payload: Payload
    /// The device's own words, when it gave any. Shown to the user, never parsed for
    /// success.
    public let deviceMessage: String?

    public init(payload: Payload, deviceMessage: String? = nil) {
        self.payload = payload
        self.deviceMessage = deviceMessage
    }
}

/// Why a service call could not be made or did not complete.
public enum DeviceServiceError: Error, Equatable, Sendable {
    /// No authenticated session: the link is not ready, or nothing verified it.
    case notAuthenticated
    /// The device is known, but no usable credential is held for it.
    case credentialMissing
    /// The pairing record failed its key-set audit.
    case credentialUnusable([PairingKeySetAudit.Issue])
    /// The session did not negotiate the capability the request needs.
    case capabilityNotNegotiated(DeviceLinkCapabilities)
    /// The request names a service this build does not implement.
    case serviceUnavailable(DeviceService)
    /// The device answered something this build cannot interpret.
    case malformedResponse(String)
    /// The device refused, with its own explanation.
    case deviceRefused(String)
    /// The caller's deadline passed.
    case timedOut(seconds: TimeInterval)
    /// The caller cancelled.
    case cancelled
    /// The transport failed in a way that is not the device's fault.
    case transportFailure(String)

    public var description: String {
        switch self {
        case .notAuthenticated:
            return "There is no authenticated session with this device."
        case .credentialMissing:
            return "No usable pairing credential is held for this device."
        case .credentialUnusable(let issues):
            return "The pairing record cannot be used: "
                + issues.map(\.description).joined(separator: "; ") + "."
        case .capabilityNotNegotiated(let capabilities):
            return "The session did not negotiate capability 0x"
                + String(capabilities.rawValue, radix: 16) + "."
        case .serviceUnavailable(let service):
            return "This build has no \(service.rawValue) service."
        case .malformedResponse(let detail):
            return "The device's answer could not be read: \(detail)."
        case .deviceRefused(let message):
            return "The device refused: \(message)"
        case .timedOut(let seconds):
            return "The device did not answer within \(Int(seconds))s."
        case .cancelled:
            return "The operation was cancelled."
        case .transportFailure(let detail):
            return "The transport failed: \(detail)."
        }
    }
}

/// A channel that can carry service calls to one device.
///
/// Implementations may be real transports or test doubles; nothing above this line
/// may care which. A channel is only obtainable from a `DeviceSessionAuthorization`,
/// so a caller cannot address a device it has not been authorised for.
public protocol DeviceServiceChannel: Sendable {
    func send(_ request: DeviceServiceRequest) async throws -> DeviceServiceResponse
}

/// Proof that a session with one specific device has been authorised.
///
/// This is the boundary the rest of the app relies on: it can only be produced by
/// `grant`, which refuses unless the link reports a verified session, the registry
/// holds a credential for that device, and the pairing record passes its key-set
/// audit. Possession of the value is the authorisation — there is deliberately no
/// initialiser that skips the checks.
public struct DeviceSessionAuthorization: Sendable, Equatable {
    public let device: DeviceRegistry.Device
    public let capabilities: DeviceLinkCapabilities
    public let authorizedAt: Date

    private init(
        device: DeviceRegistry.Device, capabilities: DeviceLinkCapabilities, authorizedAt: Date
    ) {
        self.device = device
        self.capabilities = capabilities
        self.authorizedAt = authorizedAt
    }

    /// Authorises service calls for one device.
    ///
    /// - Parameters:
    ///   - device: the registry entry the caller intends to address.
    ///   - linkState: the transport's own state. Only `.ready` authorises anything.
    ///   - capabilities: what the session negotiated. Empty means "listed nothing",
    ///     which authorises nothing.
    ///   - keySetAudit: the audit of the record the caller is about to use. A record
    ///     that failed its audit cannot be used even by a ready link, because a ready
    ///     link with a broken credential is a link whose credential is broken.
    ///   - now: injectable for tests.
    public static func grant(
        device: DeviceRegistry.Device,
        linkState: DeviceLinkState,
        capabilities: DeviceLinkCapabilities,
        keySetAudit: PairingKeySetAudit.Report,
        now: Date = Date()
    ) throws -> DeviceSessionAuthorization {
        guard case .ready(let verifiedIdentity) = linkState else {
            throw DeviceServiceError.notAuthenticated
        }
        // The link's verified identity and the registry entry must agree; otherwise
        // authorisation for one device would authorise calls to another.
        guard verifiedIdentity == device.identifier else {
            throw DeviceServiceError.notAuthenticated
        }
        guard device.credentialState == .credentialHeld else {
            throw DeviceServiceError.credentialMissing
        }
        let fatal = keySetAudit.issues.filter(\.isFatal)
        guard fatal.isEmpty else {
            throw DeviceServiceError.credentialUnusable(fatal)
        }
        guard !capabilities.isEmpty else {
            throw DeviceServiceError.capabilityNotNegotiated(capabilities)
        }
        return DeviceSessionAuthorization(
            device: device, capabilities: capabilities, authorizedAt: now)
    }

    /// The capability a request needs, or a typed refusal.
    public func checkAuthorization(for request: DeviceServiceRequest) throws {
        let needed = request.service.requiredCapability
        guard capabilities.contains(needed) else {
            throw DeviceServiceError.capabilityNotNegotiated(needed)
        }
    }
}

extension DeviceLinkCapabilities {
    public var isEmpty: Bool { rawValue == 0 }
}
