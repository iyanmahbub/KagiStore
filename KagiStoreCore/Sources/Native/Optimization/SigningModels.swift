// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Storage

/// Outcome of comparing a device UDID against a `.mobileprovision` file.
public struct UDIDMatchResult: Codable, Equatable, Hashable, Sendable {
    public var distributionKind: ProvisioningDistributionKind
    public var provisionsAllDevices: Bool
    public var provisionedDevices: [String]
    public var matchedDeviceUDID: String?
    public var isDeviceIncluded: Bool
    public var teamIdentifier: String?
    public var teamName: String?
    public var applicationIdentifierPattern: String?
    public var appGroups: [String]
    public var entitlementKeys: [String]
    public var expirationDate: Date?

    public init(
        distributionKind: ProvisioningDistributionKind,
        provisionsAllDevices: Bool,
        provisionedDevices: [String],
        matchedDeviceUDID: String?,
        isDeviceIncluded: Bool,
        teamIdentifier: String? = nil,
        teamName: String? = nil,
        applicationIdentifierPattern: String? = nil,
        appGroups: [String] = [],
        entitlementKeys: [String] = [],
        expirationDate: Date? = nil
    ) {
        self.distributionKind = distributionKind
        self.provisionsAllDevices = provisionsAllDevices
        self.provisionedDevices = provisionedDevices
        self.matchedDeviceUDID = matchedDeviceUDID
        self.isDeviceIncluded = isDeviceIncluded
        self.teamIdentifier = teamIdentifier
        self.teamName = teamName
        self.applicationIdentifierPattern = applicationIdentifierPattern
        self.appGroups = appGroups
        self.entitlementKeys = entitlementKeys
        self.expirationDate = expirationDate
    }
}

/// Appearance override injected into `Info.plist` when signing.
public enum AppearanceOverride: String, Codable, CaseIterable, Hashable, Sendable {
    case automatic
    case light
    case dark

    public var displayTitle: String {
        switch self {
        case .automatic: "System Default"
        case .light: "Force Light"
        case .dark: "Force Dark"
        }
    }
}

/// Pre-sign validation warning or blocking failure.
public struct PreSignIssue: Codable, Identifiable, Equatable, Hashable, Sendable {
    public enum Severity: String, Codable, Hashable, Sendable {
        case warning
        case error
    }

    public enum Code: String, Codable, Hashable, Sendable {
        case minimumOSIncompatible
        case fairPlayEncrypted
        case deviceUDIDMissing
        case expiredCertificate
        case expiredProfile
        case revokedCertificate
        case missingExecutable
        case applicationIdentifierMismatch
        case unauthorizedEntitlement
        case invalidBundleIdentifier
        case malformedMachO
        case unsupportedArchitecture
        case extensionBundleInvalid
        case extensionProfileMissing
        case extensionProfileFallback
        case extensionProfileInvalid
        case certificateNotAuthorized
    }

    public var id: String { "\(severity.rawValue):\(code.rawValue):\(message)" }
    public var severity: Severity
    public var code: Code
    public var message: String

    public init(severity: Severity, code: Code, message: String) {
        self.severity = severity
        self.code = code
        self.message = message
    }
}

/// Summary produced by pre-sign inspection of an unpacked or archived app.
public struct PreSignValidationReport: Codable, Equatable, Hashable, Sendable {
    public var bundleIdentifier: String
    public var displayName: String
    public var version: String
    public var buildNumber: String?
    public var minimumOSVersion: String?
    public var isFairPlayEncrypted: Bool
    public var issues: [PreSignIssue]
    public var udidMatch: UDIDMatchResult?
    public var architectures: [String]
    public var auditedExtensionCount: Int

    public var canProceed: Bool {
        !issues.contains { $0.severity == .error }
    }

