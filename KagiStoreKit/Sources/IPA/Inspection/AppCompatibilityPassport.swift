//
//  AppCompatibilityPassport.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation

/// Evidence-based, export-safe compatibility assessment for an IPA/TIPA.
/// It summarizes static package inspection and explicitly supplied device and
/// signing evidence; it never substitutes for `SigningEligibility`.
public struct AppCompatibilityPassport: Codable, Sendable, Equatable {
    public enum Status: String, Codable, Sendable, Equatable {
        case verifiedCompatible
        case blocked
        case potential
        case unknown
        case notChecked
    }

    public enum EvidenceKind: String, Codable, Sendable {
        case staticPackage
        case availableDevice
        case signingEnvironment
        case installation
    }

    public struct Finding: Codable, Sendable, Equatable, Identifiable {
        public let id: String
        public let status: Status
        public let evidenceKind: EvidenceKind
        public let component: String
        public let message: String
        public let evidence: String
        public let action: String?

        public init(
            id: String, status: Status, evidenceKind: EvidenceKind,
            component: String, message: String, evidence: String,
            action: String? = nil
        ) {
            self.id = id
            self.status = status
            self.evidenceKind = evidenceKind
            self.component = component
            self.message = message
            self.evidence = evidence
            self.action = action
        }
    }

    /// Only facts actually supplied by a connected/authenticated device may
    /// affect device compatibility. Missing fields remain unknown.
    public struct DeviceFacts: Codable, Sendable, Equatable {
        public let udid: String?
        public let productType: String?
        public let osVersion: String?
        public let architectures: [String]?

        public init(
            udid: String? = nil, productType: String? = nil,
            osVersion: String? = nil, architectures: [String]? = nil
        ) {
            self.udid = udid
            self.productType = productType
            self.osVersion = osVersion
            self.architectures = architectures
        }
    }

    /// A non-secret snapshot of signing prerequisites. A positive eligibility
    /// verdict must come from the existing strict signing pipeline; discovery
    /// of a matching profile or certificate alone never sets it.
    public struct SigningEvidence: Codable, Sendable, Equatable {
        public enum Eligibility: String, Codable, Sendable, Equatable {
            case notChecked
            case passedByStrictPipeline
            case failedByStrictPipeline
        }

        public let identityReference: String?
        public let profileUUID: String?
        /// SHA-256 revision of the selected profile's public raw bytes; raw
        /// profiles and registered device identifiers are never persisted.
        public let profileRevision: String?
        public let profileCMSVerified: Bool
        public let codeCMSVerified: Bool
        public let eligibility: Eligibility

        public init(
            identityReference: String? = nil, profileUUID: String? = nil,
            profileRevision: String? = nil,
            profileCMSVerified: Bool = false, codeCMSVerified: Bool = false,
            eligibility: Eligibility = .notChecked
        ) {
            self.identityReference = identityReference
            self.profileUUID = profileUUID
            self.profileRevision = profileRevision
            self.profileCMSVerified = profileCMSVerified
            self.codeCMSVerified = codeCMSVerified
            self.eligibility = eligibility
        }
    }

    public let schemaVersion: Int
    public let generatedAt: Date
    public let packageIdentity: String
    public let contentSHA256: String
    public let displayName: String
    public let version: String
    public let publisher: String?
    public let platform: String
    public let minimumOSVersion: String?
    public let supportedDeviceFamilies: [String]?
    public let architectures: [String]
    public let bundleComponents: [String]
    /// Entitlement keys inventoried per signed bundle image path; values are
    /// omitted so the passport records declarations without capability data.
    public let bundleEntitlementKeys: [String: [String]]
    public let declaredURLs: [String]
    public let declaredCapabilities: [String]
    public let privacyDeclarations: [String]
    public let backgroundModes: [String]
    public let fileSharingEnabled: Bool?
    public let embeddedProfileUUID: String?
    public let embeddedProfileExpiry: Date?
    public let signingIdentitySHA256: [String]
    public let integrityFindings: [String]
    public let installationEvidence: String
    public let status: Status
    public let findings: [Finding]
    /// Fingerprint is intentionally opaque and contains no secrets. It binds
    /// the report to device, profile/identity evidence and policy revisions.
    public let assessmentFingerprint: String

