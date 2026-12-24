//
//  IPAPackageWorkspace.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CoreFoundation
import Foundation

/// Safe extraction and transactional repacking for the Files package editor.
/// The original archive is read-only; edits happen in a bounded workspace and
/// a validated output is published only after the complete archive is written.
public enum IPAPackageWorkspace {
    public enum WorkspaceError: LocalizedError, Equatable, Sendable {
        case unsafeLocation
        case unsupportedPackage
        case destinationExists
        case unsafeTree(String)
        case packageStructure(String)
        case invalidBundleIdentifier(String)
        case invalidExecutable(String)
        case invalidDeviceDeclaration(String)
        case operationFailed(String)

        public var errorDescription: String? {
            switch self {
            case .unsafeLocation:
                "The package or workspace location is not a safe regular file or directory."
            case .unsupportedPackage:
                "Choose a readable IPA or TIPA package."
            case .destinationExists:
                "The export destination already exists; choose a new output name."
            case .unsafeTree(let path):
                "The extracted package contains an unsafe path, link, or file type: \(path)"
            case .packageStructure(let detail):
                "The package structure is invalid: \(detail)"
            case .invalidBundleIdentifier(let value):
                "A bundle contains an invalid identifier: \(value)"
            case .invalidExecutable(let path):
                "A bundle executable is missing or unsafe: \(path)"
            case .invalidDeviceDeclaration(let path):
                "A bundle has an invalid supported-device declaration: \(path)"
            case .operationFailed(let detail):
                "The package operation failed: \(detail)"
            }
        }
    }

    private struct TreeFile {
        let relativePath: String
        let url: URL
        let isDirectory: Bool
        let size: Int64
    }

    private static let maximumInfoPlistBytes: Int64 = 8 * 1_024 * 1_024
    private static let maximumArchivePathBytes = 4_096
    private static let maximumArchivePathComponents = 128
    private static let maximumBundleCount = 2_000
    private static let bundleSuffixes: Set<String> = ["app", "appex", "framework", "xpc", "bundle"]
    private static let requiredExecutableBundleSuffixes: Set<String> = ["app", "appex", "xpc"]
    private static let deviceFamilies: Set<Int> = [1, 2, 3, 4, 6, 7]

    /// Extracts to a new, unique child of `workspaceRoot`. Every archive member
    /// is path checked, size bounded, decompressed and CRC verified before the
    /// extracted directory is published. A failed extraction removes staging.
    public static func extract(
        from archiveURL: URL,
        into workspaceRoot: URL,
        limits: ArchiveExtractionLimits = .standard
    ) throws -> URL {
        guard archiveURL.isFileURL,
            ["ipa", "tipa"].contains(archiveURL.pathExtension.lowercased()),
            let sourceValues = try? archiveURL.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
            sourceValues.isRegularFile == true, sourceValues.isSymbolicLink != true
        else { throw WorkspaceError.unsupportedPackage }

        let manager = FileManager.default
        try manager.createDirectory(at: workspaceRoot, withIntermediateDirectories: true)
        guard isRegularDirectory(workspaceRoot) else { throw WorkspaceError.unsafeLocation }
        let finalDirectory = workspaceRoot.appendingPathComponent(
            "IPA-Edit-\(UUID().uuidString)", isDirectory: true)
        let stagingDirectory = workspaceRoot.appendingPathComponent(
            ".ipa-edit-\(UUID().uuidString).partial", isDirectory: true)
        do {
            let archive = try FileBackedZipArchiveReader(contentsOf: archiveURL)
            guard Int64(archive.entries.count) <= limits.maximumEntryCount else {
                throw WorkspaceError.unsafeTree("archive entry count limit")
            }
            for entry in archive.entries {
                let components = entry.name.split(separator: "/")
                guard ArchivePathGuard.isSafe(entry.name), !entry.isSymbolicLink,
                    entry.name.utf8.count <= maximumArchivePathBytes,
                    components.count <= maximumArchivePathComponents
                else { throw WorkspaceError.unsafeTree(entry.name) }
            }
            try archive.extract(to: stagingDirectory, limits: limits)
            _ = try scanTree(at: stagingDirectory, limits: limits)
            try manager.moveItem(at: stagingDirectory, to: finalDirectory)
            return finalDirectory
        } catch {
            try? manager.removeItem(at: stagingDirectory)
            throw error
        }
    }

    /// Validates an already extracted package tree with the same structural,
    /// plist, bundle-identity, device-declaration, and executable-reference
    /// rules used for transactional editing and repacking.
    public static func validateExtractedPackage(at packageDirectory: URL) throws {
        guard isRegularDirectory(packageDirectory) else { throw WorkspaceError.unsafeLocation }
        let files = try scanTree(at: packageDirectory, limits: .standard)
        try validatePackageTree(files)
    }

