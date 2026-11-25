// Copyright (c) KagiStore. All rights reserved.

import Archives
import Foundation
import KagiStoreDomain
import MachO
import Storage
import Zsign

/// Abstraction over the C/C++ `Zsign` signer so unit tests can verify bundle customization and extension matching deterministically.
public protocol ZsignExecuting: Sendable {
    func signBundle(
        appPath: String,
        provisionPath: String,
        p12Path: String,
        p12Password: String,
        entitlementsPath: String,
        customIdentifier: String,
        customDisplayName: String,
        customVersion: String,
        adhoc: Bool,
        removeProvision: Bool
    ) -> Bool
}

/// Production C/C++ `Zsign` bridge backed by the `Zsign` SwiftPM target.
public struct NativeZsignExecutor: ZsignExecuting {
    public init() {}

    public func signBundle(
        appPath: String,
        provisionPath: String,
        p12Path: String,
        p12Password: String,
        entitlementsPath: String,
        customIdentifier: String,
        customDisplayName: String,
        customVersion: String,
        adhoc: Bool,
        removeProvision: Bool
    ) -> Bool {
        Zsign.sign(
            appPath: appPath,
            provisionPath: provisionPath,
            p12Path: p12Path,
            p12Password: p12Password,
            entitlementsPath: entitlementsPath,
            customIdentifier: customIdentifier,
            customName: customDisplayName,
            customVersion: customVersion,
            adhoc: adhoc,
            removeProvision: removeProvision
        )
    }
}

/// Signs `.ipa` archives and staged `.app` bundles using a `.p12` certificate + `.mobileprovision` via C/C++ `Zsign`.
public struct CertificateSigningService: Signing.Service, Sendable {
    private let zsignExecutor: any ZsignExecuting
    private let preSignValidator: PreSignValidator
    private let ipaSlimmer: IPASlimmer
    private let tweakService: TweakLibraryService

    public init(
        zsignExecutor: any ZsignExecuting = NativeZsignExecutor(),
        preSignValidator: PreSignValidator = PreSignValidator(),
        ipaSlimmer: IPASlimmer = IPASlimmer(),
        tweakService: TweakLibraryService = TweakLibraryService()
    ) {
        self.zsignExecutor = zsignExecutor
        self.preSignValidator = preSignValidator
        self.ipaSlimmer = ipaSlimmer
        self.tweakService = tweakService
    }

    public func start() async throws {}

