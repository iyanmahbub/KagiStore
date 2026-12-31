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
            ["did not publish a sha-256", "no measured sha-256"],
            "Nothing was transferred. Ask the source to publish the package's SHA-256, or import the file yourself and check it before signing."
        ),
        (
            ["is not a sha-256"],
            "The advertised digest cannot be checked against, so the transfer never started. The source has to publish the full 64-character SHA-256."
        ),
        (
            ["no authenticated device-session transport", "direct device installation"],
            "Direct device installation needs an authenticated device session, which this build does not ship. Export the signed package or use the OTA handoff instead."
        ),
        (
            ["identifier but no pairing record", "no pairing record"],
            "This device is known by an identifier only. Import its pairing record in Device Center to use a direct channel, or export the signed package."
        ),
        (
            ["select a device before starting"],
            "Choose the installation target in Device Center, then start the installation again."
        ),
        (
            ["no longer available", "is no longer"],
            "The selected device is no longer stored. Pick another device in Device Center, or import its pairing record again."
        ),
        (
            ["lockdown record", "remote pairing host identity"],
            "The stored credential is a lockdown record, not a RemotePairing host identity, so it cannot open a device session. Export the package or import a RemotePairing record."
        ),
        (
            [
                "mismatchedapplicationidentifier", "mismatched application identifier",
                "applicationidentifierentitlement",
            ],
            "A copy of this app signed with a different certificate is already installed, and iOS will not replace it. Delete the installed copy first, or sign this one with a different bundle identifier."
        ),
        (
            ["integrity could not be verified"],
            "iOS could not verify the signature. The usual cause is that this device's UDID is not in the certificate's provisioning profile, which happens after switching phones. Add the UDID to the profile, import the certificate again and re-sign."
        ),
        (
            ["applicationverificationfailed", "0xe8008018", "0xe8008015", "0xe8008016", "0xe800801c"],
            "iOS rejected the app's signature. The certificate was probably revoked or has expired, or this device's UDID is not in its profile. Check the certificate in Settings, then re-sign."
        ),
        (
            ["deviceosversiontoolow", "requires a newer version of ios", "minimumosversion"],
            "This app needs a newer iOS than this device has. Update iOS, or install an older build of the app."
        ),
        (
            ["devicefamilynotsupported", "incorrectarchitecture", "badarchitecture", "not supported on this device"],
            "This build was signed for a different device family or CPU architecture. Pick an iPhone build for an iPhone."
        ),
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

    /// Guidance for a target-selection failure, which is typed rather than
    /// parsed: the caller already knows why the installation was refused.
    public static func guidance(for error: InstallTargetError) -> String {
        switch error {
        case .channelUnavailable(let channel, _):
            if channel == .tunnel {
                return
                    "Direct device installation needs an authenticated device session, which this build does not ship. Export the signed package or use the OTA handoff instead."
            }
            return "That delivery channel cannot run right now. Choose one of the available channels in the installation target section."
        case .noDeviceSelected:
            return "Choose the installation target in Device Center, then start the installation again."
        case .deviceUnknown:
            return "The selected device is no longer stored. Pick another device in Device Center, or import its pairing record again."
        case .pairingRequired:
            return
                "This device is known by an identifier only. Import its pairing record in Device Center to use a direct channel, or export the signed package."
        case .unsupportedPairingIdentity:
            return
                "The stored credential is a lockdown record, not a RemotePairing host identity, so it cannot open a device session. Export the package or import a RemotePairing record."
        }
    }

    /// The guidance for `message`, or `nil` when nothing matches.
    ///
    /// The free-profile app limit is checked first and outside the table below,
    /// because it is not a keyword match: the device names the apps holding the
    /// slots, and that list is the actionable part of the message. Every other
    /// failure keeps the first-matching-rule behaviour.
    public static func guidance(for message: String) -> String? {
        if let limit = FreeDeveloperProfileAppLimit.parse(from: message) {
            return limit.guidance
        }
        let lowered = message.lowercased()
        for entry in table where entry.keywords.contains(where: lowered.contains) {
            return entry.guidance
        }
        return nil
    }
}