    /// Lists Info.plist files belonging to app and nested bundle containers.
    /// Returned paths are relative to the extracted archive root and can be
    /// passed directly to the structured Files editor.
    public static func infoPlistPaths(in packageDirectory: URL) throws -> [String] {
        let files = try scanTree(at: packageDirectory, limits: .standard)
        let paths = Set(files.map(\.relativePath))
        return files.compactMap { file in
            guard !file.isDirectory, file.relativePath.hasPrefix("Payload/"),
                file.relativePath.hasSuffix("/Info.plist")
            else { return nil }
            let components = file.relativePath.split(separator: "/")
            guard components.dropLast().contains(where: { component in
                guard let suffix = component.split(separator: ".").last else { return false }
                return bundleSuffixes.contains(String(suffix).lowercased())
            }), paths.contains(file.relativePath)
            else { return nil }
            return file.relativePath
        }.sorted()
    }

    /// Repackages a user-edited extraction to a new IPA/TIPA. The source tree
    /// is never modified. Unsafe links/special files, malformed metadata,
    /// invalid executables and invalid device declarations are rejected. The
    /// destination appears only after archive post-validation succeeds.
    @discardableResult
    public static func repack(
        directory packageDirectory: URL,
        to outputURL: URL,
        limits: ArchiveExtractionLimits = .standard
    ) throws -> AppBundleInfo {
        guard outputURL.isFileURL,
            ["ipa", "tipa"].contains(outputURL.pathExtension.lowercased()),
            isRegularDirectory(packageDirectory)
        else { throw WorkspaceError.unsafeLocation }
        let sourceRoot = packageDirectory.standardizedFileURL.resolvingSymlinksInPath()
        let resolvedOutput = outputURL.standardizedFileURL
        guard !isContained(resolvedOutput.path, under: sourceRoot.path) else {
            throw WorkspaceError.unsafeLocation
        }
        let parent = outputURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        guard isRegularDirectory(parent) else { throw WorkspaceError.unsafeLocation }
        guard !FileManager.default.fileExists(atPath: outputURL.path) else {
            throw WorkspaceError.destinationExists
        }

        let files = try scanTree(at: packageDirectory, limits: limits)
        try validatePackageTree(files)
        var writer = ZipArchiveWriter()
        do {
            try writer.addDirectory(packageDirectory)
        } catch {
            throw WorkspaceError.operationFailed(error.localizedDescription)
        }
        let temporaryURL = parent.appendingPathComponent(
            ".\(outputURL.deletingPathExtension().lastPathComponent).\(UUID().uuidString).partial.\(outputURL.pathExtension)")
        defer { try? FileManager.default.removeItem(at: temporaryURL) }
        do {
            try writer.write(to: temporaryURL)
            let archive = try FileBackedZipArchiveReader(contentsOf: temporaryURL)
            let expectedFiles = Set(files.filter { !$0.isDirectory }.map(\.relativePath))
            let actualFiles = Set(archive.entries.filter { !$0.isDirectory }.map(\.name))
            guard expectedFiles == actualFiles else {
                throw WorkspaceError.packageStructure("the repacked archive member list changed")
            }
            let findings = PreflightCheck.check(url: temporaryURL)
            guard findings.isEmpty else {
                throw WorkspaceError.packageStructure(
                    findings.map(\.message).joined(separator: " "))
            }
            let integrity = IPAPackageIntegrityValidator().validate(temporaryURL)
            guard integrity.archiveMembersVerified,
                integrity.status != .blocked, integrity.status != .unavailable,
                integrity.inspection != nil
            else {
                let reason = integrity.findings.map(\.message).joined(separator: " ")
                throw WorkspaceError.packageStructure(
                    reason.isEmpty ? "The repacked archive could not be fully verified." : reason)
            }
            let metadata = try IPAInspector().inspect(contentsOf: temporaryURL)
            try FileManager.default.moveItem(at: temporaryURL, to: outputURL)
            return metadata
        } catch let error as WorkspaceError {
            throw error
        } catch {
            throw WorkspaceError.operationFailed(error.localizedDescription)
        }
    }