    public init(
        bundleIdentifier: String,
        displayName: String,
        version: String,
        minimumOSVersion: String?,
        buildNumber: String? = nil,
        isFairPlayEncrypted: Bool,
        issues: [PreSignIssue],
        udidMatch: UDIDMatchResult? = nil,
        architectures: [String] = [],
        auditedExtensionCount: Int = 0
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.version = version
        self.buildNumber = buildNumber
        self.minimumOSVersion = minimumOSVersion
        self.isFairPlayEncrypted = isFairPlayEncrypted
        self.issues = issues
        self.udidMatch = udidMatch
        self.architectures = architectures
        self.auditedExtensionCount = auditedExtensionCount
    }
}

/// IPA Slimmer and App Cloner options applied before code-signing.
public struct IPASlimmingOptions: Codable, Equatable, Hashable, Sendable {
    public var stripWatchApps: Bool
    public var stripUnusedLocalizations: Bool
    public var retainedLocalizations: [String]
    public var cloneSuffix: String?
    public var enablePPQProtection: Bool
    public var ppqToken: String?

    public init(
        stripWatchApps: Bool = false,
        stripUnusedLocalizations: Bool = false,
        retainedLocalizations: [String] = ["Base", "en"],
        cloneSuffix: String? = nil,
        enablePPQProtection: Bool = false,
        ppqToken: String? = nil
    ) {
        self.stripWatchApps = stripWatchApps
        self.stripUnusedLocalizations = stripUnusedLocalizations
        self.retainedLocalizations = retainedLocalizations
        self.cloneSuffix = cloneSuffix
        self.enablePPQProtection = enablePPQProtection
        self.ppqToken = ppqToken
    }
}

/// Result of slimming and bundle-identifier rewriting on a staged `.app` bundle.
public struct IPASlimmingReport: Codable, Equatable, Hashable, Sendable {
    public var originalBundleIdentifier: String
    public var effectiveBundleIdentifier: String
    public var removedRelativePaths: [String]
    public var reclaimedBytes: Int64

    public init(
        originalBundleIdentifier: String,
        effectiveBundleIdentifier: String,
        removedRelativePaths: [String],
        reclaimedBytes: Int64
    ) {
        self.originalBundleIdentifier = originalBundleIdentifier
        self.effectiveBundleIdentifier = effectiveBundleIdentifier
        self.removedRelativePaths = removedRelativePaths
        self.reclaimedBytes = reclaimedBytes
    }
}

/// Extension-specific provisioning profile mapping keyed by extension bundle identifier or name.
public struct ExtensionProvisioningAssignment: Codable, Equatable, Hashable, Sendable {
    public var extensionIdentifier: String
    public var mobileProvisionURL: URL

    public init(extensionIdentifier: String, mobileProvisionURL: URL) {
        self.extensionIdentifier = extensionIdentifier
        self.mobileProvisionURL = mobileProvisionURL
    }
}

/// Complete configuration passed to `CertificateSigningService` or `AppleIDSigningService`.
public struct SigningConfiguration: Codable, Equatable, Hashable, Sendable {
    public var customBundleIdentifier: String?
    public var customDisplayName: String?
    public var customVersion: String?
    public var customIconPNGData: Data?
    public var customEntitlementsXML: String?
    /// Explicit App Groups selected from the active provisioning profile; nil preserves profile defaults.
    public var selectedAppGroups: [String]?
    public var appearanceOverride: AppearanceOverride
    public var enableFilesAccess: Bool
    public var enableLiquidGlassCompatibility: Bool
    /// Optional `MinimumOSVersion` rewrite (for example "15.0") so older devices can install.
    /// Nil leaves the bundle untouched.
    public var minimumOSVersionOverride: String?
    public var slimmingOptions: IPASlimmingOptions
    public var extensionProfiles: [ExtensionProvisioningAssignment]
    public var strippedExtensionIdentifiers: [String]
    public var removeUncoveredExtensions: Bool
    public var tweaks: [TweakItem]

