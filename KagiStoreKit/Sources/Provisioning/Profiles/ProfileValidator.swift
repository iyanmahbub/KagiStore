//
//  ProfileValidator.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Reads a provisioning profile and says what it authorizes — and what it does not.
///
/// The signing preflight already refused unusable profiles, one `throw` at a time: the
/// first problem ended the check, so a user with an expired profile never learned that the
/// certificate was also unauthorized. This validator collects every finding, sorts them
/// into blocking and advisory, and names the profile's own kind, because "expired" and
/// "this is an App Store profile and cannot install on a device" are different refusals
/// that used to read the same.
///
/// Every rule here delegates to a predicate that already exists on `ProvisioningProfile`.
/// Nothing is re-derived, so a change to how coverage or eligibility is understood moves
/// once.
public enum ProfileValidator {

    /// What the profile is for, derived from what it contains.
    ///
    /// A profile with a device list and `get-task-allow` is a development profile; with a
    /// device list and no `get-task-allow`, ad hoc; with no device list but
    /// `ProvisionsAllDevices`, enterprise; with neither, a distribution profile. When the
    /// entitlements cannot be read, a device-list profile is reported as `unknown` rather
    /// than guessed into one of the two, because the difference changes what the user is
    /// allowed to expect.
    public enum Kind: String, Equatable, Sendable, CaseIterable {
        case development
        case adHoc
        case enterprise
        case appStore
        case unknown

        public var title: String {
            switch self {
            case .development: return "Development"
            case .adHoc: return "Ad Hoc"
            case .enterprise: return "Enterprise"
            case .appStore: return "App Store"
            case .unknown: return "Unrecognized"
            }
        }

        /// Whether an app signed with this profile can be installed on a device.
        ///
        /// Only the three device-scoped kinds can. App Store profiles are for submission,
        /// and an unrecognized profile is not claimed to work.
        public var installsOnDevice: Bool {
            switch self {
            case .development, .adHoc, .enterprise: return true
            case .appStore, .unknown: return false
            }
        }
    }

    public enum Severity: String, Equatable, Sendable {
        /// The profile cannot be used for this package.
        case blocking
        /// Worth saying; not a reason to refuse.
        case advisory
    }

    public struct Finding: Equatable, Sendable, Identifiable {
        public enum Code: String, Equatable, Sendable {
            case signatureUnverified
            case expired
            case createdInFuture
            case bundleNotCovered
            case teamMismatch
            case applicationIdentifierMissing
            case applicationIdentifierPrefixMismatch
            case certificateNotAuthorized
            case deviceNotIncluded
            case deviceScopedProfileWithoutDevice
            case distributionProfileCannotInstall
        }

        public let code: Code
        public let severity: Severity
        public let message: String

        public var id: String { code.rawValue + ":" + message }
    }

    public struct Report: Equatable, Sendable {
        public let kind: Kind
        public let findings: [Finding]

        public var blockingFindings: [Finding] { findings.filter { $0.severity == .blocking } }
        public var advisoryFindings: [Finding] { findings.filter { $0.severity == .advisory } }
        public var isUsable: Bool { blockingFindings.isEmpty }

        /// The blocking reasons, in order, for a single user-facing sentence.
        public var summary: String {
            blockingFindings.isEmpty
                ? "The \(kind.title.lowercased()) profile authorizes this bundle."
                : blockingFindings.map(\.message).joined(separator: " ")
        }
    }

    // MARK: - Kind

    public static func kind(of profile: ProvisioningProfile) -> Kind {
        if profile.provisionsAllDevices, profile.provisionedDevices?.isEmpty ?? true {
            return .enterprise
        }
        guard let devices = profile.provisionedDevices, !devices.isEmpty else {
            // No devices and not universal: a distribution profile. `get-task-allow` is
            // not required here, so this remains a statement about the device list.
            return profile.provisionsAllDevices ? .enterprise : .appStore
        }
        guard let getTaskAllow = profile.entitlements["get-task-allow"] as? Bool else {
            return .unknown
        }
        return getTaskAllow ? .development : .adHoc
    }

    // MARK: - Validation

    public static func validate(
        _ profile: ProvisioningProfile,
        bundleIdentifier: String,
        teamIdentifier: String?,
        certificateDER: Data?,
        deviceUDID: String?,
        requiredForInstall: Bool = false,
        now: Date = Date()
    ) -> Report {
        var findings: [Finding] = []
        let kind = Self.kind(of: profile)

        if !profile.signatureVerified {
            findings.append(
                Finding(
                    code: .signatureUnverified,
                    severity: .blocking,
                    message: "The profile's signature could not be verified."))
        }
        if profile.expirationDate <= now {
            findings.append(
                Finding(
                    code: .expired,
                    severity: .blocking,
                    message: "The profile expired on "
                        + profile.expirationDate.formatted(date: .abbreviated, time: .omitted)
                        + "."))
        }
        if let created = profile.creationDate, created > now {
            findings.append(
                Finding(
                    code: .createdInFuture,
                    severity: .advisory,
                    message: "The profile is dated in the future; check the device clock."))
        }
        if !profile.covers(bundleIdentifier: bundleIdentifier) {
            findings.append(
                Finding(
                    code: .bundleNotCovered,
                    severity: .blocking,
                    message: "The profile does not cover \(bundleIdentifier)."))
        }
        if let teamIdentifier, !teamIdentifier.isEmpty,
            !profile.matches(teamIdentifier: teamIdentifier)
        {
            findings.append(
                Finding(
                    code: .teamMismatch,
                    severity: .blocking,
                    message: "The profile's team does not match the certificate's team "
                        + teamIdentifier + "."))
        }
        if let applicationIdentifier = profile.applicationIdentifier,
            !applicationIdentifier.isEmpty
        {
            if let prefix = profile.applicationIdentifierPrefix, !prefix.isEmpty,
                !applicationIdentifier.hasPrefix(prefix + ".")
            {
                findings.append(
                    Finding(
                        code: .applicationIdentifierPrefixMismatch,
                        severity: .blocking,
                        message: "The profile's application identifier is not in its own prefix "
                            + prefix + "."))
            }
        } else {
            findings.append(
                Finding(
                    code: .applicationIdentifierMissing,
                    severity: .blocking,
                    message: "The profile carries no application identifier."))
        }
        if let certificateDER,
            !profile.developerCertificates.contains(certificateDER)
        {
            findings.append(
                Finding(
                    code: .certificateNotAuthorized,
                    severity: .blocking,
                    message: "The profile does not list the selected certificate."))
        }
        if let deviceUDID, !deviceUDID.isEmpty,
            !profile.isEligible(forDeviceUDID: deviceUDID)
        {
            findings.append(
                Finding(
                    code: .deviceNotIncluded,
                    severity: .blocking,
                    message: "The profile does not include the device "
                        + deviceUDID + "."))
        }
        if (deviceUDID ?? "").isEmpty, kind == .development || kind == .adHoc {
            findings.append(
                Finding(
                    code: .deviceScopedProfileWithoutDevice,
                    severity: .advisory,
                    message: "This \(kind.title.lowercased()) profile only installs on the devices it lists."))
        }
        if requiredForInstall, !kind.installsOnDevice {
            findings.append(
                Finding(
                    code: .distributionProfileCannotInstall,
                    severity: .blocking,
                    message: "A \(kind.title.lowercased()) profile cannot install on a device."))
        }
        return Report(kind: kind, findings: findings)
    }
}
