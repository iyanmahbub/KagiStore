// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Plain-language explanation of an installation or pairing failure.
public struct InstallErrorPresentation: Sendable, Equatable {
    public enum Category: String, Sendable, Equatable {
        case lockdown
        case remotePairing
        case afc
        case misagent
        case http403
        case http503
        case loopbackPortConflict
        case profileOrEntitlement
        case other
    }

    public let category: Category
    public let title: String
    public let reason: String
    public let nextStep: String
    public let rawCode: String

    public init(category: Category, title: String, reason: String, nextStep: String, rawCode: String) {
        self.category = category
        self.title = title
        self.reason = reason
        self.nextStep = nextStep
        self.rawCode = rawCode
    }
}

/// Converts transport diagnostics into actionable UI copy without discarding the original code.
public enum InstallErrorMapper {
    public static func map(_ error: any Error) -> InstallErrorPresentation {
        let nsError = error as NSError
        let rawCode = "\(nsError.domain):\(nsError.code) — \(nsError.localizedDescription)"
        return map(rawCode: rawCode)
    }

    public static func map(rawCode: String) -> InstallErrorPresentation {
        let value = rawCode.lowercased()
        if value.contains("rppairing") || value.contains("remote pairing") {
            return presentation(.remotePairing, rawCode, "Remote Pairing was rejected or could not establish a trusted session.", "Import a current Remote Pairing record from this device and retry.")
        }
        if value.contains("403") || value.contains("forbidden") {
            return presentation(.http403, rawCode, "The source denied access to this archive link (HTTP 403).", "Try another HTTPS source or mirror, then verify that the repository does not require a private token.")
        }
        if value.contains("misagent") {
            return presentation(.misagent, rawCode, "The device could not register the app's provisioning profile.", "Refresh the profile, verify its entitlements and device list, then reinstall.")
        }
        if value.contains("503") || value.contains("http unavailable") || value.contains("service unavailable") {
            return presentation(.http503, rawCode, "The installation service is temporarily unavailable.", "Wait briefly, check the device connection, and try again.")
        }
        if value.contains("51820") || value.contains("address already in use") || value.contains("port conflict") {
            return presentation(.loopbackPortConflict, rawCode, "Another local tunnel is already using UDP port 51820.", "Stop the other VPN or tunnel, then reconnect KagiStore's loopback tunnel.")
        }
        if value.contains("profile") || value.contains("entitlement") || value.contains("provision") {
            return presentation(.profileOrEntitlement, rawCode, "The app's profile is missing, expired, or does not authorize a required entitlement.", "Select a matching profile and remove or disable capabilities it does not authorize.")
        }
        if value.contains("afc") || value.contains("file conduit") {
            return presentation(.afc, rawCode, "The device file-conduit service could not stage the app.", "Reconnect the trusted device and ensure the pairing session is active.")
        }
        if value.contains("lockdown") || value.contains("not paired") || value.contains("pairing record") {
            return presentation(.lockdown, rawCode, "The device did not accept the Lockdown pairing session.", "Trust this computer on the device and import a fresh Lockdown pairing record.")
        }
        return presentation(.other, rawCode, "The installation operation failed.", "Review the raw diagnostic code, reconnect the device, and retry.")
    }

    private static func presentation(
        _ category: InstallErrorPresentation.Category,
        _ rawCode: String,
        _ reason: String,
        _ nextStep: String
    ) -> InstallErrorPresentation {
        InstallErrorPresentation(
            category: category,
            title: category.title,
            reason: reason,
            nextStep: nextStep,
            rawCode: rawCode
        )
    }
}

private extension InstallErrorPresentation.Category {
    var title: String {
        switch self {
        case .lockdown: "Device pairing failed"
        case .remotePairing: "Remote Pairing failed"
        case .afc: "Device file transfer failed"
        case .misagent: "Profile installation failed"
        case .http403: "Source access denied"
        case .http503: "Installation service unavailable"
        case .loopbackPortConflict: "Local tunnel port conflict"
        case .profileOrEntitlement: "Signing profile issue"
        case .other: "Installation failed"
        }
    }
}