    /// Signs an `.ipa` archive with `.p12` credentials, `.mobileprovision` profile(s), tweaks, slimming, and bundle customizations.
    public func signIPA(
        archiveURL: URL,
        p12Data: Data,
        p12Password: String,
        mobileProvisionData: Data,
        configuration: SigningConfiguration = SigningConfiguration(),
        hostOSVersion: String = "18.0",
        deviceUDID: String? = nil,
        revocationStatus: RevocationStatus? = nil,
        outputDirectory: URL? = nil
    ) async throws -> SignedArchiveArtifact {
        let fileManager = FileManager.default
        let workDir = fileManager.temporaryDirectory.appendingPathComponent("KagiSign-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: workDir) }

        let extractedDir = workDir.appendingPathComponent("extracted", isDirectory: true)
        try ZipArchiveService.extractArchive(at: archiveURL, to: extractedDir, fileManager: fileManager)

        guard let appBundleURL = extractedDir.firstPayloadAppBundle(fileManager: fileManager) else {
            throw KagiError.invalidInput("The IPA archive does not contain a Payload/*.app bundle.")
        }

        // Extract certificate metadata for expiration & identity naming
        let certSummary = OCSPRevocationChecker.extractCertificatesFromPKCS12(data: p12Data, password: p12Password)
            .flatMap { try? OCSPRevocationChecker.parseCertificate(der: $0.leaf) }

        // 1. Pre-sign validation
        let validation = try preSignValidator.validate(
            appBundleURL: appBundleURL,
            hostOSVersion: hostOSVersion,
            deviceUDID: deviceUDID,
            mobileProvisionData: mobileProvisionData,
            certificateExpirationDate: certSummary?.notAfter,
            revocationStatus: revocationStatus,
            customEntitlementsXML: configuration.customEntitlementsXML,
            minimumOSVersionOverride: configuration.minimumOSVersionOverride
        )
        if let blockingError = validation.issues.first(where: { $0.severity == .error }) {
            throw KagiError.invalidInput(blockingError.message)
        }

        // 2. Apply IPA Slimmer & App Cloner / PPQ bundle ID rewrites
        let slimReport = try ipaSlimmer.apply(
            to: appBundleURL,
            customBundleIdentifier: configuration.customBundleIdentifier,
            options: configuration.slimmingOptions,
            fileManager: fileManager
        )

        // 3. Apply Info.plist appearance, Files access, Liquid Glass compatibility, display name, version, and custom icon
        try Self.applyBundleCustomizations(
            to: appBundleURL,
            configuration: configuration,
            fileManager: fileManager
        )

        // 4. Inject enabled tweaks via TweakLibraryService before Zsign computes CodeResources & Mach-O signatures
        let injectedTweaks = try tweakService.inject(configuration.tweaks, intoAppBundle: appBundleURL)

        // 5. Write temporary .p12, .mobileprovision, and optional custom entitlements XML
        let credsDir = workDir.appendingPathComponent("credentials", isDirectory: true)
        try fileManager.createDirectory(at: credsDir, withIntermediateDirectories: true)

        let p12URL = credsDir.appendingPathComponent("identity.p12")
        let provURL = credsDir.appendingPathComponent("profile.mobileprovision")
        try p12Data.write(to: p12URL, options: .atomic)
        try mobileProvisionData.write(to: provURL, options: .atomic)

        var entitlementsPath = ""
        if let customEntXML = configuration.customEntitlementsXML?.trimmingCharacters(in: .whitespacesAndNewlines),
           !customEntXML.isEmpty {
            let entData = Data(customEntXML.utf8)
            guard (try? PropertyListSerialization.propertyList(from: entData, format: nil)) is [String: Any] else {
                throw KagiError.invalidInput("Custom entitlements XML is not a valid property list dictionary.")
            }
            let entURL = credsDir.appendingPathComponent("custom.entitlements")
            try entData.write(to: entURL, options: .atomic)
            entitlementsPath = entURL.path
        }

        // 6. Match and sign separate extension provisioning profiles first (or strip uncovered extensions if requested)
        try signOrFilterAppExtensions(
            in: appBundleURL,
            p12URL: p12URL,
            p12Password: p12Password,
            mainProvisionData: mobileProvisionData,
            extensionProfiles: configuration.extensionProfiles,
            removeUncoveredExtensions: configuration.removeUncoveredExtensions,
            workDirectory: credsDir,
            fileManager: fileManager
        )

        // 7. Sign root application bundle via Zsign
        let signedOK = zsignExecutor.signBundle(
            appPath: appBundleURL.path,
            provisionPath: provURL.path,
            p12Path: p12URL.path,
            p12Password: p12Password,
            entitlementsPath: entitlementsPath,
            customIdentifier: slimReport.effectiveBundleIdentifier,
            customDisplayName: configuration.customDisplayName ?? "",
            customVersion: configuration.customVersion ?? "",
            adhoc: false,
            removeProvision: false
        )
        guard signedOK else {
            throw KagiError.invalidInput("Code signing failed while sealing \(appBundleURL.lastPathComponent).")
        }

        // 8. Read final metadata & repack .ipa
        let finalInfoData = try Data(contentsOf: appBundleURL.appendingPathComponent("Info.plist"))
        let finalInfo = (try PropertyListSerialization.propertyList(from: finalInfoData, format: nil) as? [String: Any]) ?? [:]
        let finalDisplayName = (finalInfo["CFBundleDisplayName"] as? String)
            ?? (finalInfo["CFBundleName"] as? String)
            ?? validation.displayName
        let finalVersion = (finalInfo["CFBundleShortVersionString"] as? String) ?? validation.version

        let destDir = outputDirectory ?? fileManager.temporaryDirectory
        try fileManager.createDirectory(at: destDir, withIntermediateDirectories: true)
        let safeStem = finalDisplayName
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: "-")
        let outName = "\(safeStem.isEmpty ? "SignedApp" : safeStem)-\(finalVersion)-\(UUID().uuidString.prefix(6)).ipa"
        let signedIPAURL = destDir.appendingPathComponent(outName)
        try ZipArchiveService.createArchive(from: extractedDir, to: signedIPAURL, fileManager: fileManager)

        let profileExpiry = validation.udidMatch?.expirationDate
        let certExpiry = certSummary?.notAfter
        let effectiveExpiration: Date?
        if let profileExpiry, let certExpiry {
            effectiveExpiration = min(profileExpiry, certExpiry)
        } else {
            effectiveExpiration = profileExpiry ?? certExpiry
        }

        return SignedArchiveArtifact(
            signedIPAURL: signedIPAURL,
            bundleIdentifier: slimReport.effectiveBundleIdentifier,
            displayName: finalDisplayName,
            version: finalVersion,
            signingIdentityName: certSummary?.commonName ?? validation.udidMatch?.teamName ?? "Developer Certificate",
            teamIdentifier: validation.udidMatch?.teamIdentifier,
            expirationDate: effectiveExpiration,
            signedViaAppleID: false,
            injectedTweakNames: injectedTweaks,
            reclaimedBytes: slimReport.reclaimedBytes
        )
    }

