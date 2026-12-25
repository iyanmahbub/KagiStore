//
//  IPAInspectionReport.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation

/// Export-safe inspection result. It intentionally excludes private keys,
/// PKCS#12 bytes, raw provisioning-profile data, and entitlement values.
public struct IPAInspectionReport: Codable, Sendable, Equatable {
    public struct Finding: Codable, Sendable, Equatable, Identifiable {
        public let id: String
        public let message: String
        public init(id: String, message: String) {
            self.id = id
            self.message = message
        }
    }

    public struct CompatibilityFinding: Codable, Sendable, Equatable, Identifiable {
        public enum Severity: String, Codable, Sendable, Equatable {
            case informational
            case warning
            case actionRequired
        }

        public let id: String
        public let severity: Severity
        public let component: String
        public let evidence: String
        public let message: String
        public let recommendation: String
    }

    /// Export-safe hardening signals for the main executable's preferred
    /// Mach-O slice. Symbol-derived values stay `nil` when no usable symbol
    /// table was found; missing evidence is never reported as a pass.
    public struct MainExecutableSecuritySummary: Codable, Sendable, Equatable {
        public let is64Bit: Bool?
        public let isPositionIndependentExecutable: Bool?
        public let allowsStackExecution: Bool?
        public let headerFlags: UInt32?
        public let machOFileType: UInt32?
        public let hasStackCanarySymbol: Bool?
        public let hasObjectiveCRuntimeReleaseSymbol: Bool?

        public init(
            is64Bit: Bool? = nil,
            isPositionIndependentExecutable: Bool? = nil,
            allowsStackExecution: Bool? = nil,
            headerFlags: UInt32? = nil,
            machOFileType: UInt32? = nil,
            hasStackCanarySymbol: Bool? = nil,
            hasObjectiveCRuntimeReleaseSymbol: Bool? = nil
        ) {
            self.is64Bit = is64Bit
            self.isPositionIndependentExecutable = isPositionIndependentExecutable
            self.allowsStackExecution = allowsStackExecution
            self.headerFlags = headerFlags
            self.machOFileType = machOFileType
            self.hasStackCanarySymbol = hasStackCanarySymbol
            self.hasObjectiveCRuntimeReleaseSymbol = hasObjectiveCRuntimeReleaseSymbol
        }
    }

    public struct ArchiveIntegrityCheck: Codable, Sendable, Equatable {
        public let verifiedEntryCount: Int
        public let completedAt: Date
        public let result: String

        public init(verifiedEntryCount: Int, completedAt: Date, result: String) {
            self.verifiedEntryCount = verifiedEntryCount
            self.completedAt = completedAt
            self.result = result
        }
    }

    public struct ProfileSummary: Codable, Sendable, Equatable {
        public let name: String
        public let uuid: String
        public let teamIdentifiers: [String]
        public let applicationIdentifier: String
        public let applicationIdentifierPrefixes: [String]
        public let creationDate: Date?
        public let expirationDate: Date
        public let provisionedDeviceCount: Int?
        public let provisionsAllDevices: Bool
        public let signatureVerified: Bool
        public let coversMainBundle: Bool
        public let developerCertificateSHA256: [String]
        public let entitlementKeys: [String]
    }

    public let generatedAt: Date
    public let fileName: String
    public let packageBytes: Int64
    public let packageSHA256: String
    public let bundleIdentifier: String
    public let displayName: String
    public let version: String
    public let build: String
    public let minimumOSVersion: String?
    public let architectures: [String]
    public let fairPlayEncrypted: Bool?
    public let executableSignatureSlotDetected: Bool?
    public let embeddedEntitlementKeys: [String]
    public let entitlementDifferenceKeys: [String]
    public let unsupportedEntitlementKeys: [String]
    public let embeddedProfile: ProfileSummary?
    public let extensionInventory: [AppBundleInfo.Extension]
    public let frameworkInventory: [String]
    public let dynamicLibraryInventory: [String]
    public let codeSignatureImages: [CodeSignatureImageReport]
    public let codeSignatureLimitations: [String]
    public let signatureInspectionError: String?
    public let compatibilityFindings: [CompatibilityFinding]
    public let archiveEntryCount: Int
    public let duplicateArchivePaths: [String]
    public let unsafeArchivePaths: [String]
    public let structuralFindings: [Finding]
    public let integrityScope: String
    public var fullArchiveIntegrity: ArchiveIntegrityCheck?
    /// Info.plist privacy-prompt strings. They are declarations, not permissions.
    public var privacyUsageDescriptions: [AppBundleInfo.PrivacyUsageDescription]? = nil
    public var backgroundModes: [String]? = nil
    public var registeredURLSchemes: [String]? = nil
    public var supportedDeviceFamilies: [String]? = nil
    public var localizationIdentifiers: [String]? = nil
    public var fileSharingEnabled: Bool? = nil
    public var builtWithSDK: String? = nil
    public var builtWithXcode: String? = nil
    public var mainExecutableSecurity: MainExecutableSecuritySummary? = nil
    public var appTransportSecurity: AppBundleInfo.AppTransportSecuritySummary? = nil

    /// A stable, readable JSON document suitable for Files, Messages, or a
    /// support ticket. It contains package metadata only—not signing secrets.
    public var exportJSON: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(self),
            let string = String(data: data, encoding: .utf8)
        else { return "Inspection report could not be encoded." }
        return string
    }
}

/// Performs bounded metadata inspection of an IPA/TIPA without extracting
/// the full package. Archive members used for metadata are read through the
/// file-backed reader, which verifies their declared size and ZIP CRC.
public struct IPAInspectionService: Sendable {
    public enum InspectionError: LocalizedError {
        case unsupportedFile
        case unreadableArchive(String)

        public var errorDescription: String? {
            switch self {
            case .unsupportedFile:
                "Choose a local .ipa or .tipa package."
            case .unreadableArchive(let reason):
                reason
            }
        }
    }

    public init() {}

