// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreArchives
import KagiStoreMachO
import Storage

/// Audits IPA structure and signing metadata without modifying or re-signing the archive.
public struct SignedArchiveAuditor: Sendable {
    public enum AuditError: LocalizedError, Equatable {
        case archiveTooLarge
        case invalidArchive(String)
        case unsafeEntry(String)
        case duplicateEntry(String)
        case missingAppBundle
        case ambiguousAppBundles
        case invalidInfoPlist
        case invalidBundleIdentifier
        case missingExecutable(String)

        public var errorDescription: String? {
            switch self {
            case .archiveTooLarge: "The IPA exceeds the 512 MiB audit size limit."
            case .invalidArchive(let detail): "The selected file is not a readable IPA archive. Details: \(detail)"
            case .unsafeEntry(let path): "The IPA contains an unsafe archive path: \(path)"
            case .duplicateEntry(let path): "The IPA contains duplicate file paths: \(path)"
            case .missingAppBundle: "The IPA does not contain a Payload/*.app bundle."
            case .ambiguousAppBundles: "The IPA contains more than one top-level application bundle."
            case .invalidInfoPlist: "The app bundle does not contain a readable Info.plist."
            case .invalidBundleIdentifier: "The app bundle does not declare a valid CFBundleIdentifier."
            case .missingExecutable(let name): "The app bundle is missing its declared executable: \(name)"
            }
        }
    }

    public enum FindingCode: String, Sendable, Equatable {
        case missingProvisioningProfile
        case invalidProvisioningProfile
        case expiredProvisioningProfile
        case missingCodeResources
        case malformedMachO
        case fairPlayEncrypted
    }

    public enum Severity: String, Sendable, Equatable {
        case warning
        case error
    }

    public struct Finding: Sendable, Equatable, Identifiable {
        public let code: FindingCode
        public let severity: Severity
        public let message: String
        public var id: String { "\(code.rawValue)-\(message)" }

        public init(code: FindingCode, severity: Severity, message: String) {
            self.code = code
            self.severity = severity
            self.message = message
        }
    }

    public struct Report: Sendable, Equatable {
        public let appBundlePath: String
        public let bundleIdentifier: String
        public let displayName: String
        public let version: String
        public let executablePath: String
        public let hasProvisioningProfile: Bool
        public let profileExpirationDate: Date?
        public let hasCodeResources: Bool
        public let isFairPlayEncrypted: Bool?
        public let linkedLibraries: [String]
        public let findings: [Finding]
        /// Set only when `includeMainExecutable` is requested.
        public let mainExecutableData: Data?

        public var isStructurallyValid: Bool { !findings.contains { $0.severity == .error } }

        public var isInstallReady: Bool {
            isStructurallyValid
                && hasProvisioningProfile
                && hasCodeResources
                && isFairPlayEncrypted == false
                && profileExpirationDate.map { $0 > .now } == true
        }
    }

    private struct AppBundleSnapshot {
        let path: String
        let info: [String: Any]
        let executablePath: String
        let executableData: Data
        let profileData: Data?
        let hasCodeResources: Bool
    }

    private struct AuditDiagnostics {
        let bundleIdentifier: String
        let expirationDate: Date?
        let fairPlay: FairPlayInspector.Report?
        let dependencies: MachODependencyReport?
        let findings: [Finding]
    }

    private static let maximumArchiveSize = 512 * 1_024 * 1_024

    public init() {}

    /// Audits a Library record after resolving any archive path from a previous app container.
    @MainActor
    public func audit(
        libraryApp: StoredLibraryApp,
        useOriginalArchive: Bool = false,
        requireSignedArtifact: Bool = false,
        includeMainExecutable: Bool = false
    ) throws -> Report {
        let resolvedArchive = useOriginalArchive
            ? libraryApp.resolveArchiveURL(for: libraryApp.originalArchiveURL) ?? libraryApp.resolvedArchiveURL
            : libraryApp.resolvedArchiveURL
        guard let resolvedArchive else {
            let originalPath = libraryApp.originalArchiveURL?.path ?? "<none>"
            let archivePath = libraryApp.archiveURL?.path ?? "<none>"
            let originalExists = FileManager.default.fileExists(atPath: originalPath)
            let archiveExists = FileManager.default.fileExists(atPath: archivePath)
            let detail = "No readable archive URL resolved. original=\(originalPath) exists=\(originalExists); "
                + "archive=\(archivePath) exists=\(archiveExists); "
                + "originalRelativePath=\(libraryApp.originalArchiveRelativePath ?? "<none>"); "
                + "archiveRelativePath=\(libraryApp.archiveRelativePath ?? "<none>")"
            recordArchiveFailure(
                detail: detail,
                path: libraryApp.originalArchiveURL?.path ?? libraryApp.archiveURL?.path ?? "<none>"
            )
            throw AuditError.invalidArchive(detail)
        }
        return try audit(
            archiveURL: resolvedArchive,
            requireSignedArtifact: requireSignedArtifact,
            includeMainExecutable: includeMainExecutable
        )
    }