    // MARK: - Bundle Patching & Extension Provisioning

    /// Accepts dotted numeric versions only (`"15"`, `"15.0"`, `"16.4.1"`) so a typo cannot
    /// write an uninstallable value into `MinimumOSVersion`.
    static func isValidVersionNumber(_ value: String) -> Bool {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return false }
        return parts.allSatisfy { part in !part.isEmpty && part.allSatisfy(\.isNumber) }
    }

    public static func applyBundleCustomizations(
        to appBundleURL: URL,
        configuration: SigningConfiguration,
        fileManager: FileManager = .default
    ) throws {
        let infoURL = appBundleURL.appendingPathComponent("Info.plist")
        guard let infoData = try? Data(contentsOf: infoURL),
              var info = try? PropertyListSerialization.propertyList(
                  from: infoData,
                  options: [.mutableContainersAndLeaves],
                  format: nil
              ) as? [String: Any] else {
            throw KagiError.invalidInput("Missing or invalid Info.plist in \(appBundleURL.lastPathComponent).")
        }

        if let displayName = configuration.customDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines), !displayName.isEmpty {
            info["CFBundleDisplayName"] = displayName
            info["CFBundleName"] = displayName
        }

        if let customVersion = configuration.customVersion?.trimmingCharacters(in: .whitespacesAndNewlines), !customVersion.isEmpty {
            info["CFBundleShortVersionString"] = customVersion
            info["CFBundleVersion"] = customVersion
        }

        // Appearance override
        switch configuration.appearanceOverride {
        case .automatic:
            break
        case .light:
            info["UIUserInterfaceStyle"] = "Light"
        case .dark:
            info["UIUserInterfaceStyle"] = "Dark"
        }

        // Files app access & iTunes file sharing
        if configuration.enableFilesAccess {
            info["UIFileSharingEnabled"] = true
            info["UISupportsDocumentBrowser"] = true
            info["LSSupportsOpeningDocumentsInPlace"] = true
        }

        // Minimum iOS version override (lets older devices install)
        if let rawMinimum = configuration.minimumOSVersionOverride?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawMinimum.isEmpty,
           Self.isValidVersionNumber(rawMinimum) {
            info["MinimumOSVersion"] = rawMinimum
        }

        // Liquid Glass compatibility mode
        if configuration.enableLiquidGlassCompatibility {
            info["UIDesignRequiresCompatibility"] = true
            if let execName = info["CFBundleExecutable"] as? String {
                let execURL = appBundleURL.appendingPathComponent(execName)
                if let execData = try? Data(contentsOf: execURL),
                   let patchedExec = try? TweakDependencyInspector.patchBuildVersionSDK(in: execData, sdkVersion: 0x001A0000) {
                    try? patchedExec.write(to: execURL, options: .atomic)
                }
            }
        }

        // Custom icon PNG injection
        if let iconData = configuration.customIconPNGData, !iconData.isEmpty {
            let iconFileName = "KagiCustomAppIcon60x60@3x.png"
            let iconURL = appBundleURL.appendingPathComponent(iconFileName)
            try iconData.write(to: iconURL, options: .atomic)

            let primaryDict: [String: Any] = [
                "CFBundleIconFiles": ["KagiCustomAppIcon60x60"],
                "UIPrerenderedIcon": false
            ]
            info["CFBundleIcons"] = ["CFBundlePrimaryIcon": primaryDict]
            info["CFBundleIcons~ipad"] = ["CFBundlePrimaryIcon": primaryDict]
            info["CFBundleIconFile"] = iconFileName
        }

        let serialized = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try serialized.write(to: infoURL, options: .atomic)
    }

    private func signOrFilterAppExtensions(
        in appBundleURL: URL,
        p12URL: URL,
        p12Password: String,
        mainProvisionData: Data,
        extensionProfiles: [ExtensionProvisioningAssignment],
        removeUncoveredExtensions: Bool,
        workDirectory: URL,
        fileManager: FileManager
    ) throws {
        let matcher = UDIDMatcher()
        let mainProfileMatch = try? matcher.evaluate(mobileProvisionData: mainProvisionData, deviceUDID: nil)
        let isWildcardMainProfile = mainProfileMatch?.applicationIdentifierPattern?.hasSuffix(".*") == true

        for folder in ["PlugIns", "Extensions"] {
            let dir = appBundleURL.appendingPathComponent(folder, isDirectory: true)
            guard fileManager.fileExists(atPath: dir.path),
                  let items = try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
                continue
            }

            for extURL in items where extURL.pathExtension.lowercased() == "appex" {
                let infoURL = extURL.appendingPathComponent("Info.plist")
                let extInfo = (try? Data(contentsOf: infoURL))
                    .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
                let extBundleID = (extInfo?["CFBundleIdentifier"] as? String) ?? extURL.deletingPathExtension().lastPathComponent
                let extFileName = extURL.lastPathComponent

                let matchedAssignment = extensionProfiles.first { assignment in
                    assignment.extensionIdentifier == extBundleID
                        || assignment.extensionIdentifier == extFileName
                        || extBundleID.hasSuffix(".\(assignment.extensionIdentifier)")
                }

                if let matchedAssignment,
                   let extProvData = try? Data(contentsOf: matchedAssignment.mobileProvisionURL) {
                    let stagedProvURL = workDirectory.appendingPathComponent("ext-\(UUID().uuidString).mobileprovision")
                    try extProvData.write(to: stagedProvURL, options: .atomic)
                    let extSigned = zsignExecutor.signBundle(
                        appPath: extURL.path,
                        provisionPath: stagedProvURL.path,
                        p12Path: p12URL.path,
                        p12Password: p12Password,
                        entitlementsPath: "",
                        customIdentifier: extBundleID,
                        customDisplayName: "",
                        customVersion: "",
                        adhoc: false,
                        removeProvision: false
                    )
                    if !extSigned {
                        throw KagiError.invalidInput("Failed to sign app extension \(extFileName) with its assigned provisioning profile.")
                    }
                } else if isWildcardMainProfile, let teamID = mainProfileMatch?.teamIdentifier {
                    // Explicit wildcard extension entitlement synthesis so Zsign does not sign .appex with literal TEAMID.*
                    let extEntDict: [String: Any] = [
                        "application-identifier": "\(teamID).\(extBundleID)",
                        "com.apple.developer.team-identifier": teamID,
                        "get-task-allow": (mainProfileMatch?.distributionKind == .development)
                    ]
                    let extEntURL = workDirectory.appendingPathComponent("ext-\(UUID().uuidString).entitlements")
                    let extProvURL = workDirectory.appendingPathComponent("main-wildcard.mobileprovision")
                    try mainProvisionData.write(to: extProvURL, options: .atomic)
                    let entXML = try PropertyListSerialization.data(fromPropertyList: extEntDict, format: .xml, options: 0)
                    try entXML.write(to: extEntURL, options: .atomic)
                    _ = zsignExecutor.signBundle(
                        appPath: extURL.path,
                        provisionPath: extProvURL.path,
                        p12Path: p12URL.path,
                        p12Password: p12Password,
                        entitlementsPath: extEntURL.path,
                        customIdentifier: extBundleID,
                        customDisplayName: "",
                        customVersion: "",
                        adhoc: false,
                        removeProvision: false
                    )
                } else if removeUncoveredExtensions {
                    try fileManager.removeItem(at: extURL)
                }
            }
        }
    }
}