    public func inspect(_ url: URL) throws -> IPAInspectionReport {
        guard url.isFileURL,
            ["ipa", "tipa"].contains(url.pathExtension.lowercased())
        else { throw InspectionError.unsupportedFile }

        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let packageBytes = (attributes[.size] as? NSNumber)?.int64Value,
            packageBytes >= 0
        else { throw InspectionError.unreadableArchive("Could not read package size.") }

        let archive: FileBackedZipArchiveReader
        do {
            archive = try FileBackedZipArchiveReader(contentsOf: url)
        } catch {
            throw InspectionError.unreadableArchive(error.localizedDescription)
        }
        let info: AppBundleInfo
        do {
            info = try IPAInspector().inspect(contentsOf: url)
        } catch {
            throw InspectionError.unreadableArchive(error.localizedDescription)
        }

        let names = archive.entries.map(\.name)
        let duplicatePaths = Dictionary(grouping: names, by: { $0 })
            .filter { $0.value.count > 1 }
            .keys.sorted()
        let unsafePaths = archive.entries.compactMap { entry -> String? in
            guard !entry.isDirectory else { return nil }
            let path = entry.name.hasPrefix("Payload/")
                ? String(entry.name.dropFirst("Payload/".count)) : entry.name
            return (!ArchivePathGuard.isSafe(path) || entry.isSymbolicLink)
                ? entry.name : nil
        }.sorted()
        let frameworkPaths = Set(archive.entries.compactMap { entry -> String? in
            guard let marker = entry.name.range(of: ".framework/") else { return nil }
            return String(entry.name[..<marker.upperBound].dropLast())
        }).sorted()
        let libraries = Set(archive.entries.compactMap { entry -> String? in
            let lower = entry.name.lowercased()
            return lower.hasSuffix(".dylib") ? entry.name : nil
        }).sorted()
        let localizations = Set(archive.entries.compactMap { entry -> String? in
            guard entry.name.hasPrefix(info.appDirectory) else { return nil }
            let relative = entry.name.dropFirst(info.appDirectory.count)
            guard let directory = relative.split(separator: "/", maxSplits: 1).first,
                directory.hasSuffix(".lproj"), directory != "Base.lproj"
            else { return nil }
            let identifier = String(directory.dropLast(".lproj".count))
            return !identifier.isEmpty && identifier.utf8.count <= 64 ? identifier : nil
        }).sorted().prefix(128)

        var embeddedEntitlements: [String: Any] = [:]
        var signatureSlot: Bool?
        if let executable = info.executableName,
            let bytes = try? archive.readEntry(
                named: info.appDirectory + executable,
                maximumBytes: 64 * 1_024 * 1_024)
        {
            if let image = try? MachOImage(data: bytes) {
                signatureSlot = image.hasSignatureSlot
            }
            if let entitlements = try? EmbeddedEntitlements.read(from: bytes) {
                embeddedEntitlements = entitlements
            }
        }

        var profileSummary: IPAInspectionReport.ProfileSummary?
        var parsedMainProfile: ProvisioningProfile?
        var entitlementDifferences: [String] = []
        var unsupportedEntitlementKeys: [String] = []
        let profilePath = info.appDirectory + "embedded.mobileprovision"
        let mainProfileEntries = archive.entries.filter {
            $0.name == profilePath && !$0.isDirectory && !$0.isSymbolicLink
        }
        if mainProfileEntries.count == 1,
            let profileBytes = try? archive.readEntry(
                named: profilePath,
                maximumBytes: 16 * 1_024 * 1_024),
            let profile = try? ProvisioningProfile.parse(profileBytes)
        {
            parsedMainProfile = profile
            let certDigests = profile.developerCertificates.map { cert in
                SHA256.hash(cert).map { String(format: "%02x", $0) }.joined()
            }.sorted()
            let profileEntitlements = profile.entitlements
            for (key, value) in embeddedEntitlements {
                switch PlistDiff.match(
                    key: key,
                    value: value,
                    against: profileEntitlements,
                    applicationIdentifierPrefix: profile.applicationIdentifierPrefix)
                {
                case .matches: break
                case .missing, .differs: entitlementDifferences.append(key)
                case .unsupported: unsupportedEntitlementKeys.append(key)
                }
            }
            entitlementDifferences.sort()
            unsupportedEntitlementKeys.sort()
            profileSummary = IPAInspectionReport.ProfileSummary(
                name: profile.name,
                uuid: profile.uuid,
                teamIdentifiers: profile.teamIdentifiers,
                applicationIdentifier: profile.applicationIdentifier ?? "",
                applicationIdentifierPrefixes: profile.applicationIdentifierPrefixes,
                creationDate: profile.creationDate,
                expirationDate: profile.expirationDate,
                provisionedDeviceCount: profile.provisionedDevices?.count,
                provisionsAllDevices: profile.provisionsAllDevices,
                signatureVerified: profile.signatureVerified,
                coversMainBundle: profile.covers(bundleIdentifier: info.bundleIdentifier),
                developerCertificateSHA256: certDigests,
                entitlementKeys: profileEntitlements.keys.sorted())
        }

        let structuralFindings = PreflightCheck.check(url: url).map { finding in
            IPAInspectionReport.Finding(
                id: String(describing: finding),
                message: finding.message)
        }
        let signatureInspection: CodeSignatureInspectionBatch?
        let signatureInspectionError: String?
        do {
            signatureInspection = try CodeSignatureInspectionService().inspect(url)
            signatureInspectionError = nil
        } catch {
            signatureInspection = nil
            signatureInspectionError = error.localizedDescription
        }

        var compatibilityFindings: [IPAInspectionReport.CompatibilityFinding] = []
        func addCompatibility(
            _ id: String,
            _ severity: IPAInspectionReport.CompatibilityFinding.Severity,
            _ message: String,
            _ recommendation: String,
            component: String = "Package",
            evidence: String? = nil
        ) {
            compatibilityFindings.append(.init(
                id: id, severity: severity, component: component,
                evidence: evidence ?? message, message: message,
                recommendation: recommendation))
        }

        if let signatureInspectionError {
            addCompatibility("signature-inspection-error", .warning,
                "Code-signature inspection was interrupted or unavailable for this package.",
                "Treat signature status as unverified; inspect the archive and retry after correcting the reported limit or parsing failure.",
                component: info.appDirectory,
                evidence: signatureInspectionError)
        }

        if let profile = parsedMainProfile {
            if !profile.signatureVerified {
                addCompatibility("main-profile-cms", .actionRequired,
                    "The embedded profile CMS is not authenticated.",
                    "Choose a profile whose CMS and pinned Apple trust policy verify before signing.",
                    component: info.appDirectory,
                    evidence: "Profile UUID \(profile.uuid); signatureVerified=false.")
            }
            let declaredTeams = Set(profile.teamIdentifiers + [profile.teamIdentifierFromEntitlements].compactMap { $0 })
            let entitlementTeam = profile.entitlements["com.apple.developer.team-identifier"] as? String
            if declaredTeams.count != 1 || (entitlementTeam.map { !declaredTeams.contains($0) } ?? false) {
                addCompatibility("main-profile-team-metadata", .actionRequired,
                    "The profile Team ID metadata is missing or internally inconsistent.",
                    "Use a profile whose TeamIdentifier and team-identifier entitlements agree; app-ID prefixes remain a separate namespace.",
                    component: info.appDirectory,
                    evidence: "TeamIdentifiers=\(profile.teamIdentifiers); team-identifier=\(String(describing: profile.teamIdentifierFromEntitlements)); com.apple.developer.team-identifier=\(entitlementTeam ?? "missing").")
            }
            if profile.expirationDate <= Date() {
                addCompatibility("main-profile-expired", .actionRequired,
                    "The embedded profile has expired.",
                    "Use a current profile that covers this bundle identifier.",
                    component: info.appDirectory,
                    evidence: "Profile UUID \(profile.uuid); expires \(profile.expirationDate).")
            }
            if let created = profile.creationDate, created > Date() {
                addCompatibility("main-profile-future", .warning,
                    "The embedded profile creation date is in the future.",
                    "Check the device clock and profile source; signing authorization remains pipeline-controlled.",
                    component: info.appDirectory,
                    evidence: "Profile UUID \(profile.uuid); creation date \(created).")
            }
            if !profile.covers(bundleIdentifier: info.bundleIdentifier) {
                addCompatibility("main-profile-bundle", .actionRequired,
                    "The embedded profile does not cover the main bundle identifier.",
                    "Select an exact or valid wildcard profile matching this bundle identifier and App ID prefix.",
                    component: info.appDirectory,
                    evidence: "Profile application-identifier: \(profile.applicationIdentifier ?? "missing"); bundle ID: \(info.bundleIdentifier); App ID prefixes: \(profile.applicationIdentifierPrefixes.joined(separator: ", ")).")
            }
            if !entitlementDifferences.isEmpty {
                addCompatibility("main-profile-entitlements", .warning,
                    "Some main-app entitlement values do not match the embedded profile grants.",
                    "Review the named entitlement keys; the signing policy validates granted values authoritatively.",
                    component: info.appDirectory,
                    evidence: "Entitlement keys with missing or differing grants: \(entitlementDifferences.joined(separator: ", ")).")
            }
            if !unsupportedEntitlementKeys.isEmpty {
                addCompatibility("main-profile-entitlements-unsupported", .informational,
                    "Some main-app entitlement values use wildcard or value semantics that this advisory comparator does not model.",
                    "Review these keys against Apple platform documentation and the strict signing-policy result; the inspector does not treat them as granted.",
                    component: info.appDirectory,
                    evidence: "Unsupported comparison keys: \(unsupportedEntitlementKeys.joined(separator: ", ")).")
            }
            let mainImagePath = info.appDirectory + (info.executableName ?? "")
            if let mainImage = signatureInspection?.images.first(where: { $0.imagePath == mainImagePath }) {
                if mainImage.provisioningProfileAuthenticated == nil {
                    addCompatibility("main-profile-auth-unknown", .warning,
                        "Profile authentication was not established for the main executable.",
                        "Do not treat plist parsing or certificate membership as profile authentication; review the dedicated CMS/trust result.",
                        component: mainImagePath,
                        evidence: "Profile UUID \(profile.uuid); executable profile authentication state=nil.")
                }
                if mainImage.provisioningProfileAuthenticated == false {
                    addCompatibility("main-profile-auth", .actionRequired,
                        "The main profile is not authenticated for the inspected signing context.",
                        "Use a profile that passes the existing profile CMS and trust checks.",
                        component: mainImagePath,
                        evidence: "Profile authentication result=false; profile UUID \(profile.uuid).")
                }
                if mainImage.signerCertificateListedInProfile == nil {
                    addCompatibility("main-signer-profile-unknown", .warning,
                        "The actual signer-to-profile certificate comparison is unavailable.",
                        "Identify the CMS signer certificate and compare its fingerprint against the embedded profile; membership alone is not chain trust.",
                        component: mainImagePath,
                        evidence: "Signer certificate SHA-256=\(mainImage.actualSignerSHA256 ?? "unavailable"); profile developer certificates=\(profile.developerCertificates.count).")
                }
                if mainImage.signerCertificateListedInProfile == false {
                    addCompatibility("main-signer-profile", .warning,
                        "The actual code-signing certificate is not listed in the embedded profile.",
                        "Confirm the selected certificate/profile pair in Signing Studio; the diagnostic comparison is not an authorization decision.",
                        component: mainImagePath,
                        evidence: "Signer certificate SHA-256=\(mainImage.actualSignerSHA256 ?? "unavailable"); profile certificate hashes=\(profileSummary?.developerCertificateSHA256.joined(separator: ", ") ?? "unavailable").")
                }
                if mainImage.profileCoversCodeDirectoryIdentifier == nil {
                    addCompatibility("main-profile-code-id-unknown", .warning,
                        "Profile coverage of the signed main CodeDirectory identifier was not established.",
                        "Compare the signed identifier against the profile's exact or valid wildcard App ID; use the bundle-level finding only as a separate check.",
                        component: mainImagePath,
                        evidence: "Profile application-identifier=\(profile.applicationIdentifier ?? "missing"); CodeDirectory identifier=\(mainImage.codeDirectoryIdentifier ?? "unavailable").")
                }
                if mainImage.profileTeamMatchesCodeDirectoryTeam == nil {
                    addCompatibility("main-team-id-unknown", .warning,
                        "The main CodeDirectory Team ID could not be compared with the profile.",
                        "Inspect the signing image for a Team ID and compare against the profile's TeamIdentifier; missing data is not a match.",
                        component: mainImagePath,
                        evidence: "Profile Team IDs=\(profile.teamIdentifiers); CodeDirectory Team ID=\(mainImage.codeDirectoryTeamIdentifier ?? "unavailable").")
                }
                if mainImage.profileTeamMatchesCodeDirectoryTeam == false {
                    addCompatibility("main-team-id", .actionRequired,
                        "The embedded profile Team ID does not match the CodeDirectory Team ID.",
                        "Use a certificate and profile from the same team, or re-sign through the existing validated pipeline.",
                        component: mainImagePath,
                        evidence: "Profile Team IDs=\(profile.teamIdentifiers); CodeDirectory Team ID=\(mainImage.codeDirectoryTeamIdentifier ?? "missing").")
                }
            } else {
                addCompatibility("main-image-unverified", .warning,
                    "No per-image signature result is available for the main executable.",
                    "Check the declared executable path and inspect its signature state independently; a parsed profile is not a signing result.",
                    component: mainImagePath,
                    evidence: "Expected executable path=\(mainImagePath); signature inspection result=\(signatureInspection == nil ? "unavailable" : "no matching image row").")
            }
        } else {
            addCompatibility("main-profile-missing", .warning,
                "No unique parseable embedded provisioning profile was found for the main app.",
                "A compatible profile may be required when re-signing; select one in Signing Studio and let the signing pipeline validate it.",
                component: info.appDirectory,
                evidence: "Profile path=\(profilePath); matching archive entries=\(mainProfileEntries.count). Missing, duplicate, unreadable, or unauthenticated profiles remain distinct in the full report where available.")
        }

        let extensionInfoEntries = archive.entries.filter {
            $0.name.hasPrefix(info.appDirectory + "PlugIns/")
                && $0.name.hasSuffix(".appex/Info.plist")
                && !$0.isDirectory && !$0.isSymbolicLink
        }
        for infoEntry in extensionInfoEntries {
            let bundleDirectory = String(infoEntry.name.dropLast("Info.plist".count)).dropLast()
            let bundlePath = String(bundleDirectory)
            let extensionMetadata: (identifier: String, executable: String?)? = {
                guard let data = try? archive.readEntry(
                    named: infoEntry.name, maximumBytes: 8 * 1_024 * 1_024),
                    let plist = try? PropertyListSerialization.propertyList(
                        from: data, options: [], format: nil) as? [String: Any],
                    let identifier = plist["CFBundleIdentifier"] as? String
                else { return nil }
                return (identifier, plist["CFBundleExecutable"] as? String)
            }()
            guard let extensionMetadata else {
                addCompatibility("extension-info-unreadable-\(bundlePath)", .warning,
                    "The extension Info.plist is unreadable or has no bundle identifier.",
                    "Repair the extension bundle metadata and re-run package inspection.",
                    component: bundlePath,
                    evidence: "Info.plist path=\(infoEntry.name); metadata could not be decoded safely.")
                continue
            }
            let extensionID = extensionMetadata.identifier
            let extensionExecutablePath = extensionMetadata.executable.flatMap {
                $0.isEmpty || $0.contains("/") ? nil : bundlePath + "/" + $0
            }
            if extensionExecutablePath == nil {
                addCompatibility("extension-executable-missing-\(extensionID)", .warning,
                    "The extension has no safe, usable CFBundleExecutable name.",
                    "Repair the extension Info.plist before comparing its signing identity or profile grants.",
                    component: bundlePath,
                    evidence: "CFBundleExecutable=\(extensionMetadata.executable ?? "missing or empty"); slash-containing names are not resolved as archive paths.")
            }
            let profilePath = bundlePath + "/embedded.mobileprovision"
            let matchingProfiles = archive.entries.filter {
                $0.name == profilePath && !$0.isDirectory && !$0.isSymbolicLink
            }
            guard matchingProfiles.count == 1,
                let profileBytes = try? archive.readEntry(
                    named: profilePath, maximumBytes: 16 * 1_024 * 1_024),
                let extensionProfile = try? ProvisioningProfile.parse(profileBytes)
            else {
                addCompatibility("extension-profile-missing-\(extensionID)", .warning,
                    "No unique parseable embedded profile was found for extension \(extensionID).",
                    "Check extension-specific profile coverage and let the signing pipeline validate nested bundles.",
                    component: bundlePath,
                    evidence: "Profile path=\(profilePath); matching entries=\(matchingProfiles.count); extension bundle ID=\(extensionID).")
                continue
            }
            let extensionProfileCovers = extensionProfile.covers(bundleIdentifier: extensionID)
            addCompatibility("extension-profile-summary-\(extensionID)", .informational,
                "Embedded extension profile: \(extensionProfile.name); bundle coverage \(extensionProfileCovers ? "matches" : "does not match").",
                "This is package inspection only. Signing Studio offers local profile candidates; the strict signing pipeline validates the selected profile and identity.",
                component: bundlePath,
                evidence: "UUID=\(extensionProfile.uuid); CMS verified=\(extensionProfile.signatureVerified); expires=\(extensionProfile.expirationDate); teams=\(extensionProfile.teamIdentifiers); developer certificate count=\(extensionProfile.developerCertificates.count).")
            if !extensionProfile.signatureVerified {
                addCompatibility("extension-profile-auth-\(extensionID)", .actionRequired,
                    "The extension profile CMS is not authenticated.",
                    "Use an extension profile that passes the existing CMS and trust policy.",
                    component: bundlePath,
                    evidence: "Profile UUID \(extensionProfile.uuid); signatureVerified=false.")
            }
            if extensionProfile.expirationDate <= Date() {
                addCompatibility("extension-profile-expired-\(extensionID)", .actionRequired,
                    "The extension provisioning profile has expired.",
                    "Use a current profile covering this extension bundle identifier.",
                    component: bundlePath,
                    evidence: "Profile UUID \(extensionProfile.uuid); expirationDate=\(extensionProfile.expirationDate).")
            }
            if let created = extensionProfile.creationDate, created > Date() {
                addCompatibility("extension-profile-future-\(extensionID)", .warning,
                    "The extension profile creation date is in the future.",
                    "Confirm device clock and profile provenance; signing authorization remains pipeline-controlled.",
                    component: bundlePath,
                    evidence: "Profile UUID \(extensionProfile.uuid); creationDate=\(created).")
            }
            if !extensionProfile.covers(bundleIdentifier: extensionID) {
                addCompatibility("extension-profile-coverage-\(extensionID)", .actionRequired,
                    "The extension profile does not cover bundle identifier \(extensionID).",
                    "Select an extension profile matching this exact identifier or a valid App ID wildcard.",
                    component: bundlePath,
                    evidence: "Profile application-identifier=\(extensionProfile.applicationIdentifier ?? "missing"); prefixes=\(extensionProfile.applicationIdentifierPrefixes); bundle ID=\(extensionID).")
            }
            let extensionTeams = Set(extensionProfile.teamIdentifiers + [extensionProfile.teamIdentifierFromEntitlements].compactMap { $0 })
            let extensionEntitlementTeam = extensionProfile.entitlements["com.apple.developer.team-identifier"] as? String
            if extensionTeams.count != 1
                || (extensionEntitlementTeam.map { !extensionTeams.contains($0) } ?? false)
            {
                addCompatibility("extension-profile-team-metadata-\(extensionID)", .actionRequired,
                    "The extension profile Team ID metadata is missing or inconsistent.",
                    "Use a profile whose TeamIdentifier and team-identifier values agree; App ID prefixes are separate.",
                    component: bundlePath,
                    evidence: "TeamIdentifiers=\(extensionProfile.teamIdentifiers); team-identifier=\(String(describing: extensionProfile.teamIdentifierFromEntitlements)); com.apple.developer.team-identifier=\(extensionEntitlementTeam ?? "missing").")
            }
            if let extensionExecutablePath,
                let extensionImage = signatureInspection?.images.first(where: { $0.imagePath == extensionExecutablePath })
            {
                if extensionImage.provisioningProfileAuthenticated == nil {
                    addCompatibility("extension-profile-auth-unknown-\(extensionID)", .warning,
                        "Extension profile authentication was not established for this image.",
                        "Do not treat a parsed profile as authenticated; check the separate CMS and trust verdicts.",
                        component: extensionExecutablePath,
                        evidence: "Profile UUID \(extensionProfile.uuid); executable profile authentication state=nil.")
                }
                if extensionImage.provisioningProfileAuthenticated == false {
                    addCompatibility("extension-profile-unverified-\(extensionID)", .actionRequired,
                        "The extension profile is not authenticated in the executable's signing context.",
                        "Use an extension profile that passes existing CMS and trust checks; this diagnostic does not authorize signing.",
                        component: extensionExecutablePath,
                        evidence: "Profile UUID \(extensionProfile.uuid); profile authentication result=false.")
                }
                if extensionImage.signerCertificateListedInProfile == nil {
                    addCompatibility("extension-signer-unverified-\(extensionID)", .warning,
                        "The extension signer-to-profile certificate comparison is unavailable.",
                        "Confirm that the actual CMS signer certificate is identified and compare its fingerprint against the profile certificate list.",
                        component: extensionExecutablePath,
                        evidence: "Signer SHA-256=\(extensionImage.actualSignerSHA256 ?? "unavailable"); profile certificate count=\(extensionProfile.developerCertificates.count).")
                }
                if extensionImage.signerCertificateListedInProfile == false {
                    addCompatibility("extension-signer-profile-\(extensionID)", .warning,
                        "The extension's actual signer certificate is not listed in its embedded profile.",
                        "Confirm the extension certificate/profile pair in Signing Studio; this comparison is advisory.",
                        component: extensionExecutablePath,
                        evidence: "Signer certificate SHA-256=\(extensionImage.actualSignerSHA256 ?? "unavailable"); profile certificate count=\(extensionProfile.developerCertificates.count).")
                }
                if extensionImage.profileTeamMatchesCodeDirectoryTeam == nil {
                    addCompatibility("extension-team-unverified-\(extensionID)", .warning,
                        "The extension CodeDirectory Team ID could not be compared with its profile.",
                        "Inspect its CodeDirectory Team ID and profile TeamIdentifier values; missing data is not a match.",
                        component: extensionExecutablePath,
                        evidence: "Profile teams=\(extensionProfile.teamIdentifiers); CodeDirectory team=\(extensionImage.codeDirectoryTeamIdentifier ?? "unavailable").")
                }
                if extensionImage.profileTeamMatchesCodeDirectoryTeam == false {
                    addCompatibility("extension-team-id-\(extensionID)", .actionRequired,
                        "The extension CodeDirectory Team ID does not match its profile team.",
                        "Use a certificate and extension profile from the same team.",
                        component: extensionExecutablePath,
                        evidence: "Profile teams=\(extensionProfile.teamIdentifiers); CodeDirectory team=\(extensionImage.codeDirectoryTeamIdentifier ?? "missing").")
                }
                let grantProblems = extensionImage.missingProfileGrantKeys + extensionImage.mismatchedProfileGrantKeys
                if !grantProblems.isEmpty {
                    addCompatibility("extension-entitlements-\(extensionID)", .warning,
                        "Extension entitlements include values missing from or differing from its profile grants.",
                        "Review the listed keys and use the strict signing pipeline to authorize any requested values.",
                        component: extensionExecutablePath,
                        evidence: "Missing grants=\(extensionImage.missingProfileGrantKeys); value mismatches=\(extensionImage.mismatchedProfileGrantKeys).")
                }
                if !extensionImage.unsupportedProfileGrantKeys.isEmpty {
                    addCompatibility("extension-entitlements-unsupported-\(extensionID)", .informational,
                        "Some extension entitlement wildcard/value semantics are unsupported by the advisory comparator.",
                        "Check these values using the platform's current entitlement rules and rely on the strict signing pipeline for authorization.",
                        component: extensionExecutablePath,
                        evidence: "Unsupported comparison keys=\(extensionImage.unsupportedProfileGrantKeys).")
                }
            }
            if let extensionExecutablePath,
                signatureInspection?.images.contains(where: { $0.imagePath == extensionExecutablePath }) != true
            {
                addCompatibility("extension-signature-unverified-\(extensionID)", .warning,
                    "No per-image signature result is available for the extension executable.",
                    "Confirm the executable path and inspect its CodeDirectory, CMS signature, binding, and profile comparisons separately.",
                    component: extensionExecutablePath,
                    evidence: "Expected executable path=\(extensionExecutablePath); signature inspection result=\(signatureInspection == nil ? "unavailable" : "no matching image row").")
            }
        }
        let signatureImages = signatureInspection?.images ?? []
        for image in signatureImages {
            let component = image.sliceIndex.map { "\(image.imagePath) · slice \($0)" } ?? image.imagePath
            let pathComponents = image.imagePath.split(separator: "/").map(String.init)
            let isNestedCode = pathComponents.contains {
                $0.hasSuffix(".framework") || $0.hasSuffix(".dylib")
                    || $0.hasSuffix(".xpc") || $0.hasSuffix(".bundle")
            }
            if isNestedCode, image.signerCertificateListedInProfile == false {
                addCompatibility("nested-signer-profile-\(image.id)", .warning,
                    "A nested code image's actual signer certificate is not listed in its containing profile.",
                    "Review the nested image and containing profile certificate sets; this is an advisory comparison, not chain trust or signing authorization.",
                    component: component,
                    evidence: "Signer certificate SHA-256=\(image.actualSignerSHA256 ?? "unavailable"); profile authentication=\(image.provisioningProfileAuthenticated.map { $0 ? "authenticated" : "not authenticated" } ?? "unknown").")
            }
            if isNestedCode, image.profileTeamMatchesCodeDirectoryTeam == false {
                addCompatibility("nested-team-id-\(image.id)", .warning,
                    "A nested code image's Team ID differs from its containing profile.",
                    "Compare the nested signature and containing app identity; do not treat matching certificate names as proof of team or chain trust.",
                    component: component,
                    evidence: "Profile/CodeDirectory team comparison=false; CodeDirectory Team ID=\(image.codeDirectoryTeamIdentifier ?? "missing").")
            }
            if isNestedCode, image.profileTeamMatchesCodeDirectoryTeam == nil {
                addCompatibility("nested-team-id-unknown-\(image.id)", .informational,
                    "The nested code image Team ID could not be compared with a containing profile.",
                    "Review the image's Team ID and enclosing bundle profile; missing values are not a match.",
                    component: component,
                    evidence: "CodeDirectory Team ID=\(image.codeDirectoryTeamIdentifier ?? "unavailable"); profile comparison state=nil.")
            }
            let hasIntegrityFailure = image.pageHashesVerified == false
                || image.cmsSignatureVerified == false
                || image.cmsToCodeDirectoryBindingVerified == false
                || image.cmsHashAgilityV1Verified == false
                || image.cmsHashAgilityV2Verified == false
            if hasIntegrityFailure {
                addCompatibility("signature-integrity-\(image.id)", .actionRequired,
                    "A discovered code image has a failed signature-integrity relationship.",
                    "Replace or re-sign the package only after investigating the failed hashes, CMS binding, or hash-agility digest; signing admission remains controlled by the strict verifier.",
                    component: component,
                    evidence: "structure=\(String(describing: image.structureDetected)); pageHashes=\(String(describing: image.pageHashesVerified)); CMS signature=\(String(describing: image.cmsSignatureVerified)); primary binding=\(String(describing: image.cmsToCodeDirectoryBindingVerified)); agilityV1=\(String(describing: image.cmsHashAgilityV1Verified)); agilityV2=\(String(describing: image.cmsHashAgilityV2Verified)).")
            } else if image.structureDetected == false {
                addCompatibility("signature-missing-\(image.id)", .warning,
                    "A discovered executable image has no embedded code-signature structure.",
                    "Confirm whether this component is expected to be signed; use Signing Studio for any authorized re-signing.",
                    component: component,
                    evidence: image.diagnostic)
            } else if image.structureDetected == nil
                || image.pageHashesVerified == nil
                || image.cmsSignatureVerified == nil
                || image.cmsToCodeDirectoryBindingVerified == nil
            {
                addCompatibility("signature-unverified-\(image.id)", .warning,
                    "Signature verification is incomplete or unsupported for this discovered code image.",
                    "Review the per-image inspection limitations; do not treat an unverified result as trusted or installable.",
                    component: component,
                    evidence: image.diagnostic)
            }
            for candidate in image.codeDirectoryCandidates where !candidate.isPrimary {
                let candidateComponent = "\(component) · CodeDirectory slot \(candidate.slot)"
                if candidate.pageHashesVerified == false
                    || candidate.cmsToCodeDirectoryBindingVerified == false
                {
                    addCompatibility("alternate-directory-failure-\(image.id)-\(candidate.slot)", .warning,
                        "An alternate CodeDirectory candidate failed its page-hash or CMS-binding check.",
                        "Inspect the candidate-specific states. A passing primary directory or the alternate page hashes alone do not authenticate this alternate CodeDirectory.",
                        component: candidateComponent,
                        evidence: "pageHashes=\(String(describing: candidate.pageHashesVerified)); candidate-specific CMS binding=\(String(describing: candidate.cmsToCodeDirectoryBindingVerified)); \(candidate.diagnostic)")
                } else if candidate.cmsToCodeDirectoryBindingVerified == nil {
                    addCompatibility("alternate-directory-unbound-\(image.id)-\(candidate.slot)", .informational,
                        "The alternate CodeDirectory has no established CMS hash-agility binding.",
                        "Do not infer CMS authentication from its page hashes or the primary CodeDirectory's CMS signature; inspect signed agility attributes where supported.",
                        component: candidateComponent,
                        evidence: "pageHashes=\(String(describing: candidate.pageHashesVerified)); alternate CMS binding=nil; \(candidate.diagnostic)")
                }
            }
            if let note = image.codeDirectorySelectionNote,
                note.localizedCaseInsensitiveContains("conflict")
                    || note.localizedCaseInsensitiveContains("unknown")
            {
                addCompatibility("directory-selection-\(image.id)", .warning,
                    "The effective CodeDirectory selection is ambiguous or not established.",
                    "Inspect every listed candidate and retain the package as unverified until selection and CMS binding are established.",
                    component: component,
                    evidence: note)
            }
            if let cpu = image.sliceCPUType, cpu != 0x0100_000C {
                let architecture = cpu == 0x0100_0007 ? "x86_64" : String(format: "CPU type 0x%08x", cpu)
                addCompatibility("slice-architecture-\(image.id)", .informational,
                    "A universal-binary slice is not the standard arm64 iOS-device architecture.",
                    "Compare the slice against the intended device/runtime; this advisory does not determine target-device installability.",
                    component: component,
                    evidence: "Fat architecture header reports \(architecture), subtype \(image.sliceCPUSubtype.map { String($0) } ?? "unknown").")
            }
        }
        for (imagePath, slices) in Dictionary(grouping: signatureImages.filter { $0.sliceIndex != nil }, by: \.imagePath)
            where slices.count > 1
        {
            let identifiers = Set(slices.compactMap(\.codeDirectoryIdentifier))
            let teams = Set(slices.compactMap(\.codeDirectoryTeamIdentifier))
            let signers = Set(slices.compactMap(\.actualSignerSHA256))
            let conflicts = identifiers.count > 1 || teams.count > 1 || signers.count > 1
            if conflicts {
                addCompatibility("fat-slice-conflict-\(imagePath)", .actionRequired,
                    "Universal Mach-O slices disagree on code identity, team, or signer certificate.",
                    "Investigate each architecture slice and rebuild the universal image with a consistent signing identity and bundle identity.",
                    component: imagePath,
                    evidence: slices.sorted { ($0.sliceIndex ?? 0) < ($1.sliceIndex ?? 0) }.map {
                        "slice \($0.sliceIndex ?? -1): id=\($0.codeDirectoryIdentifier ?? "unknown"), team=\($0.codeDirectoryTeamIdentifier ?? "unknown"), signer=\($0.actualSignerSHA256 ?? "unknown")"
                    }.joined(separator: "; "))
            } else if slices.contains(where: { $0.codeDirectoryIdentifier == nil || $0.actualSignerSHA256 == nil }) {
                addCompatibility("fat-slice-unverified-\(imagePath)", .warning,
                    "Cross-slice signature consistency could not be fully assessed.",
                    "Review all slice rows and unsupported states; missing evidence is not a consistency pass.",
                    component: imagePath,
                    evidence: "Inspected \(slices.count) slices; one or more identities or signer fingerprints are unavailable.")
            }
        }

        if let minimumOS = info.minimumOSVersion {
            addCompatibility("minimum-os", .informational,
                "The package declares minimum iOS \(minimumOS).",
                "Compare this requirement with the target device; this report does not claim device-specific installability.",
                component: info.appDirectory,
                evidence: "MinimumOSVersion=\(minimumOS); target-device OS was not supplied to this report.")
        }
        if let architectures = info.architectures, !architectures.isEmpty {
            addCompatibility("architectures", .informational,
                "The main executable includes architecture(s): \(architectures.joined(separator: ", ")).",
                "Architecture/runtime support depends on the target device and is not an authorization or installation verdict.",
                component: info.appDirectory + (info.executableName ?? ""),
                evidence: "IPAInspector reports architectures: \(architectures); per-slice signature rows are listed above when fat metadata is available.")
        }
        let mainExecutableComponent = info.appDirectory + (info.executableName ?? "")
        let mainExecutableFileTypeEvidence =
            info.executableMachOFileType.map { String($0) } ?? "unknown"
        let mainExecutableHeaderFlagsEvidence =
            info.executableHeaderFlags.map { String(format: "0x%08x", $0) } ?? "unknown"
        if info.is64BitExecutable == false {
            addCompatibility("main-executable-32-bit", .warning,
                "The main executable's preferred Mach-O slice is not a 64-bit image.",
                "Rebuild the app for a modern 64-bit iOS target; 32-bit slices are not supported by current iOS versions.",
                component: mainExecutableComponent,
                evidence: "Mach-O file type=\(mainExecutableFileTypeEvidence); header flags=\(mainExecutableHeaderFlagsEvidence).")
        }
        if info.isPositionIndependentExecutable == false {
            addCompatibility("main-executable-not-pie", .warning,
                "The main executable is not marked position-independent (MH_PIE).",
                "Rebuild the executable with position-independent code so ASLR can relocate it; this is an advisory hardening signal, not a signature verdict.",
                component: mainExecutableComponent,
                evidence: "Mach-O file type=\(mainExecutableFileTypeEvidence); header flags=\(mainExecutableHeaderFlagsEvidence).")
        }
        if info.executableAllowsStackExecution == true {
            addCompatibility("main-executable-stack-execution", .warning,
                "The main executable permits an executable stack (MH_ALLOW_STACK_EXECUTION).",
                "Rebuild without the executable-stack flag unless a documented legacy requirement applies; this is an advisory hardening signal, not a signature verdict.",
                component: mainExecutableComponent,
                evidence: "header flags=\(mainExecutableHeaderFlagsEvidence).")
        }
        if info.hasStackCanarySymbol == false {
            addCompatibility("main-executable-stack-canary-symbol-missing", .informational,
                "No stack-canary runtime symbol was found in the main executable's symbol table.",
                "Treat this as a triage signal only: symbols can be stripped or optimized, so confirm hardening from the build configuration.",
                component: mainExecutableComponent,
                evidence: "A usable symbol table was scanned and neither stack_chk_fail nor stack_chk_guard was referenced.")
        }
        if let transportSecurity = info.appTransportSecurity {
            if transportSecurity.isMalformed {
                addCompatibility("app-transport-security-malformed", .warning,
                    "The NSAppTransportSecurity declaration is present but malformed or incomplete.",
                    "Repair the Info.plist ATS dictionary shape; KagiStore does not infer secure settings from an unreadable declaration.",
                    component: info.appDirectory,
                    evidence: "NSAppTransportSecurity could not be fully decoded into the bounded summary.")
            }
            if transportSecurity.allowsArbitraryLoads == true {
                addCompatibility("app-transport-security-arbitrary-loads", .warning,
                    "App Transport Security allows arbitrary cleartext loads globally.",
                    "Prefer ATS defaults and narrow per-domain exceptions; review any legacy HTTP dependency before distributing the package.",
                    component: info.appDirectory,
                    evidence: "NSAllowsArbitraryLoads=true.")
            }
            if !transportSecurity.insecureExceptionDomains.isEmpty {
                addCompatibility("app-transport-security-insecure-exceptions", .warning,
                    "App Transport Security permits insecure HTTP for one or more exception domains.",
                    "Review the listed domains and remove insecure exceptions where the service supports HTTPS.",
                    component: info.appDirectory,
                    evidence: "Insecure exception domains: \(transportSecurity.insecureExceptionDomains.joined(separator: ", ")).")
            }
            if transportSecurity.allowsLocalNetworking == true {
                addCompatibility("app-transport-security-local-networking", .informational,
                    "App Transport Security explicitly allows local-network cleartext loads.",
                    "Confirm local-networking access is intentional and limited to trusted local services.",
                    component: info.appDirectory,
                    evidence: "NSAllowsLocalNetworking=true.")
            }
        }
        var report = IPAInspectionReport(
            generatedAt: Date(),
            fileName: url.lastPathComponent,
            packageBytes: packageBytes,
            packageSHA256: try InstallPipeline.artifactSHA256(at: url),
            bundleIdentifier: info.bundleIdentifier,
            displayName: info.displayName,
            version: info.versionString,
            build: info.buildVersion,
            minimumOSVersion: info.minimumOSVersion,
            architectures: info.architectures ?? [],
            fairPlayEncrypted: info.isEncrypted,
            executableSignatureSlotDetected: signatureSlot,
            embeddedEntitlementKeys: embeddedEntitlements.keys.sorted(),
            entitlementDifferenceKeys: entitlementDifferences,
            unsupportedEntitlementKeys: unsupportedEntitlementKeys,
            embeddedProfile: profileSummary,
            extensionInventory: info.extensions,
            frameworkInventory: frameworkPaths,
            dynamicLibraryInventory: Array(Set((info.linkedLibraries ?? []) + libraries)).sorted(),
            codeSignatureImages: signatureInspection?.images ?? [],
            codeSignatureLimitations: signatureInspection?.limitations ?? [],
            signatureInspectionError: signatureInspectionError,
            compatibilityFindings: compatibilityFindings,
            archiveEntryCount: archive.entries.count,
            duplicateArchivePaths: duplicatePaths,
            unsafeArchivePaths: unsafePaths,
            structuralFindings: structuralFindings,
            integrityScope: "SHA-256 covers the entire IPA file. ZIP CRC is checked for metadata and inspected signature members; a full member scan is available on demand. Embedded CodeDirectory page hashes and supported CMS signatures are checked per discovered Mach-O image when verification is supported. This does not establish certificate-chain trust, revocation, profile authorization, or Apple-wide trust.",
            fullArchiveIntegrity: nil)
        report.privacyUsageDescriptions = info.privacyUsageDescriptions ?? []
        report.backgroundModes = info.backgroundModes ?? []
        report.registeredURLSchemes = Array(info.urlSchemes.prefix(128))
        report.supportedDeviceFamilies = info.supportedDeviceFamilies ?? []
        report.localizationIdentifiers = Array(localizations)
        report.fileSharingEnabled = info.fileSharingEnabled
        report.builtWithSDK = info.builtWithSDK
        report.builtWithXcode = info.builtWithXcode
        let hasMainExecutableSecurityFacts =
            info.is64BitExecutable != nil
            || info.isPositionIndependentExecutable != nil
            || info.executableAllowsStackExecution != nil
            || info.executableHeaderFlags != nil
            || info.executableMachOFileType != nil
            || info.hasStackCanarySymbol != nil
            || info.hasObjectiveCRuntimeReleaseSymbol != nil
        if hasMainExecutableSecurityFacts {
            report.mainExecutableSecurity = IPAInspectionReport.MainExecutableSecuritySummary(
                is64Bit: info.is64BitExecutable,
                isPositionIndependentExecutable: info.isPositionIndependentExecutable,
                allowsStackExecution: info.executableAllowsStackExecution,
                headerFlags: info.executableHeaderFlags,
                machOFileType: info.executableMachOFileType,
                hasStackCanarySymbol: info.hasStackCanarySymbol,
                hasObjectiveCRuntimeReleaseSymbol: info.hasObjectiveCRuntimeReleaseSymbol)
        }
        report.appTransportSecurity = info.appTransportSecurity
        return report
    }

