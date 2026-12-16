// Copyright (c) KagiStore. All rights reserved.

import Darwin
import Foundation
import KagiCoreC
import KagiFoundation
import SigningModels

/// Independent Core IPA signer. Archive mutation, entitlement encoding, Mach-O signing and ZIP
/// creation are performed by the KagiCoreC target; no Standard or Native signer is invoked.
public actor CoreCodeSigner {
    public struct Configuration: Sendable {
        public let bundleIdentifier: String
        public let displayName: String
        public let version: String
        public let entitlementsXML: String?

        public init(bundleIdentifier: String, displayName: String, version: String, entitlementsXML: String? = nil) {
            self.bundleIdentifier = bundleIdentifier
            self.displayName = displayName
            self.version = version
            self.entitlementsXML = entitlementsXML
        }

        var signingConfiguration: SigningConfiguration {
            SigningConfiguration(
                customBundleIdentifier: bundleIdentifier,
                customDisplayName: displayName,
                customVersion: version,
                customEntitlementsXML: entitlementsXML
            )
        }
    }

    public enum PipelineError: Error, LocalizedError {
        case liveRevocationCheckFailed(RevocationStatus)
        case revokedCertificateBlocked
        case revocationConfirmationRequired
        case preflight(String)
        case coreFailure(String)

        public var errorDescription: String? {
            switch self {
            case .liveRevocationCheckFailed(let status):
                "Core signing requires a valid certificate status (received \(status.displayTitle))."
            case .revokedCertificateBlocked:
                "Core signing stopped because the certificate is revoked."
            case .revocationConfirmationRequired:
                "Core signing requires explicit confirmation before using a revoked certificate."
            case .preflight(let reason): "Core pre-sign validation failed: \(reason)"
            case .coreFailure(let reason): "Core signing failed: \(reason)"
            }
        }
    }

    private final class ProgressContext: @unchecked Sendable {
        let handler: (@Sendable (Double, String) -> Void)?
        init(_ handler: (@Sendable (Double, String) -> Void)?) { self.handler = handler }
    }

    private static let progressCallback: kagi_core_progress_fn = { context, fraction, stage in
        guard let context else { return }
        let progress = Unmanaged<ProgressContext>.fromOpaque(context).takeUnretainedValue()
        let value = min(max(fraction, 0), 1)
        let rawStage = stage.map { String(cString: $0) } ?? ""
        let label: String
        if value >= 0.9 { label = "Completing" } else if value < 0.2 { label = "Preparing IPA" } else if rawStage == "prepare" { label = "Processing Application" } else { label = "Signing" }
        progress.handler?(value, label)
    }

    public init() {}

    public func signIPA(
        at ipaURL: URL,
        p12Data: Data,
        p12Password: String,
        mobileProvisionData: Data,
        configuration: Configuration,
        outputDirectory: URL,
        progress: (@Sendable (Double, String) -> Void)? = nil
    ) async throws -> URL {
        let artifact = try await signIPA(
            at: ipaURL,
            p12Data: p12Data,
            p12Password: p12Password,
            mobileProvisionData: mobileProvisionData,
            configuration: configuration.signingConfiguration,
            outputDirectory: outputDirectory,
            progress: progress
        )
        return artifact.signedIPAURL
    }

    public func signIPA(
        at ipaURL: URL,
        p12Data: Data,
        p12Password: String,
        mobileProvisionData: Data,
        configuration: SigningConfiguration,
        hostOSVersion: String = "18.0",
        deviceUDID: String? = nil,
        revocationStatus: RevocationStatus? = nil,
        outputDirectory: URL? = nil,
        revocationPolicy: RevokedCertificateSigningPolicy = .block,
        confirmedRevoked: Bool = false,
        progress: (@Sendable (Double, String) -> Void)? = nil
    ) async throws -> SignedArchiveArtifact {
        try checkRevocation(revocationStatus, policy: revocationPolicy, confirmed: confirmedRevoked)
        guard FileManager.default.fileExists(atPath: ipaURL.path), !p12Data.isEmpty,
              !mobileProvisionData.isEmpty else {
            throw PipelineError.preflight("IPA, identity, and provisioning profile are all required.")
        }
        if let minimum = configuration.minimumOSVersionOverride,
           let host = Double(hostOSVersion), let requested = Double(minimum), requested > host {
            throw PipelineError.preflight("minimum OS override exceeds the current host OS version.")
        }

        let fm = FileManager.default
        let destination = outputDirectory ?? fm.temporaryDirectory
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        let transaction = destination.appendingPathComponent(".core-signing-\(UUID().uuidString)", isDirectory: true)
        let work = transaction.appendingPathComponent("unpacked", isDirectory: true)
        let configDirectory = transaction.appendingPathComponent("configuration", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        try fm.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: transaction) }

        progress?(0.02, "Preparing IPA")
        try callUnzip(ipaURL, into: work)
        progress?(0.2, "Processing Application")
        let payload = work.appendingPathComponent("Payload", isDirectory: true)
        let appURLs = (try? fm.contentsOfDirectory(at: payload, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        guard let appURL = appURLs.first(where: { $0.pathExtension == "app" }) else {
            throw PipelineError.preflight("Payload does not contain an application bundle.")
        }
        let originalInfo = try propertyList(at: appURL.appendingPathComponent("Info.plist"))
        let originalBundleID = originalInfo["CFBundleIdentifier"] as? String ?? ""
        guard !originalBundleID.isEmpty else { throw PipelineError.preflight("application bundle identifier is missing.") }
        let effectiveBundleID = configuration.customBundleIdentifier ?? originalBundleID
        try validateProfile(mobileProvisionData, bundleIdentifier: effectiveBundleID, deviceUDID: deviceUDID)
        try installExtensionProfiles(configuration.extensionProfiles, under: appURL, fileManager: fm)
        removeStrippedExtensions(configuration.strippedExtensionIdentifiers, under: appURL, fileManager: fm)

        let profileXML = try profilePlist(mobileProvisionData)
        let expiration = profileXML["ExpirationDate"] as? Date
        let teamID = (profileXML["TeamIdentifier"] as? [String])?.first
        let cert = try certificateInfo(p12Data, password: p12Password)
        guard let teamID, !teamID.isEmpty else { throw PipelineError.preflight("provisioning profile has no team identifier.") }
        let certTeam = withUnsafeBytes(of: cert.details.subject_ou) { bytes in
            String(cString: bytes.baseAddress!.assumingMemoryBound(to: CChar.self))
        }
        guard certTeam == teamID else { throw PipelineError.preflight("certificate and profile team identifiers do not match.") }
        guard Date(timeIntervalSince1970: TimeInterval(cert.details.not_after)) > Date() else {
            throw PipelineError.preflight("signing certificate has expired.")
        }
        guard let authorizedCertificates = profileXML["DeveloperCertificates"] as? [Data],
              authorizedCertificates.contains(cert.der) else {
            throw PipelineError.preflight("the provisioning profile does not authorize this certificate.")
        }

        let entitlementsURL: URL?
        if let xml = configuration.customEntitlementsXML {
            let url = configDirectory.appendingPathComponent("custom-entitlements.plist")
            try Data(xml.utf8).write(to: url, options: .atomic)
            entitlementsURL = url
        } else { entitlementsURL = nil }
        let iconURL: URL?
        if let icon = configuration.customIconPNGData {
            let url = configDirectory.appendingPathComponent("custom-icon.png")
            try icon.write(to: url, options: .atomic)
            iconURL = url
        } else { iconURL = nil }

        let stageIPA = transaction.appendingPathComponent("signed.ipa")
        let tweakPaths = configuration.tweaks.filter(\.isEnabled).map { $0.fileURL.path }
        let customGroups = try groupsFromEntitlements(configuration.customEntitlementsXML)
        let selectedGroups = configuration.selectedAppGroups ?? []
        let groupsToCheck = Array(Set(customGroups + selectedGroups)).sorted()
        try validateAppGroups(mobileProvisionData, groups: groupsToCheck)
        let progressContext = ProgressContext(progress)
        progress?(0.3, "Signing")
        let status = try invokeEngine(
            appURL: appURL,
            provision: mobileProvisionData,
            p12: p12Data,
            password: p12Password,
            configuration: configuration,
            entitlementsURL: entitlementsURL,
            iconURL: iconURL,
            appGroups: configuration.selectedAppGroups,
            tweakPaths: tweakPaths,
            progressContext: progressContext
        )
        guard status == 0 else { throw PipelineError.coreFailure(String(cString: kagi_core_last_error())) }

        guard kagi_core_verify_signed_app(appURL.path) == 0 else {
            throw PipelineError.coreFailure(String(cString: kagi_core_last_error()))
        }
        let compression: Int32 = 6
        let zipStatus = work.path.withCString { source in
            stageIPA.path.withCString { archive in kagi_core_zip_dir(source, archive, Int32(compression), nil, nil) }
        }
        guard zipStatus == 0 else { throw PipelineError.coreFailure(String(cString: kagi_core_last_error())) }
        try await CoreSigningIntegrityVerifier.verifyIPA(at: stageIPA)

        let finalURL = uniqueDestination(for: "\(configuration.customDisplayName ?? (originalInfo["CFBundleDisplayName"] as? String ?? "Signed App")).ipa", in: destination)
        try fm.moveItem(at: stageIPA, to: finalURL)
        progress?(1, "Completing")
        return SignedArchiveArtifact(
            signedIPAURL: finalURL,
            bundleIdentifier: effectiveBundleID,
            displayName: configuration.customDisplayName ?? (originalInfo["CFBundleDisplayName"] as? String ?? ""),
            version: configuration.customVersion ?? (originalInfo["CFBundleShortVersionString"] as? String ?? ""),
            buildNumber: originalInfo["CFBundleVersion"] as? String,
            signingIdentityName: withUnsafeBytes(of: cert.details.subject_cn) { bytes in
                String(cString: bytes.baseAddress!.assumingMemoryBound(to: CChar.self))
            },
            teamIdentifier: teamID,
            expirationDate: expiration,
            signedViaAppleID: false,
            injectedTweakNames: configuration.tweaks.filter(\.isEnabled).map(\.name),
            reclaimedBytes: 0
        )
    }

    private func invokeEngine(
        appURL: URL,
        provision: Data,
        p12: Data,
        password: String,
        configuration: SigningConfiguration,
        entitlementsURL: URL?,
        iconURL: URL?,
        appGroups: [String]?,
        tweakPaths: [String],
        progressContext: ProgressContext
    ) throws -> Int32 {
        var options = kagi_core_sign_options()
        options.remove_plugins = 0
        options.remove_watch = configuration.slimmingOptions.stripWatchApps ? 1 : 0
        options.remove_url_schemes = 0
        options.file_sharing = configuration.enableFilesAccess ? 1 : 0
        options.manage_app_groups = appGroups == nil ? 0 : 1
        options.compression_level = 6
        let groupArray = makeCStringArray(appGroups ?? [])
        let tweakArray = makeCStringArray(tweakPaths)
        defer { freeCStringArray(groupArray); freeCStringArray(tweakArray) }
        options.app_groups = groupArray.pointer
        options.app_group_count = groupArray.count
        options.inject_paths = tweakArray.pointer
        options.inject_count = tweakArray.count

        let strings: [String?] = [
            configuration.customBundleIdentifier,
            configuration.customDisplayName,
            configuration.customVersion,
            configuration.customVersion,
            iconURL?.path,
            entitlementsURL?.path,
            configuration.minimumOSVersionOverride
        ]
        let allocated: [UnsafeMutablePointer<CChar>?] = strings.map { optionalString in
            guard let string = optionalString else { return nil }
            return string.withCString { strdup($0) }
        }
        defer {
            for ptr in allocated {
                if let ptr { free(ptr) }
            }
        }
        options.bundle_id = allocated[0].map { UnsafePointer($0) }
        options.display_name = allocated[1].map { UnsafePointer($0) }
        options.version = allocated[2].map { UnsafePointer($0) }
        options.short_version = allocated[3].map { UnsafePointer($0) }
        options.icon_png_path = allocated[4].map { UnsafePointer($0) }
        options.entitlements_xml_path = allocated[5].map { UnsafePointer($0) }
        options.min_ios = allocated[6].map { UnsafePointer($0) }
        options.min_ios_override = allocated[6] == nil ? 0 : 1

        return try appURL.path.withCString { appPath in
            try password.withCString { passwordPointer in
                try provision.withUnsafeBytes { profile in
                    try p12.withUnsafeBytes { identity in
                        kagi_core_sign_app_pkcs12(
                            appPath,
                            profile.bindMemory(to: UInt8.self).baseAddress,
                            profile.count,
                            identity.bindMemory(to: UInt8.self).baseAddress,
                            identity.count,
                            passwordPointer,
                            &options,
                            Self.progressCallback,
                            Unmanaged.passUnretained(progressContext).toOpaque()
                        )
                    }
                }
            }
        }
    }

    private func callUnzip(_ ipa: URL, into destination: URL) throws {
        let status = ipa.path.withCString { input in
            destination.path.withCString { output in kagi_core_unzip(input, output, nil, nil) }
        }
        guard status == 0 else { throw PipelineError.preflight(String(cString: kagi_core_last_error())) }
    }

    private func validateProfile(_ data: Data, bundleIdentifier: String, deviceUDID: String?) throws {
        let profile = try profilePlist(data)
        guard let expiration = profile["ExpirationDate"] as? Date, expiration > Date() else {
            throw PipelineError.preflight("provisioning profile is expired or has no expiration date.")
        }
        guard let entitlements = profile["Entitlements"] as? [String: Any],
              let appIdentifier = entitlements["application-identifier"] as? String else {
            throw PipelineError.preflight("profile application identifier is missing.")
        }
        let pattern = appIdentifier.split(separator: ".", maxSplits: 1).last.map(String.init) ?? appIdentifier
        let authorized: Bool
        if pattern.hasSuffix("*") {
            authorized = bundleIdentifier.hasPrefix(String(pattern.dropLast()))
        } else {
            authorized = pattern == bundleIdentifier
        }
        guard authorized else {
            throw PipelineError.preflight("profile does not authorize bundle identifier \(bundleIdentifier).")
        }
        if let deviceUDID,
           profile["ProvisionsAllDevices"] as? Bool != true,
           !((profile["ProvisionedDevices"] as? [String]) ?? []).contains(deviceUDID) {
            throw PipelineError.preflight("the selected device is not listed in the provisioning profile.")
        }
    }

    private func profilePlist(_ data: Data) throws -> [String: Any] {
        var buffer = kagi_core_buf()
        defer { kagi_core_buf_free(&buffer) }
        let status = data.withUnsafeBytes { bytes in
            kagi_core_provision_plist_xml(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, &buffer)
        }
        guard status == 0, let bytes = buffer.data else { throw PipelineError.preflight(String(cString: kagi_core_last_error())) }
        let xml = Data(bytes: bytes, count: buffer.len)
        guard let value = try PropertyListSerialization.propertyList(from: xml, format: nil) as? [String: Any] else {
            throw PipelineError.preflight("profile plist is malformed.")
        }
        return value
    }

    private func propertyList(at url: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: url)
        guard let value = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw PipelineError.preflight("Info.plist is malformed at \(url.lastPathComponent).")
        }
        return value
    }

    private func groupsFromEntitlements(_ xml: String?) throws -> [String] {
        guard let xml else { return [] }
        guard let data = xml.data(using: .utf8),
              let root = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw PipelineError.preflight("custom entitlements must be a valid plist dictionary.")
        }
        guard let raw = root["com.apple.security.application-groups"] else { return [] }
        guard let groups = raw as? [String], groups.allSatisfy({ !$0.isEmpty }) else {
            throw PipelineError.preflight("custom App Groups must be a string array.")
        }
        return groups
    }

    private func validateAppGroups(_ profile: Data, groups: [String]) throws {
        guard !groups.isEmpty else { return }
        let strings = makeCStringArray(groups)
        defer { freeCStringArray(strings) }
        let status = profile.withUnsafeBytes { bytes in
            kagi_core_validate_app_groups(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count,
                                          strings.pointer, strings.count)
        }
        guard status == 0 else { throw PipelineError.preflight(String(cString: kagi_core_last_error())) }
    }

    private func installExtensionProfiles(_ assignments: [ExtensionProvisioningAssignment], under app: URL, fileManager: FileManager) throws {
        guard !assignments.isEmpty else { return }
        let extensions = (fileManager.enumerator(at: app, includingPropertiesForKeys: [.isDirectoryKey])?.allObjects as? [URL] ?? [])
            .filter { $0.pathExtension == "appex" }
        var remaining = assignments
        for ext in extensions {
            let info = try propertyList(at: ext.appendingPathComponent("Info.plist"))
            let identifier = info["CFBundleIdentifier"] as? String ?? ""
            let name = ext.deletingPathExtension().lastPathComponent
            guard let index = remaining.firstIndex(where: { $0.extensionIdentifier == identifier || $0.extensionIdentifier == name }) else { continue }
            let assignment = remaining.remove(at: index)
            let profile = try Data(contentsOf: assignment.mobileProvisionURL)
            try profile.write(to: ext.appendingPathComponent("embedded.mobileprovision"), options: .atomic)
        }
        guard remaining.isEmpty else {
            throw PipelineError.preflight("one or more extension profile assignments did not match an embedded .appex.")
        }
    }

    private func removeStrippedExtensions(_ identifiers: [String], under app: URL, fileManager: FileManager) {
        guard !identifiers.isEmpty else { return }
        let extensions = (fileManager.enumerator(at: app, includingPropertiesForKeys: [.isDirectoryKey])?.allObjects as? [URL] ?? [])
            .filter { $0.pathExtension == "appex" }
        for ext in extensions {
            guard let info = try? propertyList(at: ext.appendingPathComponent("Info.plist")),
                  let identifier = info["CFBundleIdentifier"] as? String,
                  identifiers.contains(identifier) else { continue }
            try? fileManager.removeItem(at: ext)
        }
    }

    private func certificateInfo(_ p12: Data, password: String) throws -> (details: kagi_core_cert_info, der: Data) {
        var certificate = kagi_core_buf()
        var key = kagi_core_buf()
        defer { kagi_core_buf_free(&certificate); kagi_core_buf_free(&key) }
        let status = p12.withUnsafeBytes { bytes in
            password.withCString { passwordPointer in
                kagi_core_p12_parse(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count,
                                    passwordPointer, &certificate, &key)
            }
        }
        guard status == 0, let cert = certificate.data else { throw PipelineError.preflight(String(cString: kagi_core_last_error())) }
        var details = kagi_core_cert_info()
        let parseStatus = kagi_core_cert_parse(cert, certificate.len, &details)
        guard parseStatus == 0 else { throw PipelineError.preflight(String(cString: kagi_core_last_error())) }
        return (details, Data(bytes: cert, count: certificate.len))
    }

    private func checkRevocation(_ status: RevocationStatus?, policy: RevokedCertificateSigningPolicy, confirmed: Bool) throws {
        guard let status else { return }
        if case .revoked = status {
            switch policy.decision(for: status, confirmed: confirmed) {
            case .blocked: throw PipelineError.revokedCertificateBlocked
            case .confirmationRequired: throw PipelineError.revocationConfirmationRequired
            case .proceed: return
            }
        }
        guard status == .valid || status == .unknown else { throw PipelineError.liveRevocationCheckFailed(status) }
    }

    private func uniqueDestination(for filename: String, in directory: URL) -> URL {
        let safeName = URL(fileURLWithPath: filename).lastPathComponent
        let base = directory.appendingPathComponent(safeName)
        guard FileManager.default.fileExists(atPath: base.path) else { return base }
        return directory.appendingPathComponent("\(base.deletingPathExtension().lastPathComponent)-\(UUID().uuidString).ipa")
    }

    private func makeCStringArray(_ values: [String]) -> (pointer: UnsafeMutablePointer<UnsafePointer<CChar>?>?, count: Int) {
        guard !values.isEmpty else { return (nil, 0) }
        let buffer = UnsafeMutablePointer<UnsafePointer<CChar>?>.allocate(capacity: values.count)
        for (index, value) in values.enumerated() {
            let duplicated: UnsafeMutablePointer<CChar>? = value.withCString { cString in
                strdup(cString)
            }
            buffer[index] = duplicated.map { UnsafePointer($0) }
        }
        return (buffer, values.count)
    }

    private func freeCStringArray(_ array: (pointer: UnsafeMutablePointer<UnsafePointer<CChar>?>?, count: Int)) {
        guard let pointer = array.pointer else { return }
        for index in 0..<array.count {
            if let value = pointer[index] { free(UnsafeMutablePointer(mutating: value)) }
        }
        pointer.deallocate()
    }
}
