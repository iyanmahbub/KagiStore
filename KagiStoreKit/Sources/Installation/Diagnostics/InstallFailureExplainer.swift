//
//  InstallFailureExplainer.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
/// Plain-language guidance for install errors that arrive as raw strings.
///
/// Pipeline failures often surface with signer or system wording; this
/// maps the recognizable phrases onto a concrete next step so the
/// Downloads list can say what to do, not only what broke.
public enum InstallFailureExplainer {
    private static let table: [(keywords: [String], guidance: String)] = [
        (
            ["application-identifier", "bundle identifier", "bundleidentifier"],
            "The profile's application identifier does not match this package. Choose a profile that covers the app's bundle identifier."
        ),
        (
            ["keychain-access-groups"],
            "The package requests keychain groups the profile does not grant. Edit the entitlements or pick a wider profile."
        ),
        (
            ["get-task-allow"],
            "Debug-only entitlements were requested while signing for distribution. Turn off debug entitlements in the package options."
        ),
        (
            ["provisioning profile", "expired", "not valid"],
            "The provisioning profile is expired or not valid for this device. Renew it or pick another profile."
        ),
        (
            ["icloud", "ubiquity"],
            "The package asks for iCloud entitlements the profile does not allow. Remove them in the package options or use a profile that includes them."
        ),
        (
            ["aps-environment", "push"],
            "Push entitlements are not granted by the profile. Disable push or choose a profile that supports it."
        ),
        (
            ["app groups", "appgroup"],
            "An app group is not present on the profile. Keep only the groups the profile grants in the package options."
        ),
        (
            ["entitlement"],
            "An entitlement was refused during signing. Review the package options and drop the entitlements the profile does not allow."
        ),
        (
            ["signature", "codesign", "sealed"],
            "Signing rejected the package's signature state. Re-download the package, or inject tweaks again before signing."
        ),
        (
            ["storage", "disk space", "no space"],
            "The device is out of storage. Free some space and retry."
        ),
        (
            ["revoked", "revocation"],
            "The provisioning profile was revoked. Import a renewed profile and sign the app again."
        ),
        (
            ["app id", "app-id", "too many apps", "identifier cap"],
            "The developer account hit its App ID limit. Free one up in the developer portal, or use another account."
        ),
        (
            ["ineligible", "not eligible", "device support"],
            "This device is not eligible for that profile. Pair the device again or use a profile that includes it."
        ),
        (
            ["ssl", "tls", "secure transport"],
            "The secure connection to the server failed. Check the date and time, then retry."
        ),
        (
            ["timed out", "timeout", "connection", "network", "host"],
            "The download could not reach the server. Check the connection and retry."
        ),
        (
            ["cancelled", "canceled"],
            "The install was cancelled."
        ),
    ]

    /// The guidance for `message`, or `nil` when nothing matches.
    public static func guidance(for message: String) -> String? {
        // Free-profile account limits are checked first: installd's app-limit
        // wording and Apple's certificate-slot wording are specific enough to
        // name the offending apps or the exhausted slot, which the generic
        // entitlement and App ID rules below cannot do.
        if FreeProfileAppLimit.isAppLimitError(message) {
            let blocking = FreeProfileAppLimit.blockingBundleIdentifiers(in: message) ?? []
            guard blocking.isEmpty else {
                return "This device already has the maximum number of apps signed with a free "
                    + "developer profile. Remove one of these apps, then try again: "
                    + blocking.joined(separator: ", ") + "."
            }
            return "This device already has the maximum number of apps signed with a free "
                + "developer profile. Remove one of them, then try again."
        }
        if FreeProfileAppLimit.isCertificateSlotError(message) {
            return "The developer account has no free development-certificate slot. "
                + "Revoke an unused certificate in the developer portal, or use another account."
        }
        let lowered = message.lowercased()
        for entry in table where entry.keywords.contains(where: lowered.contains) {
            return entry.guidance
        }
        return nil
    }
}