    /// Optional full archive pass. It streams and CRC-checks every extracted
    /// member under the standard extraction budget, into a unique temporary
    /// directory that is removed on success or failure.
    public func verifyArchiveIntegrity(
        at url: URL,
        control: ArchiveExtractionControl = ArchiveExtractionControl(),
        onEntryProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) throws -> IPAInspectionReport.ArchiveIntegrityCheck {
        guard url.isFileURL,
            ["ipa", "tipa"].contains(url.pathExtension.lowercased()),
            let values = try? url.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
            values.isRegularFile == true, values.isSymbolicLink != true
        else { throw InspectionError.unsupportedFile }
        let archive = try FileBackedZipArchiveReader(contentsOf: url)
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiStore-IPA-Verify-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        try archive.extract(
            to: staging,
            limits: .standard,
            control: control,
            onEntryProgress: onEntryProgress)
        let verifiedCount = archive.entries.filter { entry in
            !entry.isDirectory
                && entry.name != "__MACOSX"
                && !entry.name.hasPrefix("__MACOSX/")
                && !entry.name.contains("/__MACOSX/")
        }.count
        return IPAInspectionReport.ArchiveIntegrityCheck(
            verifiedEntryCount: verifiedCount,
            completedAt: Date(),
            result: "Every extracted ZIP member passed path, size, supported-compression and CRC validation under the standard archive budget. This is not Apple code-signature authenticity verification.")
    }
}