    /// Audits an IPA/TIPA/ZIP directly from disk without loading the archive into memory.
    public func audit(
        archiveURL: URL,
        requireSignedArtifact: Bool = false,
        includeMainExecutable: Bool = false
    ) throws -> Report {
        let resolvedURL = LibraryArchiveURLResolver.resolve(archiveURL) ?? archiveURL.standardizedFileURL
        let path = resolvedURL.path
        var fileSize: Int?
        do {
            guard resolvedURL.isFileURL else {
                throw AuditError.invalidArchive("Not a local file URL: \(resolvedURL.absoluteString)")
            }
            let fileExtension = resolvedURL.pathExtension.lowercased()
            guard ["ipa", "tipa", "zip"].contains(fileExtension) else {
                throw AuditError.invalidArchive("Unsupported extension '.\(resolvedURL.pathExtension)' at \(path).")
            }
            guard FileManager.default.fileExists(atPath: path) else {
                throw AuditError.invalidArchive("File does not exist at \(path).")
            }
            let values: URLResourceValues
            do {
                values = try resolvedURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            } catch {
                throw AuditError.invalidArchive("Could not read file metadata at \(path): \(error.localizedDescription)")
            }
            fileSize = values.fileSize
            guard values.isRegularFile == true, fileSize != nil else {
                throw AuditError.invalidArchive("Path is not a readable regular file: \(path); size=\(fileSize.map(String.init) ?? "unknown").")
            }
            return try auditStreamingArchive(
                at: resolvedURL,
                requireSignedArtifact: requireSignedArtifact,
                includeMainExecutable: includeMainExecutable
            )
        } catch {
            let underlyingDetail: String
            if let auditError = error as? AuditError,
               case .invalidArchive(let detail) = auditError {
                let wrapper = "The selected file is not a readable IPA archive. Details: "
                underlyingDetail = detail.hasPrefix(wrapper) ? String(detail.dropFirst(wrapper.count)) : detail
            } else {
                underlyingDetail = error.localizedDescription
            }
            let detail = "\(underlyingDetail); path=\(path); exists=\(FileManager.default.fileExists(atPath: path)); "
                + "size=\(fileSize.map { "\($0) bytes" } ?? "unknown")"
            recordArchiveFailure(detail: detail, path: path, size: fileSize)
            throw AuditError.invalidArchive(detail)
        }
    }

    /// Audits a bounded IPA payload, optionally returning its main executable for binary inspection.
    public func audit(
        data: Data,
        requireSignedArtifact: Bool = false,
        includeMainExecutable: Bool = false
    ) throws -> Report {
        guard data.count <= Self.maximumArchiveSize else { throw AuditError.archiveTooLarge }
        let bundle = try appBundle(in: index(archiveEntries(from: data)))
        return try auditedReport(
            for: bundle,
            requireSignedArtifact: requireSignedArtifact,
            includeMainExecutable: includeMainExecutable
        )
    }

}

private extension SignedArchiveAuditor {
    func auditStreamingArchive(
        at archiveURL: URL,
        requireSignedArtifact: Bool,
        includeMainExecutable: Bool
    ) throws -> Report {
        let bundle = try streamingAppBundle(at: archiveURL)
        return try auditedReport(
            for: bundle,
            requireSignedArtifact: requireSignedArtifact,
            includeMainExecutable: includeMainExecutable
        )
    }

    private func streamingAppBundle(at archiveURL: URL) throws -> AppBundleSnapshot {
        let metadata = try indexedArchiveMetadata(at: archiveURL)
        let appRoot = try mainAppRoot(in: Array(metadata.keys))
        let infoEntry = try readStreamingInfo(at: archiveURL, appRoot: appRoot, metadata: metadata)
        let info = try appInfo(from: infoEntry.data)
        return try readStreamingAppBundle(
            at: archiveURL,
            appRoot: appRoot,
            info: info,
            metadata: metadata
        )
    }