    private static func scanTree(
        at root: URL,
        limits: ArchiveExtractionLimits
    ) throws -> [TreeFile] {
        guard isRegularDirectory(root),
            let enumerator = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: [
                    .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
                ],
                options: [])
        else { throw WorkspaceError.unsafeLocation }
        let normalizedRoot = root.standardizedFileURL.resolvingSymlinksInPath()
        var result: [TreeFile] = []
        var canonicalPaths = Set<String>()
        var filePaths = Set<String>()
        var ancestorPaths = Set<String>()
        var totalBytes: Int64 = 0
        for case let url as URL in enumerator {
            let path = url.standardizedFileURL.path
            guard isContained(path, under: normalizedRoot.path) else {
                throw WorkspaceError.unsafeTree(url.lastPathComponent)
            }
            let relative = String(path.dropFirst(normalizedRoot.path.count + 1))
            guard ArchivePathGuard.isSafe(relative),
                relative.utf8.count <= maximumArchivePathBytes,
                relative.split(separator: "/").count <= maximumArchivePathComponents,
                let values = try? url.resourceValues(forKeys: [
                    .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
                ]), values.isSymbolicLink != true
            else { throw WorkspaceError.unsafeTree(relative) }
            let isDirectory = values.isDirectory == true
            guard isDirectory || values.isRegularFile == true else {
                throw WorkspaceError.unsafeTree(relative)
            }
            let canonical = relative.precomposedStringWithCanonicalMapping.lowercased()
            guard canonicalPaths.insert(canonical).inserted else {
                throw WorkspaceError.unsafeTree(relative)
            }
            if !isDirectory { filePaths.insert(canonical) }
            let pathComponents = relative.split(separator: "/")
            if pathComponents.count > 1 {
                var parent = ""
                for component in pathComponents.dropLast() {
                    parent = parent.isEmpty ? String(component) : parent + "/" + component
                    ancestorPaths.insert(parent.precomposedStringWithCanonicalMapping.lowercased())
                }
            }
            let size = isDirectory ? 0 : Int64(values.fileSize ?? -1)
            guard size >= 0, size <= limits.maximumEntryBytes else {
                throw WorkspaceError.unsafeTree(relative)
            }
            if !isDirectory {
                let (sum, overflow) = totalBytes.addingReportingOverflow(size)
                guard !overflow, sum <= limits.maximumTotalBytes else {
                    throw WorkspaceError.unsafeTree(relative)
                }
                totalBytes = sum
            }
            result.append(TreeFile(
                relativePath: relative, url: url,
                isDirectory: isDirectory, size: size))
            guard Int64(result.count) <= limits.maximumEntryCount else {
                throw WorkspaceError.unsafeTree("entry count limit")
            }
        }
        guard filePaths.isDisjoint(with: ancestorPaths) else {
            throw WorkspaceError.unsafeTree("file/directory path conflict")
        }
        return result.sorted { $0.relativePath < $1.relativePath }
    }

    private static func validatePackageTree(_ files: [TreeFile]) throws {
        let filePaths = Set(files.filter { !$0.isDirectory }.map(\.relativePath))
        let directories = Set(files.filter(\.isDirectory).map(\.relativePath))
        let payloadApps = directories.filter { path in
            path.hasPrefix("Payload/")
                && !path.dropFirst("Payload/".count).contains("/")
                && path.lowercased().hasSuffix(".app")
        }.sorted()
        guard payloadApps.count == 1, directories.contains("Payload") else {
            throw WorkspaceError.packageStructure(
                "Payload must contain exactly one top-level .app bundle")
        }

        var bundleInfoPaths: [(path: String, suffix: String)] = []
        for file in files where !file.isDirectory && file.relativePath.hasSuffix("/Info.plist") {
            let components = file.relativePath.split(separator: "/")
            guard let bundle = components.dropLast().last else { continue }
            let suffix = bundleSuffix(of: String(bundle))
            guard bundleSuffixes.contains(suffix) else { continue }
            bundleInfoPaths.append((file.relativePath, suffix))
        }
        guard bundleInfoPaths.count <= maximumBundleCount else {
            throw WorkspaceError.packageStructure("too many nested bundle property lists")
        }
        let infoSet = Set(bundleInfoPaths.map(\.path))
        for bundlePath in directories where bundleSuffixes.contains(bundleSuffix(of: bundlePath)) {
            let infoPath = bundlePath + "/Info.plist"
            if requiredExecutableBundleSuffixes.contains(bundleSuffix(of: bundlePath)) {
                guard infoSet.contains(infoPath) else {
                    throw WorkspaceError.packageStructure("missing \(infoPath)")
                }
            }
        }

        let mainInfoPath = payloadApps[0] + "/Info.plist"
        guard bundleInfoPaths.contains(where: { $0.path == mainInfoPath }),
            filePaths.contains(mainInfoPath)
        else {
            throw WorkspaceError.packageStructure(
                "the top-level app Info.plist is missing or ambiguous")
        }

        var executableBundleIdentifiers: [(path: String, identifier: String, suffix: String)] = []
        var mainBundleIdentifier: String?
        for item in bundleInfoPaths {
            guard let plistFile = files.first(where: { $0.relativePath == item.path }),
                plistFile.size <= maximumInfoPlistBytes
            else {
                throw WorkspaceError.packageStructure(
                    "property list exceeds the editing limit at \(item.path)")
            }
            let data: Data
            do { data = try Data(contentsOf: plistFile.url) }
            catch { throw WorkspaceError.packageStructure("could not read \(item.path)") }
            guard Int64(data.count) <= maximumInfoPlistBytes,
                let plist = try? PropertyListSerialization.propertyList(
                    from: data, options: [], format: nil) as? [String: Any]
            else {
                throw WorkspaceError.packageStructure(
                    "malformed property list at \(item.path)")
            }

            let requiredIdentity = requiredExecutableBundleSuffixes.contains(item.suffix)
            if let rawIdentifier = plist["CFBundleIdentifier"] {
                guard let identifier = rawIdentifier as? String,
                    BundleIdentifierPolicy.isValid(identifier)
                else {
                    throw WorkspaceError.invalidBundleIdentifier(String(describing: rawIdentifier))
                }
                if requiredIdentity {
                    executableBundleIdentifiers.append((item.path, identifier, item.suffix))
                    if item.path == mainInfoPath { mainBundleIdentifier = identifier }
                }
            } else if requiredIdentity {
                throw WorkspaceError.packageStructure("missing bundle identifier at \(item.path)")
            }
            if let rawExecutable = plist["CFBundleExecutable"] {
                guard let executable = rawExecutable as? String, !executable.isEmpty else {
                    throw WorkspaceError.invalidExecutable(item.path)
                }
                let components = executable.split(separator: "/")
                guard components.count == 1, ArchivePathGuard.isSafe(executable),
                    executable.utf8.count <= 255
                else { throw WorkspaceError.invalidExecutable(item.path) }
                let bundleDirectory = String(item.path.dropLast("/Info.plist".count))
                let executablePath = bundleDirectory + "/" + executable
                guard filePaths.contains(executablePath) else {
                    throw WorkspaceError.invalidExecutable(executablePath)
                }
            } else if requiredIdentity {
                throw WorkspaceError.invalidExecutable(item.path)
            }
            try validateDeviceDeclarations(plist, at: item.path)
        }
        let duplicateIdentifiers = Dictionary(
            grouping: executableBundleIdentifiers,
            by: { $0.identifier.lowercased() })
            .filter { $0.value.count > 1 }
        guard duplicateIdentifiers.isEmpty else {
            throw WorkspaceError.packageStructure("nested executable bundles reuse a bundle identifier")
        }
        if let mainBundleIdentifier {
            for bundle in executableBundleIdentifiers where bundle.suffix == "appex" {
                guard bundle.identifier.hasPrefix(mainBundleIdentifier + ".") else {
                    throw WorkspaceError.packageStructure(
                        "extension identifier does not belong to the containing app at \(bundle.path)")
                }
            }
        }
    }

    private static func validateDeviceDeclarations(
        _ plist: [String: Any], at path: String
    ) throws {
        if let rawFamilies = plist["UIDeviceFamily"] {
            guard let values = rawFamilies as? [NSNumber], !values.isEmpty,
                values.count <= 16,
                values.allSatisfy({ number in
                    CFGetTypeID(number) != CFBooleanGetTypeID()
                        && deviceFamilies.contains(number.intValue)
                        && number.intValue == number.doubleValue
                })
            else { throw WorkspaceError.invalidDeviceDeclaration(path) }
        }
        if let rawDevices = plist["UISupportedDevices"] {
            guard let values = rawDevices as? [String], values.count <= 10_000,
                values.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 128 })
            else { throw WorkspaceError.invalidDeviceDeclaration(path) }
        }
        if let minimumOS = plist["MinimumOSVersion"] {
            guard let value = minimumOS as? String, isNumericVersion(value) else {
                throw WorkspaceError.invalidDeviceDeclaration(path)
            }
        }
    }

    private static func bundleSuffix(of path: String) -> String {
        guard let component = path.split(separator: "/").last,
            let suffix = component.split(separator: ".").last
        else { return "" }
        return String(suffix).lowercased()
    }

    private static func isNumericVersion(_ value: String) -> Bool {
        let components = value.split(separator: ".", omittingEmptySubsequences: false)
        return !components.isEmpty && components.count <= 4
            && components.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
    }

    private static func isRegularDirectory(_ url: URL) -> Bool {
        guard url.isFileURL,
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        else { return false }
        return values.isDirectory == true && values.isSymbolicLink != true
    }

    private static func isContained(_ path: String, under root: String) -> Bool {
        path == root || path.hasPrefix(root + "/")
    }
}
