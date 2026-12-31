//
//  DeviceServiceChannel.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// A device-side service this build knows how to address.
public enum DeviceService: String, Codable, Sendable, CaseIterable {
    case installationProxy
    case misagent
    case afc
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
    /// How long the caller is willing to wait. `nil` means the channel's 30s default.
    public let timeout: TimeInterval?

    public init(service: DeviceService, operation: Operation, timeout: TimeInterval? = 30) {
        self.service = service
        self.operation = operation
        self.timeout = timeout
    }

    /// Rejects service/operation mismatches and unbounded or unsafe payload metadata
    /// before a request can reach a device channel.
    public func validate() throws {
        if let timeout,
            (!timeout.isFinite || timeout < 0.1 || timeout > 120)
        {
            throw DeviceServiceError.invalidRequest("timeout must be between 0.1 and 120 seconds")
        }

        switch (service, operation) {
        case (.installationProxy, .installPackage(let identifier, let path)):
            if let identifier, !Self.isValidBundleIdentifier(identifier) {
                throw DeviceServiceError.invalidRequest("invalid install bundle identifier")
            }
            try Self.validateDevicePath(path)
        case (.installationProxy, .listApplications):
            break
        case (.installationProxy, .removeApplication(let identifier)):
            guard Self.isValidBundleIdentifier(identifier) else {
                throw DeviceServiceError.invalidRequest("invalid removal bundle identifier")
            }
        case (.misagent, .installProfile(let bytes)):
            guard !bytes.isEmpty, bytes.count <= 4 * 1024 * 1024 else {
                throw DeviceServiceError.invalidRequest("provisioning profile payload is empty or too large")
            }
        case (.afc, .copyFile(let path, let bytes)):
            try Self.validateDevicePath(path)
            guard !bytes.isEmpty, bytes.count <= 64 * 1024 * 1024 else {
                throw DeviceServiceError.invalidRequest("file transfer payload is empty or too large")
            }
        default:
            throw DeviceServiceError.invalidRequest("operation does not belong to the selected device service")
        }
    }

    /// The capability required for this exact operation, not merely its service.
    public var requiredCapability: DeviceLinkCapabilities {
        switch operation {
        case .installPackage: .installPackage
        case .listApplications: .listInstalledApps
        case .removeApplication: .removeApplication
        case .installProfile: .renewProvisioningProfile
        case .copyFile: .fileTransfer
        }
    }

    static func isValidBundleIdentifier(_ value: String) -> Bool {
        guard value.utf8.count <= 255 else { return false }
        let components = value.split(separator: ".", omittingEmptySubsequences: false)
        guard components.count >= 2 else { return false }
        return components.allSatisfy { component in
            guard let first = component.first, let last = component.last,
                first.isASCIIAlphaNumeric, last.isASCIIAlphaNumeric
            else { return false }
            return component.allSatisfy { $0.isASCIIAlphaNumeric || $0 == "-" }
        }
    }

    static func validateDevicePath(_ path: String) throws {
        guard path.hasPrefix("/"), path.utf8.count <= 4096,
            !path.contains("\\"),
            !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else {
            throw DeviceServiceError.invalidRequest("device path must be a bounded absolute POSIX path")
        }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard components.count > 1,
            components.dropFirst().allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." })
        else {
            throw DeviceServiceError.invalidRequest("device path contains an empty or traversal component")
        }
    }
}

private extension Character {
    var isASCIIAlphaNumeric: Bool {
        isASCII && (isLetter || isNumber)
    }
}

/// What the device said. Every case is an answer, never an assumption.
public struct DeviceServiceResponse: Equatable, Sendable {
    public enum Payload: Equatable, Sendable {
        case installed(bundleIdentifier: String)
        case applications([DeviceApplication])
        case removed(bundleIdentifier: String)
        case profileInstalled(profileIdentifier: String)
        case fileCopied(devicePath: String)
    }

    public let payload: Payload
    /// The device's own words, when it gave any. Shown to the user, never parsed for success.
    public let deviceMessage: String?

    public init(payload: Payload, deviceMessage: String? = nil) {
        self.payload = payload
        self.deviceMessage = deviceMessage
    }
}

/// Why a service call could not be made or did not complete.
public enum DeviceServiceError: Error, Equatable, Sendable {
    case notAuthenticated
    case credentialMissing
    case credentialUnusable([PairingKeySetAudit.Issue])
    case capabilityNotNegotiated(DeviceLinkCapabilities)
    case serviceUnavailable(DeviceService)
    case invalidRequest(String)
    case malformedResponse(String)
    case deviceRefused(String)
    case timedOut(seconds: TimeInterval)
    case cancelled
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
            return "This build has no \\(service.rawValue) service."
        case .invalidRequest(let reason):
            return "The device request is invalid: \\(reason)."
        case .malformedResponse(let detail):
            return "The device's answer could not be read: \\(detail)."
        case .deviceRefused(let message):
            return "The device refused: \\(message)"
        case .timedOut(let seconds):
            return "The device did not answer within \\(Int(seconds))s."
        case .cancelled:
            return "The operation was cancelled."
        case .transportFailure(let detail):
            return "The transport failed: \\(detail)."
        }
    }
}

/// A channel that can carry service calls to one device.
public protocol DeviceServiceChannel: Sendable {
    func send(_ request: DeviceServiceRequest) async throws -> DeviceServiceResponse
}

/// Proof that a session with one specific device has been authorised.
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

    public static func grant(
        device: DeviceRegistry.Device,
        linkState: DeviceLinkState,
        capabilities: DeviceLinkCapabilities,
        keySetAudit: PairingKeySetAudit.Report,
        now: Date = Date()
    ) throws -> DeviceSessionAuthorization {
        guard case .ready(let verifiedIdentity) = linkState,
            verifiedIdentity == device.identifier
        else {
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

    /// Validates the complete request before checking its operation-specific capability.
    public func checkAuthorization(for request: DeviceServiceRequest) throws {
        try request.validate()
        let needed = request.requiredCapability
        guard capabilities.contains(needed) else {
            throw DeviceServiceError.capabilityNotNegotiated(needed)
        }
    }
}

extension DeviceLinkCapabilities {
    public var isEmpty: Bool { rawValue == 0 }
}