    func indexedArchiveMetadata(at archiveURL: URL) throws -> [String: ZipArchiveService.EntryMetadata] {
        let entries: [ZipArchiveService.EntryMetadata]
        do {
            entries = try ZipArchiveService.listEntriesStreaming(at: archiveURL)
        } catch {
            throw AuditError.invalidArchive("ZIP archive parsing failed: \(error.localizedDescription)")
        }
        return try index(entries)
    }

    func readStreamingInfo(
        at archiveURL: URL,
        appRoot: String,
        metadata: [String: ZipArchiveService.EntryMetadata]
    ) throws -> ZipArchiveService.Entry {
        let infoPath = "\(appRoot.lowercased())/info.plist"
        guard let infoMetadata = metadata[infoPath], !infoMetadata.isDirectory else {
            throw AuditError.invalidInfoPlist
        }
        let entries: [ZipArchiveService.Entry]
        do {
            entries = try ZipArchiveService.readEntriesStreaming(
                at: archiveURL,
                matchingPaths: [infoPath],
                maximumUncompressedBytes: 16 * 1_024 * 1_024
            )
        } catch {
            throw AuditError.invalidArchive("ZIP archive parsing failed: \(error.localizedDescription)")
        }
        guard let infoEntry = entries.first else { throw AuditError.invalidInfoPlist }
        return infoEntry
    }