    public var exportJSON: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(self),
            let string = String(data: data, encoding: .utf8)
        else { return "Compatibility passport could not be encoded." }
        return string
    }
}

/// Builds and safely persists passports from the existing IPA inspector's
/// report. This is an assessment and cache, not a second signing or profile
/// matching engine.
public struct AppCompatibilityPassportService: Sendable {
    public static let currentPolicyVersion = "compatibility-passport-v1"
    private let directoryURL: URL

    public init(directoryURL: URL? = nil) {
        self.directoryURL = directoryURL ?? Self.defaultDirectoryURL()
    }

    public func refresh(
        from report: IPAInspectionReport,
        device: AppCompatibilityPassport.DeviceFacts = .init(),
        signing: AppCompatibilityPassport.SigningEvidence = .init(),
        publisher: String? = nil,
        now: Date = Date(),
        persist: Bool = true
    ) throws -> AppCompatibilityPassport {
        let fingerprint = Self.fingerprint(
            report: report, device: device, signing: signing, publisher: publisher)
        let passport = Self.assess(
            report: report, device: device, signing: signing, publisher: publisher,
            fingerprint: fingerprint, now: now)
        if persist { try save(passport) }
        return passport
    }

    /// A cached result is returned only when package digest and every supplied
    /// assessment input match the current request. Otherwise callers refresh.
    public func cached(
        for report: IPAInspectionReport,
        device: AppCompatibilityPassport.DeviceFacts = .init(),
        signing: AppCompatibilityPassport.SigningEvidence = .init(),
        publisher: String? = nil,
        now: Date = Date()
    ) -> AppCompatibilityPassport? {
        let url = cacheURL(identity: report.bundleIdentifier, digest: report.packageSHA256)
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey]),
            values.isRegularFile == true,
            let data = try? Data(contentsOf: url), data.count <= 2_097_152,
            let passport = try? JSONDecoder().decode(AppCompatibilityPassport.self, from: data),
            passport.contentSHA256 == report.packageSHA256,
            passport.packageIdentity == report.bundleIdentifier,
            passport.assessmentFingerprint == Self.fingerprint(
                report: report, device: device, signing: signing, publisher: publisher)
        else { return nil }
        let expiryWasBlocked = passport.findings.first { $0.id == "profile.expiry" }?.status == .blocked
        let currentlyExpired = passport.embeddedProfileExpiry.map { $0 <= now } ?? false
        guard expiryWasBlocked == currentlyExpired else { return nil }
        return passport
    }

    private func save(_ passport: AppCompatibilityPassport) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(passport)
        guard data.count <= 2_097_152 else {
            throw CocoaError(.fileWriteOutOfSpace)
        }
        try data.write(to: cacheURL(
            identity: passport.packageIdentity, digest: passport.contentSHA256),
            options: [.atomic, .completeFileProtectionUnlessOpen])
    }

    private func cacheURL(identity: String, digest: String) -> URL {
        let key = Self.sha256(Data((identity + "\n" + digest.lowercased()).utf8))
        return directoryURL.appendingPathComponent(key + ".json", isDirectory: false)
    }

    private static func fingerprint(
        report: IPAInspectionReport,
        device: AppCompatibilityPassport.DeviceFacts,
        signing: AppCompatibilityPassport.SigningEvidence,
        publisher: String?
    ) -> String {
        struct PackageMetadata: Codable {
            let bundleIdentifier: String
            let displayName: String
            let version: String
            let build: String
            let minimumOSVersion: String?
            let architectures: [String]
            let supportedDeviceFamilies: [String]?
            let extensions: [AppBundleInfo.Extension]
            let urlSchemes: [String]?
            let entitlements: [String]
            let entitlementDifferences: [String]
            let unsupportedEntitlements: [String]
            let embeddedProfile: IPAInspectionReport.ProfileSummary?
            let privacyKeys: [String]
            let backgroundModes: [String]
            let fileSharingEnabled: Bool?
            let compatibilityFindings: [IPAInspectionReport.CompatibilityFinding]
        }
        struct Inputs: Codable {
            let policy: String
            let packageDigest: String
            let metadata: PackageMetadata
            let device: AppCompatibilityPassport.DeviceFacts
            let signing: AppCompatibilityPassport.SigningEvidence
            let publisher: String?
            let integrityFindings: [String]
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let metadata = PackageMetadata(
            bundleIdentifier: report.bundleIdentifier, displayName: report.displayName,
            version: report.version, build: report.build,
            minimumOSVersion: report.minimumOSVersion, architectures: report.architectures,
            supportedDeviceFamilies: report.supportedDeviceFamilies,
            extensions: report.extensionInventory,
            urlSchemes: report.registeredURLSchemes,
            entitlements: report.embeddedEntitlementKeys.sorted(),
            entitlementDifferences: report.entitlementDifferenceKeys.sorted(),
            unsupportedEntitlements: report.unsupportedEntitlementKeys.sorted(),
            embeddedProfile: report.embeddedProfile,
            privacyKeys: report.privacyUsageDescriptions?.map(\.key).sorted() ?? [],
            backgroundModes: report.backgroundModes ?? [],
            fileSharingEnabled: report.fileSharingEnabled,
            compatibilityFindings: report.compatibilityFindings)
        let inputs = Inputs(
            policy: currentPolicyVersion, packageDigest: report.packageSHA256,
            metadata: metadata, device: device, signing: signing, publisher: publisher,
            integrityFindings: report.structuralFindings.map(\.id).sorted()
                + report.unsafeArchivePaths.sorted() + report.duplicateArchivePaths.sorted())
        return sha256((try? encoder.encode(inputs)) ?? Data())
    }

    private static func assess(
        report: IPAInspectionReport,
        device: AppCompatibilityPassport.DeviceFacts,
        signing: AppCompatibilityPassport.SigningEvidence,
        publisher: String?,
        fingerprint: String,
        now: Date
    ) -> AppCompatibilityPassport {
        typealias Passport = AppCompatibilityPassport
        var findings: [Passport.Finding] = []
        func add(
            _ id: String, _ status: Passport.Status,
            _ kind: Passport.EvidenceKind, _ component: String,
            _ message: String, _ evidence: String, _ action: String? = nil
        ) {
            findings.append(.init(
                id: id, status: status, evidenceKind: kind, component: component,
                message: message, evidence: evidence, action: action))
        }

        if let minimum = report.minimumOSVersion {
            if let installed = device.osVersion, let comparison = compareVersions(installed, minimum) {
                let compatible = comparison >= 0
                add("device.minimum-os", compatible ? .verifiedCompatible : .blocked,
                    .availableDevice, "Main app", compatible ? "Device OS meets the package minimum." : "Device OS is below the package minimum.",
                    "Required iOS \(minimum); available iOS \(installed).",
                    compatible ? nil : "Update the device OS or use a compatible package.")
            } else {
                add("device.minimum-os", .unknown, .staticPackage, "Main app",
                    "Minimum OS is known, but an actual device OS version is unavailable.",
                    "Minimum iOS \(minimum); no device OS fact supplied.")
            }
        } else {
            add("package.minimum-os", .unknown, .staticPackage, "Main app",
                "Package minimum OS could not be established.", "No minimum OS value in inspected metadata.")
        }

        let families = report.supportedDeviceFamilies ?? []
        if let product = device.productType,
            let inferredFamily = deviceFamily(for: product), !families.isEmpty
        {
            let supported = families.contains(inferredFamily)
            add("device.family", supported ? .verifiedCompatible : .blocked,
                .availableDevice, "Main app", supported ? "Device family is declared by the package." : "Package does not declare support for this device family.",
                "Device product type \(product); package families \(families.joined(separator: ", ")).",
                supported ? nil : "Use a build supporting this device family.")
        } else {
            add("device.family", .unknown, .staticPackage, "Main app",
                "Device-family compatibility cannot be verified from available facts.",
                "Declared families: \(families.isEmpty ? "not present" : families.joined(separator: ", ")); product type: \(device.productType ?? "not available").")
        }

        let requiredArchitectures = Set(report.architectures.map { $0.lowercased() })
        if requiredArchitectures.isEmpty {
            add("device.architecture", .unknown, .staticPackage, "Main executable",
                "Package architectures could not be established from inspection.",
                "No executable architecture evidence was reported.")
        } else if let available = device.architectures {
            let intersection = requiredArchitectures.intersection(Set(available.map { $0.lowercased() }))
            let compatible = !intersection.isEmpty
            add("device.architecture", compatible ? .verifiedCompatible : .blocked,
                .availableDevice, "Main executable", compatible ? "At least one package architecture is supported." : "No package architecture matches the available device architectures.",
                "Package: \(requiredArchitectures.sorted().joined(separator: ", ")); device: \(available.sorted().joined(separator: ", ")).",
                compatible ? nil : "Use a build for this device architecture.")
        } else {
            add("device.architecture", .unknown, .staticPackage, "Main executable",
                "Device architectures are unavailable; compatibility is not inferred.",
                "Package architectures: \(requiredArchitectures.sorted().joined(separator: ", ")).")
        }

        let profile = report.embeddedProfile
        if let profile {
            let notExpired = profile.expirationDate > now
            add("profile.expiry", notExpired ? .potential : .blocked,
                .staticPackage, "Embedded profile", notExpired ? "Embedded profile is within its stated validity dates." : "Embedded profile is expired.",
                "Expires \(profile.expirationDate.formatted(.iso8601)); CMS verified: \(profile.signatureVerified).",
                notExpired ? nil : "Refresh or replace the provisioning profile.")
            add("profile.cms", profile.signatureVerified ? .potential : .blocked,
                .staticPackage, "Embedded profile", profile.signatureVerified ? "Profile CMS signature was verified by inspection." : "Profile CMS authenticity is not verified.",
                "Profile signatureVerified=\(profile.signatureVerified).",
                profile.signatureVerified ? nil : "Re-import a profile with verifiable CMS authenticity.")
            add("profile.main-bundle", profile.coversMainBundle ? .potential : .blocked,
                .staticPackage, "Main app", profile.coversMainBundle ? "Embedded profile metadata covers the main bundle." : "Embedded profile does not cover the main bundle identifier.",
                "Bundle \(report.bundleIdentifier); profile application identifier \(profile.applicationIdentifier).",
                profile.coversMainBundle ? nil : "Choose a profile whose App ID covers this bundle.")
            if let udid = device.udid {
                add("profile.device", profile.provisionsAllDevices ? .potential : .unknown,
                    .availableDevice, "Embedded profile", profile.provisionsAllDevices ? "Profile is marked for all devices; this is not an install confirmation." : "This report does not expose the provisioned-device UDID list; membership is unknown.",
                    "Selected device UDID available; profile device count: \(profile.provisionedDeviceCount.map(String.init) ?? "not listed").\(udid.isEmpty ? "" : " UDID is intentionally not stored in the passport.")")
            } else {
                add("profile.device", .unknown, .staticPackage, "Embedded profile",
                    "Device registration cannot be assessed without an available device identifier.",
                    "Profile device count: \(profile.provisionedDeviceCount.map(String.init) ?? "not listed").")
            }
        } else {
            add("profile.missing", .potential, .staticPackage, "Signing",
                "No parseable embedded provisioning profile was found.", "Profile metadata is absent.",
                "Choose a suitable profile in Signing Studio if this package requires re-signing.")
        }

        let badIntegrity = !report.unsafeArchivePaths.isEmpty
            || !report.duplicateArchivePaths.isEmpty
            || !report.structuralFindings.isEmpty
        if badIntegrity {
            add("integrity.findings", .blocked, .staticPackage, "Package archive",
                "Integrity or archive-structure findings require review.",
                "Unsafe paths: \(report.unsafeArchivePaths.count); duplicate paths: \(report.duplicateArchivePaths.count); structural findings: \(report.structuralFindings.count).",
                "Reacquire the package from a trusted source and inspect the detailed findings.")
        } else {
            add("integrity.findings", .potential, .staticPackage, "Package archive",
                "Inspection found no recorded archive-structure blocker; this is not a complete malware or installation check.",
                "Integrity scope: \(report.integrityScope).")
        }

        for key in report.entitlementDifferenceKeys.sorted() {
            add("entitlement.mismatch.\(key)", .blocked, .staticPackage, "Entitlements",
                "Embedded signed entitlement is missing from or mismatched with the embedded profile grant.",
                "Entitlement key: \(key). Values are deliberately omitted from the saved passport.",
                "Review capabilities and select a profile granting this entitlement.")
        }
        for key in report.unsupportedEntitlementKeys.sorted() {
            add("entitlement.manual-review.\(key)", .potential, .staticPackage, "Entitlements",
                "Entitlement grant comparison requires manual review; it is not authorization.",
                "Entitlement key: \(key). Values are deliberately omitted from the saved passport.",
                "Review the key and rely on the strict signing pipeline for authorization.")
        }
        for image in report.codeSignatureImages {
            let cmsStatus: Passport.Status
            if image.cmsSignatureVerified == true { cmsStatus = .potential }
            else if image.cmsSignatureVerified == false { cmsStatus = .blocked }
            else { cmsStatus = .unknown }
            add("signature.cms.\(image.id)", cmsStatus, .staticPackage, image.imagePath,
                image.cmsSignatureVerified == true ? "Image CMS signature verification succeeded; this alone is not a full trust decision." : image.cmsSignatureVerified == false ? "Image CMS signature is absent or failed verification." : "Image CMS verification status is unavailable.",
                "CMS verified: \(image.cmsSignatureVerified.map { String($0) } ?? "unknown"); signer identified: \(image.actualSignerCertificateIdentified.map { String($0) } ?? "unknown"); chain trusted: \(image.certificateChainTrusted.map { String($0) } ?? "unknown").",
                image.cmsSignatureVerified == true ? nil : "Review package signature evidence; use the strict signing pipeline before signing.")
        }

        let signingReady = signing.eligibility == .passedByStrictPipeline
            && signing.identityReference != nil && signing.profileUUID != nil
            && signing.profileCMSVerified && signing.codeCMSVerified
        let signingStatus: Passport.Status = signing.eligibility == .failedByStrictPipeline ? .blocked
            : signingReady ? .verifiedCompatible : .notChecked
        let signingMessage: String
        if signingReady {
            signingMessage = "Existing strict signing pipeline reported eligibility and required CMS checks."
        } else if signing.eligibility == .failedByStrictPipeline {
            signingMessage = "Existing strict signing pipeline rejected signing eligibility."
        } else if signing.identityReference == nil {
            signingMessage = "No signing identity is selected; signing is not ready."
        } else if signing.profileUUID == nil {
            signingMessage = "No provisioning profile is selected; signing is not ready."
        } else if !signing.profileCMSVerified {
            signingMessage = "Selected profile CMS authenticity is not verified; signing is not ready."
        } else if !signing.codeCMSVerified {
            signingMessage = "Code CMS verification is not established; signing is not ready."
        } else {
            signingMessage = "Signing readiness has not been established; matching inputs alone are not authorization."
        }
        add("signing.readiness", signingStatus, .signingEnvironment, "Signing",
            signingMessage,
            "Eligibility: \(signing.eligibility.rawValue); profile CMS verified: \(signing.profileCMSVerified); code CMS verified: \(signing.codeCMSVerified); identity: \(signing.identityReference == nil ? "not selected" : "selected"); profile: \(signing.profileUUID == nil ? "not selected" : "selected").",
            signingReady ? nil : "Review diagnostics and proceed through the existing Signing Studio validation.")

        for appExtension in report.extensionInventory {
            let component = "Nested app · \(appExtension.bundleIdentifier)"
            if let minimum = appExtension.minimumOSVersion {
                if let installed = device.osVersion, let comparison = compareVersions(installed, minimum) {
                    let compatible = comparison >= 0
                    add("extension.minimum-os.\(appExtension.bundleIdentifier)", compatible ? .verifiedCompatible : .blocked,
                        .availableDevice, component,
                        compatible ? "Device OS meets this bundle's minimum." : "Device OS is below this bundle's minimum.",
                        "Required iOS \(minimum); available iOS \(installed).",
                        compatible ? nil : "Use a compatible package or device OS.")
                } else {
                    add("extension.minimum-os.\(appExtension.bundleIdentifier)", .unknown,
                        .staticPackage, component, "Nested app minimum OS is known, but device OS is unavailable.",
                        "Required iOS \(minimum).")
                }
            }
            if let extensionArchitectures = appExtension.architectures,
                !extensionArchitectures.isEmpty
            {
                if let available = device.architectures {
                    let supported = !Set(extensionArchitectures.map { $0.lowercased() })
                        .intersection(Set(available.map { $0.lowercased() })).isEmpty
                    add("extension.architecture.\(appExtension.bundleIdentifier)", supported ? .verifiedCompatible : .blocked,
                        .availableDevice, component,
                        supported ? "At least one nested app architecture is supported." : "No nested app architecture matches the available device architectures.",
                        "Nested app: \(extensionArchitectures.sorted().joined(separator: ", ")); device: \(available.sorted().joined(separator: ", ")).",
                        supported ? nil : "Use a nested app binary for this device architecture.")
                } else {
                    add("extension.architecture.\(appExtension.bundleIdentifier)", .unknown,
                        .staticPackage, component, "Device architectures are unavailable.",
                        "Nested app architectures: \(extensionArchitectures.sorted().joined(separator: ", ")).")
                }
            }
        }

        if !report.compatibilityFindings.isEmpty {
            for finding in report.compatibilityFindings {
                let status: Passport.Status = finding.severity == .actionRequired ? .blocked : .potential
                add("package.\(finding.id)", status, .staticPackage, finding.component,
                    finding.message, finding.evidence, finding.recommendation)
            }
        }

        let states = findings.map(\.status)
        let overall: Passport.Status
        if states.contains(.blocked) { overall = .blocked }
        else if states.contains(.unknown) { overall = .unknown }
        else if states.allSatisfy({ $0 == .verifiedCompatible }) { overall = .verifiedCompatible }
        else if states.contains(.notChecked) { overall = .notChecked }
        else { overall = .potential }

        return Passport(
            schemaVersion: 1, generatedAt: now, packageIdentity: report.bundleIdentifier,
            contentSHA256: report.packageSHA256, displayName: report.displayName,
            version: report.version, publisher: publisher,
            platform: "iOS/iPadOS IPA; target platform inferred from package format and metadata",
            minimumOSVersion: report.minimumOSVersion,
            supportedDeviceFamilies: report.supportedDeviceFamilies,
            architectures: report.architectures,
            bundleComponents: [report.bundleIdentifier] + report.extensionInventory.map(\.bundleIdentifier),
            bundleEntitlementKeys: Dictionary(
                grouping: report.codeSignatureImages, by: \.imagePath)
                .mapValues { images in
                    Set(images.flatMap(\.embeddedEntitlementKeys)).sorted()
                },
            declaredURLs: report.registeredURLSchemes ?? [],
            declaredCapabilities: report.embeddedEntitlementKeys.sorted(),
            privacyDeclarations: report.privacyUsageDescriptions?.map(\.key).sorted() ?? [],
            backgroundModes: report.backgroundModes ?? [], fileSharingEnabled: report.fileSharingEnabled,
            embeddedProfileUUID: profile?.uuid, embeddedProfileExpiry: profile?.expirationDate,
            signingIdentitySHA256: report.codeSignatureImages.compactMap(\.actualSignerSHA256).sorted(),
            integrityFindings: report.structuralFindings.map(\.message)
                + report.unsafeArchivePaths + report.duplicateArchivePaths,
            installationEvidence: "Static package evidence only; no authenticated device or installation confirmation supplied.",
            status: overall, findings: findings, assessmentFingerprint: fingerprint)
    }

    private static func deviceFamily(for productType: String) -> String? {
        if productType.hasPrefix("iPad") { return "iPad" }
        if productType.hasPrefix("iPhone") || productType.hasPrefix("iPod") { return "iPhone" }
        return nil
    }

    private static func compareVersions(_ lhs: String, _ rhs: String) -> Int? {
        func parts(_ value: String) -> [Int]? {
            let tokens = value.split(separator: ".", omittingEmptySubsequences: false)
            guard !tokens.isEmpty else { return nil }
            let values = tokens.map { Int($0) }
            guard values.allSatisfy({ $0 != nil }) else { return nil }
            return values.compactMap { $0 }
        }
        guard let a = parts(lhs), let b = parts(rhs) else { return nil }
        for index in 0..<max(a.count, b.count) {
            let left = index < a.count ? a[index] : 0
            let right = index < b.count ? b[index] : 0
            if left != right { return left < right ? -1 : 1 }
        }
        return 0
    }

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func defaultDirectoryURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("KagiStore/CompatibilityPassports", isDirectory: true)
    }
}
