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
        case fileCollision(String)
        case protectedFile(String)
        case unsupportedFile(String)
        case invalidRelativePath(String)
        case insufficientStorage
        case recoveryCopy(path: String, detail: String)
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
            case .fileCollision(let path):
                "A file or case-insensitive path collision already exists at \(path)."
            case .protectedFile(let path):
                "This signing-sensitive or structured bundle file is protected from generic file operations: \(path)"
            case .unsupportedFile(let path):
                "Only bounded regular resource files can be edited here: \(path)"
            case .invalidRelativePath(let path):
                "The package-relative file path is unsafe or outside the workspace: \(path)"
            case .insufficientStorage:
                "There is not enough free storage to safely stage this package operation."
            case .recoveryCopy(let path, let detail):
                "The operation could not be rolled back safely (\(detail)). Recovery copy preserved at \(path)."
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
        let hasExecutablePermission: Bool
    }

    public struct FileEntry: Identifiable, Sendable, Equatable {
        public let path: String
        public let name: String
        public let isDirectory: Bool
        public let size: Int64
        public let isExecutable: Bool
        public let isProtected: Bool
        public var id: String { path }
    }

    public struct FileFingerprint: Sendable, Equatable, Hashable {
        public let byteCount: Int64
        public let sha256: String
    }

    /// File hashes captured from an isolated edit workspace before changes.
    public struct Snapshot: Sendable, Equatable {
        public let files: [String: FileFingerprint]
        public let totalBytes: Int64
        public let capturedAt: Date
    }

    public enum FileChangeKind: String, Sendable, Codable, Hashable {
        case added
        case replaced
        case renamed
        case removed
    }

    public struct FileChange: Identifiable, Sendable, Equatable {
        public let kind: FileChangeKind
        public let path: String
        public let previousPath: String?
        public let byteCount: Int64
        public let signingSensitive: Bool
        public var id: String { "\(kind.rawValue):\(previousPath ?? ""):\(path)" }
        public var requiresResigning: Bool { true }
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
        limits: ArchiveExtractionLimits = .standard,
        control: ArchiveExtractionControl? = nil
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
            try check(control)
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
            try archive.extract(to: stagingDirectory, limits: limits, control: control)
            let extractedFiles = try scanTree(at: stagingDirectory, limits: limits, control: control)
            try validatePackageTree(extractedFiles, control: control)
            try check(control)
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
    public static func validateExtractedPackage(
        at packageDirectory: URL, control: ArchiveExtractionControl? = nil
    ) throws {
        guard isRegularDirectory(packageDirectory) else { throw WorkspaceError.unsafeLocation }
        let files = try scanTree(at: packageDirectory, limits: .standard, control: control)
        try validatePackageTree(files, control: control)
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

    /// Lists the direct children of a package-relative directory. Paths are
    /// returned with archive-root-relative names for use by edit operations.
    public static func files(
        in packageDirectory: URL, relativeDirectory: String = ""
    ) throws -> [FileEntry] {
        let normalizedDirectory = try normalizedRelativePath(relativeDirectory, allowingRoot: true)
        let tree = try scanTree(at: packageDirectory, limits: .standard)
        let executablePaths = declaredExecutables(in: packageDirectory, tree: tree)
        let directoryPrefix = normalizedDirectory.isEmpty ? "" : normalizedDirectory + "/"
        guard normalizedDirectory.isEmpty || tree.contains(where: {
            $0.isDirectory && $0.relativePath == normalizedDirectory
        }) else { throw WorkspaceError.invalidRelativePath(relativeDirectory) }

        return tree.compactMap { item in
            guard item.relativePath.hasPrefix(directoryPrefix) else { return nil }
            let suffix = String(item.relativePath.dropFirst(directoryPrefix.count))
            guard !suffix.isEmpty, !suffix.contains("/") else { return nil }
            let isExecutable = executablePaths.contains(item.relativePath)
                || item.hasExecutablePermission
                || (!item.isDirectory && isMachOFile(item.url))
            return FileEntry(
                path: item.relativePath,
                name: suffix,
                isDirectory: item.isDirectory,
                size: item.size,
                isExecutable: isExecutable,
                isProtected: isProtectedPath(item.relativePath) || isExecutable)
        }.sorted {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    /// Captures exact file sizes and SHA-256 values for change tracking. It
    /// streams bounded files and observes cancellation between chunks.
    public static func snapshot(
        of packageDirectory: URL,
        limits: ArchiveExtractionLimits = .standard,
        control: ArchiveExtractionControl? = nil,
        onProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) throws -> Snapshot {
        let tree = try scanTree(at: packageDirectory, limits: limits, control: control)
            .filter { !$0.isDirectory }
        var values: [String: FileFingerprint] = [:]
        values.reserveCapacity(tree.count)
        var total: Int64 = 0
        for (index, item) in tree.enumerated() {
            try check(control)
            let digest = try fingerprint(of: item.url, control: control)
            values[item.relativePath] = digest
            let (sum, overflow) = total.addingReportingOverflow(digest.byteCount)
            guard !overflow, sum <= limits.maximumTotalBytes else {
                throw WorkspaceError.unsafeTree("snapshot expanded-size limit")
            }
            total = sum
            onProgress?(index + 1, tree.count)
        }
        return Snapshot(files: values, totalBytes: total, capturedAt: Date())
    }

    /// Compares the live edit workspace with its source snapshot. Identical
    /// removed/added files are paired as renames; other changes remain
    /// explicit additions, replacements, or removals.
    public static func changes(
        from baseline: Snapshot,
        in packageDirectory: URL,
        limits: ArchiveExtractionLimits = .standard,
        control: ArchiveExtractionControl? = nil
    ) throws -> [FileChange] {
        let current = try snapshot(
            of: packageDirectory, limits: limits, control: control)
        var old = baseline.files
        var new = current.files
        var result: [FileChange] = []

        for path in Set(old.keys).intersection(new.keys).sorted() {
            guard let before = old.removeValue(forKey: path),
                let after = new.removeValue(forKey: path), before != after
            else { continue }
            result.append(FileChange(
                kind: .replaced, path: path, previousPath: nil,
                byteCount: after.byteCount, signingSensitive: isSensitive(path, in: packageDirectory)))
        }

        var removedByFingerprint: [FileFingerprint: [String]] = [:]
        for (path, fingerprint) in old {
            removedByFingerprint[fingerprint, default: []].append(path)
        }
        for key in removedByFingerprint.keys { removedByFingerprint[key]?.sort() }
        for path in new.keys.sorted() {
            guard let fingerprint = new[path],
                var candidates = removedByFingerprint[fingerprint], !candidates.isEmpty
            else { continue }
            let previousPath = candidates.removeFirst()
            removedByFingerprint[fingerprint] = candidates
            old.removeValue(forKey: previousPath)
            new.removeValue(forKey: path)
            result.append(FileChange(
                kind: .renamed, path: path, previousPath: previousPath,
                byteCount: fingerprint.byteCount,
                signingSensitive: isSensitive(previousPath, in: packageDirectory)
                    || isSensitive(path, in: packageDirectory)))
        }
        for (path, fingerprint) in new {
            result.append(FileChange(
                kind: .added, path: path, previousPath: nil,
                byteCount: fingerprint.byteCount, signingSensitive: isSensitive(path, in: packageDirectory)))
        }
        for (path, fingerprint) in old {
            result.append(FileChange(
                kind: .removed, path: path, previousPath: nil,
                byteCount: fingerprint.byteCount, signingSensitive: isSensitive(path, in: packageDirectory)))
        }
        return result.sorted {
            if $0.path != $1.path { return $0.path < $1.path }
            return $0.kind.rawValue < $1.kind.rawValue
        }
    }

    /// Adds or replaces one regular resource file. Structured Info.plist,
    /// executable, profile, entitlement, and code-signature paths are reserved
    /// for their existing policy-aware workflows and cannot be silently replaced.
    public static func copyFile(
        from sourceURL: URL,
        to relativePath: String,
        in packageDirectory: URL,
        replacing: Bool = false,
        limits: ArchiveExtractionLimits = .standard
    ) throws {
        let targetPath = try normalizedRelativePath(relativePath)
        let sourceAttributes = try? FileManager.default.attributesOfItem(atPath: sourceURL.path)
        let sourcePermissions = (sourceAttributes?[.posixPermissions] as? NSNumber)?.intValue
        guard isRegularDirectory(packageDirectory), sourceURL.isFileURL,
            let sourcePermissions, (sourcePermissions & 0o111) == 0,
            let sourceValues = try? sourceURL.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
            sourceValues.isRegularFile == true, sourceValues.isSymbolicLink != true,
            let sourceSize = sourceValues.fileSize, sourceSize >= 0,
            Int64(sourceSize) <= limits.maximumEntryBytes,
            !isProtectedPath(targetPath), !isDeclaredExecutable(targetPath, in: packageDirectory)
        else { throw WorkspaceError.unsupportedFile(relativePath) }

        let tree = try scanTree(at: packageDirectory, limits: limits)
        try validateParentDirectory(for: targetPath, tree: tree)
        let canonical = canonicalPath(targetPath)
        let collision = tree.first { canonicalPath($0.relativePath) == canonical }
        if let collision {
            guard replacing, !collision.isDirectory else {
                throw WorkspaceError.fileCollision(relativePath)
            }
            guard !isSensitive(collision.relativePath, in: packageDirectory) else {
                throw WorkspaceError.protectedFile(collision.relativePath)
            }
        } else if replacing {
            throw WorkspaceError.invalidRelativePath("replace target does not exist: \(relativePath)")
        }
        guard !isMachOFile(sourceURL) else {
            throw WorkspaceError.unsupportedFile("Mach-O payloads must use the signing injection workflow")
        }
        try requireFreeSpace(at: packageDirectory, bytes: Int64(sourceSize), limits: limits)

        let targetURL = packageDirectory.appendingPathComponent(targetPath)
        let stageURL = targetURL.deletingLastPathComponent().appendingPathComponent(
            ".\(targetURL.lastPathComponent).\(UUID().uuidString).partial")
        let recoveryURL = packageDirectory.deletingLastPathComponent().appendingPathComponent(
            "IPA-Edit-Recovery-\(UUID().uuidString)", isDirectory: true)
        var backupMoved = false
        var newFilePublished = false
        do {
            try FileManager.default.copyItem(at: sourceURL, to: stageURL)
            let stagedAttributes = try? FileManager.default.attributesOfItem(atPath: stageURL.path)
            let stagedPermissions = (stagedAttributes?[.posixPermissions] as? NSNumber)?.intValue
            guard let stagedPermissions,
                let stagedValues = try? stageURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                stagedValues.isRegularFile == true, stagedValues.isSymbolicLink != true,
                (stagedPermissions & 0o111) == 0,
                stagedValues.fileSize == sourceSize
            else { throw WorkspaceError.operationFailed("The staged file changed while being copied.") }
            if collision != nil {
                try FileManager.default.moveItem(at: targetURL, to: recoveryURL)
                backupMoved = true
            }
            try FileManager.default.moveItem(at: stageURL, to: targetURL)
            newFilePublished = true
            try validatePackageTree(scanTree(at: packageDirectory, limits: limits))
            if backupMoved { try? FileManager.default.removeItem(at: recoveryURL) }
        } catch {
            try? FileManager.default.removeItem(at: stageURL)
            if newFilePublished { try? FileManager.default.removeItem(at: targetURL) }
            if backupMoved {
                do { try FileManager.default.moveItem(at: recoveryURL, to: targetURL) }
                catch let restoreError {
                    throw WorkspaceError.recoveryCopy(
                        path: recoveryURL.path,
                        detail: "edit failed (\(error.localizedDescription)); rollback failed (\(restoreError.localizedDescription))")
                }
            }
            if let workspaceError = error as? WorkspaceError { throw workspaceError }
            throw WorkspaceError.operationFailed(error.localizedDescription)
        }
    }

    /// Renames a regular resource file within the extracted package. Existing
    /// destinations are never overwritten, and bundle executables/signing files
    /// are reserved for the signing or structured metadata workflows.
    public static func renameFile(
        at relativePath: String,
        to newRelativePath: String,
        in packageDirectory: URL,
        limits: ArchiveExtractionLimits = .standard
    ) throws {
        let oldPath = try normalizedRelativePath(relativePath)
        let newPath = try normalizedRelativePath(newRelativePath)
        guard oldPath != newPath else { return }
        let tree = try scanTree(at: packageDirectory, limits: limits)
        guard let source = tree.first(where: { $0.relativePath == oldPath }), !source.isDirectory else {
            throw WorkspaceError.invalidRelativePath(relativePath)
        }
        guard !isSensitive(oldPath, in: packageDirectory), !isProtectedPath(newPath),
            !isDeclaredExecutable(newPath, in: packageDirectory)
        else { throw WorkspaceError.protectedFile(oldPath) }
        try validateParentDirectory(for: newPath, tree: tree)
        let canonical = canonicalPath(newPath)
        guard !tree.contains(where: { canonicalPath($0.relativePath) == canonical }) else {
            throw WorkspaceError.fileCollision(newRelativePath)
        }
        let oldURL = packageDirectory.appendingPathComponent(oldPath)
        let newURL = packageDirectory.appendingPathComponent(newPath)
        var moved = false
        do {
            try FileManager.default.moveItem(at: oldURL, to: newURL)
            moved = true
            try validatePackageTree(scanTree(at: packageDirectory, limits: limits))
        } catch {
            if moved {
                do { try FileManager.default.moveItem(at: newURL, to: oldURL) }
                catch let restoreError {
                    throw WorkspaceError.recoveryCopy(
                        path: newURL.path,
                        detail: "rename failed (\(error.localizedDescription)); rollback failed (\(restoreError.localizedDescription))")
                }
            }
            if let workspaceError = error as? WorkspaceError { throw workspaceError }
            throw WorkspaceError.operationFailed(error.localizedDescription)
        }
    }

    /// Removes one regular resource file by first moving it to a sibling
    /// recovery slot. If deletion fails the original path is restored, or the
    /// recovery path is surfaced rather than discarded.
    public static func removeFile(
        at relativePath: String,
        in packageDirectory: URL,
        limits: ArchiveExtractionLimits = .standard
    ) throws {
        let path = try normalizedRelativePath(relativePath)
        let tree = try scanTree(at: packageDirectory, limits: limits)
        guard let file = tree.first(where: { $0.relativePath == path }), !file.isDirectory else {
            throw WorkspaceError.invalidRelativePath(relativePath)
        }
        guard !isSensitive(path, in: packageDirectory) else { throw WorkspaceError.protectedFile(path) }
        let target = packageDirectory.appendingPathComponent(path)
        let recovery = packageDirectory.deletingLastPathComponent()
            .appendingPathComponent("IPA-Edit-Recovery-\(UUID().uuidString)")
        var moved = false
        do {
            try FileManager.default.moveItem(at: target, to: recovery)
            moved = true
            try validatePackageTree(scanTree(at: packageDirectory, limits: limits))
            try FileManager.default.removeItem(at: recovery)
        } catch {
            if moved, FileManager.default.fileExists(atPath: recovery.path) {
                do { try FileManager.default.moveItem(at: recovery, to: target) }
                catch let restoreError {
                    throw WorkspaceError.recoveryCopy(
                        path: recovery.path,
                        detail: "removal failed (\(error.localizedDescription)); rollback failed (\(restoreError.localizedDescription))")
                }
            }
            if let workspaceError = error as? WorkspaceError { throw workspaceError }
            throw WorkspaceError.operationFailed(error.localizedDescription)
        }
    }

    /// Repackages a user-edited extraction to a new IPA/TIPA. The source tree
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

    private static func normalizedRelativePath(
        _ path: String, allowingRoot: Bool = false
    ) throws -> String {
        if allowingRoot, path.isEmpty { return "" }
        guard ArchivePathGuard.isSafe(path), !path.hasSuffix("/"),
            path.utf8.count <= maximumArchivePathBytes,
            path.split(separator: "/").count <= maximumArchivePathComponents
        else { throw WorkspaceError.invalidRelativePath(path) }
        return path
    }

    private static func canonicalPath(_ path: String) -> String {
        path.precomposedStringWithCanonicalMapping.lowercased()
    }

    private static func validateParentDirectory(for path: String, tree: [TreeFile]) throws {
        let parent = String(path.split(separator: "/").dropLast().joined(separator: "/"))
        guard parent.isEmpty || tree.contains(where: { $0.isDirectory && $0.relativePath == parent }) else {
            throw WorkspaceError.invalidRelativePath("parent directory does not exist: \(parent)")
        }
    }

    private static func isProtectedPath(_ path: String) -> Bool {
        let components = path.split(separator: "/").map { String($0).lowercased() }
        guard let leaf = components.last else { return true }
        return components.contains("_codesignature") || components.contains("sc_info")
            || leaf == "info.plist" || leaf == "embedded.mobileprovision"
            || leaf == "coderesources" || leaf.hasSuffix(".entitlements")
            || leaf == "privacyinfo.xcprivacy"
    }

    private static func declaredExecutables(in root: URL, tree: [TreeFile]) -> Set<String> {
        let directories = tree.filter(\.isDirectory).map(\.relativePath)
        return Set(directories.compactMap { bundlePath in
            let plistURL = root.appendingPathComponent(bundlePath).appendingPathComponent("Info.plist")
            guard let values = try? plistURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                values.isRegularFile == true, values.isSymbolicLink != true,
                let data = try? Data(contentsOf: plistURL, options: [.mappedIfSafe]),
                data.count <= maximumInfoPlistBytes,
                let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)
                    as? [String: Any],
                let executable = plist["CFBundleExecutable"] as? String,
                ArchivePathGuard.isSafe(executable), !executable.contains("/"),
                executable.utf8.count <= 255
            else { return nil }
            return bundlePath + "/" + executable
        })
    }

    private static func isDeclaredExecutable(_ path: String, in root: URL) -> Bool {
        guard let files = try? scanTree(at: root, limits: .standard) else { return false }
        return declaredExecutables(in: root, tree: files).contains(path)
    }

    private static func isSensitive(_ path: String, in root: URL) -> Bool {
        let fileURL = root.appendingPathComponent(path)
        let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        let permissions = (attributes?[.posixPermissions] as? NSNumber)?.intValue ?? 0
        return isProtectedPath(path) || isDeclaredExecutable(path, in: root)
            || (permissions & 0o111) != 0 || isMachOFile(fileURL)
    }

    private static func isMachOFile(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let prefix = try? handle.read(upToCount: 4), prefix.count == 4 else {
            return false
        }
        return MachOImage.looksLikeMachO(prefix)
    }

    private static func fingerprint(
        of url: URL, control: ArchiveExtractionControl?
    ) throws -> FileFingerprint {
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: url) }
        catch { throw WorkspaceError.operationFailed(error.localizedDescription) }
        defer { try? handle.close() }
        var hasher = SHA256()
        var count: Int64 = 0
        while true {
            try check(control)
            let chunk: Data
            do { chunk = try handle.read(upToCount: 1_048_576) ?? Data() }
            catch { throw WorkspaceError.operationFailed(error.localizedDescription) }
            if chunk.isEmpty { break }
            let (next, overflow) = count.addingReportingOverflow(Int64(chunk.count))
            guard !overflow else { throw WorkspaceError.unsafeTree(url.lastPathComponent) }
            count = next
            hasher.process(chunk)
        }
        return FileFingerprint(byteCount: count, sha256: hasher.finalize().hexEncodedString)
    }

    private static func requireFreeSpace(
        at directory: URL, bytes: Int64, limits: ArchiveExtractionLimits
    ) throws {
        let (required, overflow) = bytes.addingReportingOverflow(limits.minimumFreeBytes)
        guard !overflow else { throw WorkspaceError.insufficientStorage }
        let volume = nearestExistingParent(of: directory)
        let available = (try? volume.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage) ?? 0
        if available > 0, available < required { throw WorkspaceError.insufficientStorage }
    }

    private static func nearestExistingParent(
        of url: URL, manager: FileManager = .default
    ) -> URL {
        var candidate = url
        while !manager.fileExists(atPath: candidate.path) {
            let parent = candidate.deletingLastPathComponent()
            if parent == candidate { return url.deletingLastPathComponent() }
            candidate = parent
        }
        return candidate
    }

    private static func check(_ control: ArchiveExtractionControl?) throws {
        try control?.waitUntilResumed()
        try Task.checkCancellation()
    }

    private static func scanTree(
        at root: URL,
        limits: ArchiveExtractionLimits,
        control: ArchiveExtractionControl? = nil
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
            try check(control)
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
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            let permissions = (attributes?[.posixPermissions] as? NSNumber)?.intValue ?? 0
            result.append(TreeFile(
                relativePath: relative, url: url,
                isDirectory: isDirectory, size: size,
                hasExecutablePermission: !isDirectory && (permissions & 0o111) != 0))
            guard Int64(result.count) <= limits.maximumEntryCount else {
                throw WorkspaceError.unsafeTree("entry count limit")
            }
        }
        guard filePaths.isDisjoint(with: ancestorPaths) else {
            throw WorkspaceError.unsafeTree("file/directory path conflict")
        }
        return result.sorted { $0.relativePath < $1.relativePath }
    }

    private static func validatePackageTree(
        _ files: [TreeFile], control: ArchiveExtractionControl? = nil
    ) throws {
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
            try check(control)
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
                        && Double(number.intValue) == number.doubleValue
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