    private func readStreamingAppBundle(
        at archiveURL: URL,
        appRoot: String,
        info: [String: Any],
        metadata: [String: ZipArchiveService.EntryMetadata]
    ) throws -> AppBundleSnapshot {
        let executableName = (info["CFBundleExecutable"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let executableName,
              !executableName.isEmpty,
              !executableName.contains("/"),
              !executableName.contains("\\") else {
            throw AuditError.missingExecutable("(not declared)")
        }
        let executablePath = "\(appRoot)/\(executableName)"
        let executableKey = executablePath.lowercased()
        guard let executableMetadata = metadata[executableKey], !executableMetadata.isDirectory else {
            throw AuditError.missingExecutable(executableName)
        }
        let profilePath = "\(appRoot.lowercased())/embedded.mobileprovision"
        let resourcesPath = "\(appRoot.lowercased())/_codesignature/coderesources"
        var selectedPaths: Set<String> = [executableKey]
        if metadata[profilePath] != nil { selectedPaths.insert(profilePath) }
        if metadata[resourcesPath] != nil { selectedPaths.insert(resourcesPath) }
        let selectedEntries: [ZipArchiveService.Entry]
        do {
            selectedEntries = try ZipArchiveService.readEntriesStreaming(
                at: archiveURL,
                matchingPaths: selectedPaths
            )
        } catch {
            throw AuditError.invalidArchive("ZIP archive parsing failed: \(error.localizedDescription)")
        }
        let selectedIndex = try index(selectedEntries)
        guard let executable = selectedIndex[executableKey] else {
            throw AuditError.invalidArchive("Required app bundle executable could not be read.")
        }
        return AppBundleSnapshot(
            path: appRoot,
            info: info,
            executablePath: executablePath,
            executableData: executable.data,
            profileData: selectedIndex[profilePath]?.data,
            hasCodeResources: selectedIndex[resourcesPath] != nil
        )
    }

    private func auditedReport(
        for bundle: AppBundleSnapshot,
        requireSignedArtifact: Bool,
        includeMainExecutable: Bool
    ) throws -> Report {
        let identifier = (bundle.info["CFBundleIdentifier"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let identifier, !identifier.isEmpty else { throw AuditError.invalidBundleIdentifier }
        var findings: [Finding] = []
        let expirationDate = bundle.profileData.flatMap {
            profileDate(from: $0, requireSignedArtifact: requireSignedArtifact, findings: &findings)
        }
        auditSigningMaterials(
            hasProfile: bundle.profileData != nil,
            profileExpirationDate: expirationDate,
            hasCodeResources: bundle.hasCodeResources,
            requireSignedArtifact: requireSignedArtifact,
            findings: &findings
        )
        let fairPlay = inspectFairPlay(
            bundle.executableData,
            requireSignedArtifact: requireSignedArtifact,
            findings: &findings
        )
        let dependencies = try? TweakDependencyInspector().inspect(machOData: bundle.executableData)
        let diagnostics = AuditDiagnostics(
            bundleIdentifier: identifier,
            expirationDate: expirationDate,
            fairPlay: fairPlay,
            dependencies: dependencies,
            findings: findings
        )
        return makeReport(for: bundle, diagnostics: diagnostics, includeMainExecutable: includeMainExecutable)
    }

    func appInfo(from data: Data) throws -> [String: Any] {
        let propertyList: Any
        do {
            propertyList = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        } catch {
            throw AuditError.invalidInfoPlist
        }
        guard let info = propertyList as? [String: Any] else { throw AuditError.invalidInfoPlist }
        return info
    }

    func recordArchiveFailure(detail: String, path: String? = nil, size: Int? = nil) {
        let state = ["path": path, "sizeBytes": size.map(String.init)].compactMapValues { $0 }
        Task {
            await DiagnosticLogger.shared.record(
                domain: .library,
                operation: "signed-archive-audit",
                stage: "failed",
                severity: .error,
                errorCode: "Signing.SignedArchiveAuditor.AuditError:4",
                humanSummary: "The selected IPA archive could not be audited.",
                technicalDetail: detail,
                state: state
            )
        }
    }

    func archiveEntries(from data: Data) throws -> [ZipArchiveService.Entry] {
        do {
            return try ZipArchiveService.readEntries(from: data)
        } catch {
            let detail = "ZIP archive parsing failed: \(error.localizedDescription); size=\(data.count) bytes"
            recordArchiveFailure(detail: detail)
            throw AuditError.invalidArchive(detail)
        }
    }

    private func appBundle(in entries: [String: ZipArchiveService.Entry]) throws -> AppBundleSnapshot {
        let appRoot = try mainAppRoot(in: entries)
        guard let infoEntry = entries["\(appRoot.lowercased())/info.plist"] else {
            throw AuditError.invalidInfoPlist
        }
        let info = try appInfo(from: infoEntry.data)
        let executableName = (info["CFBundleExecutable"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let executableName,
              !executableName.isEmpty,
              !executableName.contains("/"),
              !executableName.contains("\\") else {
            throw AuditError.missingExecutable("(not declared)")
        }
        let executablePath = "\(appRoot)/\(executableName)"
        guard let executable = entries[executablePath.lowercased()], !executable.isDirectory else {
            throw AuditError.missingExecutable(executableName)
        }
        let profilePath = "\(appRoot)/embedded.mobileprovision".lowercased()
        let resourcesPath = "\(appRoot)/_codesignature/coderesources".lowercased()
        return AppBundleSnapshot(
            path: appRoot,
            info: info,
            executablePath: executablePath,
            executableData: executable.data,
            profileData: entries[profilePath]?.data,
            hasCodeResources: entries[resourcesPath] != nil
        )
    }

    private func makeReport(
        for bundle: AppBundleSnapshot,
        diagnostics: AuditDiagnostics,
        includeMainExecutable: Bool
    ) -> Report {
        let displayName = (bundle.info["CFBundleDisplayName"] as? String)
            ?? (bundle.info["CFBundleName"] as? String)
            ?? bundle.path.split(separator: "/").last.map(String.init)?.replacingOccurrences(of: ".app", with: "")
            ?? "Application"
        let version = (bundle.info["CFBundleShortVersionString"] as? String)
            ?? (bundle.info["CFBundleVersion"] as? String)
            ?? "Unknown"
        return Report(
            appBundlePath: bundle.path,
            bundleIdentifier: diagnostics.bundleIdentifier,
            displayName: displayName,
            version: version,
            executablePath: bundle.executablePath,
            hasProvisioningProfile: bundle.profileData != nil,
            profileExpirationDate: diagnostics.expirationDate,
            hasCodeResources: bundle.hasCodeResources,
            isFairPlayEncrypted: diagnostics.fairPlay?.isFairPlayEncrypted,
            linkedLibraries: diagnostics.dependencies?.linkedLibraries ?? [],
            findings: diagnostics.findings,
            mainExecutableData: includeMainExecutable ? bundle.executableData : nil
        )
    }

    func index(_ entries: [ZipArchiveService.Entry]) throws -> [String: ZipArchiveService.Entry] {
        var indexed: [String: ZipArchiveService.Entry] = [:]
        for entry in entries {
            guard let safePath = ZipArchiveService.sanitizeRelativePath(entry.path), !safePath.isEmpty else {
                recordArchiveFailure(detail: "Offending archive entry path: \(entry.path)")
                throw AuditError.unsafeEntry(entry.path)
            }
            // Explicit directory records (including trailing-slash entries) are harmless metadata.
            // They are validated above but do not participate in file-path indexing or duplicates.
            if entry.isDirectory || entry.path.hasSuffix("/") { continue }
            let key = safePath.lowercased()
            guard indexed[key] == nil else { throw AuditError.duplicateEntry(safePath) }
            indexed[key] = entry
        }
        return indexed
    }

    func index(_ entries: [ZipArchiveService.EntryMetadata]) throws -> [String: ZipArchiveService.EntryMetadata] {
        var indexed: [String: ZipArchiveService.EntryMetadata] = [:]
        for entry in entries {
            guard let safePath = ZipArchiveService.sanitizeRelativePath(entry.path), !safePath.isEmpty else {
                recordArchiveFailure(detail: "Offending archive entry path: \(entry.path)")
                throw AuditError.unsafeEntry(entry.path)
            }
            if entry.isDirectory || entry.path.hasSuffix("/") { continue }
            let key = safePath.lowercased()
            guard indexed[key] == nil else { throw AuditError.duplicateEntry(safePath) }
            indexed[key] = entry
        }
        return indexed
    }

    func mainAppRoot(in entries: [String: ZipArchiveService.Entry]) throws -> String {
        try mainAppRoot(in: Array(entries.keys))
    }

    func mainAppRoot(in paths: [String]) throws -> String {
        let roots = Set(paths.compactMap { key -> String? in
            let components = key.split(separator: "/")
            guard components.count >= 2,
                  components[0] == "payload",
                  components[1].hasSuffix(".app") else { return nil }
            return "Payload/\(components[1])"
        })
        guard !roots.isEmpty else { throw AuditError.missingAppBundle }
        guard roots.count == 1 else { throw AuditError.ambiguousAppBundles }
        guard let root = roots.sorted().first else { throw AuditError.missingAppBundle }
        return root
    }

    func profileDate(
        from data: Data,
        requireSignedArtifact: Bool,
        findings: inout [Finding]
    ) -> Date? {
        do {
            let profile = try MobileProvisionParser.propertyList(from: data)
            return profile["ExpirationDate"] as? Date
        } catch {
            findings.append(Finding(
                code: .invalidProvisioningProfile,
                severity: requireSignedArtifact ? .error : .warning,
                message: "The embedded provisioning profile could not be read."
            ))
            return nil
        }
    }

    func inspectFairPlay(
        _ executableData: Data,
        requireSignedArtifact: Bool,
        findings: inout [Finding]
    ) -> FairPlayInspector.Report? {
        guard let report = try? FairPlayInspector().inspect(data: executableData) else {
            findings.append(Finding(
                code: .malformedMachO,
                severity: requireSignedArtifact ? .error : .warning,
                message: "The declared app executable could not be parsed as a Mach-O binary."
            ))
            return nil
        }
        guard report.isFairPlayEncrypted else { return report }
        findings.append(Finding(
            code: .fairPlayEncrypted,
            severity: requireSignedArtifact ? .error : .warning,
            message: "The main executable is FairPlay encrypted and cannot be installed or signed."
        ))
        return report
    }

    func auditSigningMaterials(
        hasProfile: Bool,
        profileExpirationDate: Date?,
        hasCodeResources: Bool,
        requireSignedArtifact: Bool,
        findings: inout [Finding]
    ) {
        let severity: Severity = requireSignedArtifact ? .error : .warning
        if !hasProfile {
            findings.append(Finding(
                code: .missingProvisioningProfile,
                severity: severity,
                message: "No embedded provisioning profile was found in the app bundle."
            ))
        }
        if !hasCodeResources {
            findings.append(Finding(
                code: .missingCodeResources,
                severity: severity,
                message: "No _CodeSignature/CodeResources file was found in the app bundle."
            ))
        }
        if let profileExpirationDate, profileExpirationDate <= .now {
            findings.append(Finding(
                code: .expiredProvisioningProfile,
                severity: severity,
                message: "The embedded provisioning profile has expired."
            ))
        }
    }
}
