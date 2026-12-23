//
//  RefreshReadiness.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Whether an installed app can be refreshed right now.
///
/// Refreshing needs three things at once: the package still on disk, a
/// signing identity, and a provisioning profile that covers the app and
/// has not expired. This verdict collects them in one place so the
/// library, the foreground recheck, and any future caller all read the
/// rules the same way.
public struct RefreshReadiness: Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        /// The package was removed from the library; a refresh would
        /// need a fresh download first.
        case needsPackage
        /// No signing identity is present.
        case needsIdentity
        /// A profile is required — `expired` distinguishes "none usable"
        /// from "the one we have has run out".
        case needsProfile(expired: Bool)
        /// Everything is in place; `daysRemaining` is the shortest expiry
        /// window among the covering profiles.
        case ready(daysRemaining: Int)
    }

    public let status: Status
    /// Name of the profile the verdict leaned on, when there is one.
    public let profileName: String?

    public init(status: Status, profileName: String? = nil) {
        self.status = status
        self.profileName = profileName
    }

    /// Builds the verdict from the raw ingredients of one library entry.
    public static func evaluate(
        hasPackage: Bool,
        hasIdentity: Bool,
        profile: ProvisioningProfile?
    ) -> RefreshReadiness {
        guard hasPackage else {
            return RefreshReadiness(status: .needsPackage)
        }
        guard hasIdentity else {
            return RefreshReadiness(status: .needsIdentity)
        }
        guard let profile else {
            return RefreshReadiness(status: .needsProfile(expired: false))
        }
        guard profile.isValid() else {
            return RefreshReadiness(
                status: .needsProfile(expired: true),
                profileName: profile.name)
        }
        return RefreshReadiness(
            status: .ready(daysRemaining: profile.daysRemaining()),
            profileName: profile.name)
    }

    public var isReady: Bool {
        if case .ready = status { return true }
        return false
    }

    /// True when a foreground transition should re-run the check — only
    /// a profile clock can flip the verdict without user action.
    public var requiresForegroundRecheck: Bool {
        isReady
    }

    /// The one-line summary shown to the user.
    public var summary: String {
        switch status {
        case .needsPackage:
            return "The package is gone from the library, so a refresh would need a fresh download."
        case .needsIdentity:
            return "Import a certificate or sign in with an Apple ID to refresh this app."
        case .needsProfile(true):
            return "The covering profile has expired; import a renewed profile to refresh."
        case .needsProfile(false):
            return "Import a provisioning profile that covers this app to enable refresh."
        case .ready(let days):
            guard let profileName else {
                return "Ready to refresh: \(days) day\(days == 1 ? "" : "s") of profile validity left."
            }
            if days <= 2 {
                return "Refresh in the next 48 hours: \(profileName) has \(days) day\(days == 1 ? "" : "s") left."
            }
            return "Ready to refresh: \(profileName) has \(days) day\(days == 1 ? "" : "s") left."
        }
    }
}