    public init(
        customBundleIdentifier: String? = nil,
        customDisplayName: String? = nil,
        customVersion: String? = nil,
        customIconPNGData: Data? = nil,
        customEntitlementsXML: String? = nil,
        selectedAppGroups: [String]? = nil,
        appearanceOverride: AppearanceOverride = .automatic,
        enableFilesAccess: Bool = false,
        enableLiquidGlassCompatibility: Bool = false,
        minimumOSVersionOverride: String? = nil,
        slimmingOptions: IPASlimmingOptions = IPASlimmingOptions(),
        extensionProfiles: [ExtensionProvisioningAssignment] = [],
        strippedExtensionIdentifiers: [String] = [],
        removeUncoveredExtensions: Bool = false,
        tweaks: [TweakItem] = []
    ) {
        self.customBundleIdentifier = customBundleIdentifier
        self.customDisplayName = customDisplayName
        self.customVersion = customVersion
        self.customIconPNGData = customIconPNGData
        self.customEntitlementsXML = customEntitlementsXML
        self.selectedAppGroups = selectedAppGroups
        self.appearanceOverride = appearanceOverride
        self.enableFilesAccess = enableFilesAccess
        self.enableLiquidGlassCompatibility = enableLiquidGlassCompatibility
        self.minimumOSVersionOverride = minimumOSVersionOverride
        self.slimmingOptions = slimmingOptions
        self.extensionProfiles = extensionProfiles
        self.strippedExtensionIdentifiers = strippedExtensionIdentifiers
        self.removeUncoveredExtensions = removeUncoveredExtensions
        self.tweaks = tweaks
    }
}

/// Output artifact produced by signing an `.ipa` archive.
public struct SignedArchiveArtifact: Codable, Equatable, Hashable, Sendable {
    public var signedIPAURL: URL
    public var bundleIdentifier: String
    public var displayName: String
    public var version: String
    public var buildNumber: String?
    public var signingIdentityName: String
    public var teamIdentifier: String?
    public var expirationDate: Date?
    public var signedViaAppleID: Bool
    public var injectedTweakNames: [String]
    public var reclaimedBytes: Int64

    public init(
        signedIPAURL: URL,
        bundleIdentifier: String,
        displayName: String,
        version: String,
        buildNumber: String? = nil,
        signingIdentityName: String,
        teamIdentifier: String? = nil,
        expirationDate: Date? = nil,
        signedViaAppleID: Bool = false,
        injectedTweakNames: [String] = [],
        reclaimedBytes: Int64 = 0
    ) {
        self.signedIPAURL = signedIPAURL
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.version = version
        self.buildNumber = buildNumber
        self.signingIdentityName = signingIdentityName
        self.teamIdentifier = teamIdentifier
        self.expirationDate = expirationDate
        self.signedViaAppleID = signedViaAppleID
        self.injectedTweakNames = injectedTweakNames
        self.reclaimedBytes = reclaimedBytes
    }
}

/// Authenticated Free Apple ID developer session metadata (excluding secret tokens).
public struct AppleIDAccountSummary: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var appleIDEmail: String
    public var teamIdentifier: String
    public var teamName: String
    public var certificateSerialNumber: String
    public var expirationDate: Date
    public var registeredAppIDCount: Int
    public var maxWeeklyAppIDs: Int
    public var anisetteServerURL: URL

    public init(
        id: UUID = UUID(),
        appleIDEmail: String,
        teamIdentifier: String,
        teamName: String,
        certificateSerialNumber: String,
        expirationDate: Date,
        registeredAppIDCount: Int = 0,
        maxWeeklyAppIDs: Int = 10,
        anisetteServerURL: URL
    ) {
        self.id = id
        self.appleIDEmail = appleIDEmail
        self.teamIdentifier = teamIdentifier
        self.teamName = teamName
        self.certificateSerialNumber = certificateSerialNumber
        self.expirationDate = expirationDate
        self.registeredAppIDCount = registeredAppIDCount
        self.maxWeeklyAppIDs = maxWeeklyAppIDs
        self.anisetteServerURL = anisetteServerURL
    }
}
