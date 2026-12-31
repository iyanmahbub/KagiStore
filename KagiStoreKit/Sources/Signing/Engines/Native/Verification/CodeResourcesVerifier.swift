//
//  CodeResourcesVerifier.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CoreFoundation
import CryptoKit
import Foundation

/// Independently checks CodeResources manifests against the ZIP members in
/// the staged IPA. It does not call `CodeResourcesBuilder`: it parses each
/// manifest, derives the expected resource set from archive metadata, and
/// recomputes SHA-1/SHA-256 from CRC-checked member bytes.
enum CodeResourcesVerifier {
    struct Limits: Sendable {
        let maximumBundles: Int
        let maximumResources: Int
        let maximumManifestBytes: Int64
        let maximumResourceBytes: Int64
        let maximumTotalResourceBytes: Int64

        static let standard = Limits(
            maximumBundles: 10_000,
            maximumResources: 250_000,
            maximumManifestBytes: 16 * 1_024 * 1_024,
            maximumResourceBytes: 512 * 1_024 * 1_024,
            maximumTotalResourceBytes: 2 * 1_024 * 1_024 * 1_024)
    }

    enum VerificationError: LocalizedError, Equatable {
        case malformedArchivePath(String)
        case duplicateArchivePath(String)
        case unsupportedArchiveNode(String)
        case missingBundleMetadata(String)
        case malformedBundleMetadata(String)
        case missingManifest(String)
        case malformedManifest(String)
        case resourceSetMismatch(String)
        case resourceHashMismatch(String)
        case invalidSymlink(String)
        case resourceLimitExceeded(String)

        var errorDescription: String? {
            switch self {
            case .malformedArchivePath(let path): "Unsafe or malformed resource path: \(path)"
            case .duplicateArchivePath(let path): "Duplicate archive path makes resource sealing ambiguous: \(path)"
            case .unsupportedArchiveNode(let path): "Unsupported special file in signed bundle: \(path)"
            case .missingBundleMetadata(let path): "Code bundle metadata is missing: \(path)"
            case .malformedBundleMetadata(let path): "Code bundle metadata is malformed: \(path)"
            case .missingManifest(let path): "CodeResources is missing for code bundle: \(path)"
            case .malformedManifest(let path): "CodeResources is malformed or uses unsupported rules: \(path)"
            case .resourceSetMismatch(let path): "CodeResources does not exactly cover the staged bundle: \(path)"
            case .resourceHashMismatch(let path): "A sealed resource does not match its recorded digest: \(path)"
            case .invalidSymlink(let path): "CodeResources contains an invalid or escaping symbolic link: \(path)"
            case .resourceLimitExceeded(let reason): "CodeResources verification exceeded its safe limit: \(reason)"
            }
        }
    }

    private struct Digests {
        let sha1: Data
        let sha256: Data
    }

    private enum NodeKind: Equatable {
        case regular
        case directory
        case symlink
    }

    static func verify(
        archive: any SignatureArchiveAccess,
        limits: Limits = .standard,
        cancellationCheck: () throws -> Void = {}
    ) throws {
        let entries = archive.signatureEntries
        guard entries.count <= limits.maximumResources else {
            throw VerificationError.resourceLimitExceeded("archive entry count")
        }

        var byName: [String: SignatureArchiveEntry] = [:]
        var canonicalPaths = Set<String>()
        byName.reserveCapacity(entries.count)
        for entry in entries {
            try cancellationCheck()
            let normalizedName =
                entry.isDirectory && entry.name.hasSuffix("/")
                ? String(entry.name.dropLast()) : entry.name
            guard ArchivePathGuard.isSafe(normalizedName), isXMLSafe(normalizedName) else {
                throw VerificationError.malformedArchivePath(entry.name)
            }
            let canonical = normalizedName.precomposedStringWithCanonicalMapping.lowercased()
            guard canonicalPaths.insert(canonical).inserted,
                byName.updateValue(entry, forKey: normalizedName) == nil
            else { throw VerificationError.duplicateArchivePath(entry.name) }
            _ = try nodeKind(entry)
        }

        let bundlePaths = codeBundlePaths(from: entries)
        guard bundlePaths.count <= limits.maximumBundles else {
            throw VerificationError.resourceLimitExceeded("code bundle count")
        }
        var totalBytesRead: Int64 = 0
        var digestCache: [String: Digests] = [:]
        for bundlePath in bundlePaths.sorted() {
            try cancellationCheck()
            try verifyBundle(
                bundlePath,
                archive: archive,
                entries: entries,
                byName: byName,
                limits: limits,
                totalBytesRead: &totalBytesRead,
                digestCache: &digestCache,
                cancellationCheck: cancellationCheck)
        }
    }

    private static func verifyBundle(
        _ bundlePath: String,
        archive: any SignatureArchiveAccess,
        entries: [SignatureArchiveEntry],
        byName: [String: SignatureArchiveEntry],
        limits: Limits,
        totalBytesRead: inout Int64,
        digestCache: inout [String: Digests],
        cancellationCheck: () throws -> Void
    ) throws {
        let prefix = bundlePath + "/"
        guard ArchivePathGuard.isSafe(bundlePath) else {
            throw VerificationError.malformedArchivePath(bundlePath)
        }
        let infoPath = prefix + "Info.plist"
        guard let infoEntry = byName[infoPath],
            try nodeKind(infoEntry) != .directory,
            let resolvedInfoPath = try resolveArchivePath(
                infoPath, bundlePath: bundlePath, archive: archive, byName: byName,
                cancellationCheck: cancellationCheck),
            let resolvedInfo = byName[resolvedInfoPath],
            try nodeKind(resolvedInfo) == .regular,
            resolvedInfo.uncompressedSize <= 8 * 1_024 * 1_024
        else { throw VerificationError.missingBundleMetadata(infoPath) }
        let infoData = try archive.signatureRead(
            named: resolvedInfoPath, maximumBytes: 8 * 1_024 * 1_024,
            cancellationCheck: cancellationCheck)
        guard
            let info = try PropertyListSerialization.propertyList(
                from: infoData, options: [], format: nil) as? [String: Any]
        else { throw VerificationError.malformedBundleMetadata(infoPath) }
        let executable = info["CFBundleExecutable"] as? String
        var mainExecutablePaths = Set<String>()
        if requiresExecutable(bundlePath) {
            guard let executable, isSafeExecutableName(executable),
                let executableEntry = byName[prefix + executable],
                try nodeKind(executableEntry) != .directory,
                let resolvedExecutable = try resolveArchivePath(
                    prefix + executable, bundlePath: bundlePath,
                    archive: archive, byName: byName,
                    cancellationCheck: cancellationCheck),
                let resolvedExecutableEntry = byName[resolvedExecutable],
                try nodeKind(resolvedExecutableEntry) == .regular
            else { throw VerificationError.malformedBundleMetadata(infoPath) }
            mainExecutablePaths.insert(executable)
            mainExecutablePaths.insert(
                String(resolvedExecutable.dropFirst(prefix.count)))
        }

        let manifestPath = prefix + "_CodeSignature/CodeResources"
        guard let manifestEntry = byName[manifestPath],
            try nodeKind(manifestEntry) == .regular,
            manifestEntry.uncompressedSize <= limits.maximumManifestBytes
        else { throw VerificationError.missingManifest(manifestPath) }
        let manifestData = try archive.signatureRead(
            named: manifestPath, maximumBytes: limits.maximumManifestBytes,
            cancellationCheck: cancellationCheck)
        guard
            let manifest = try PropertyListSerialization.propertyList(
                from: manifestData, options: [], format: nil) as? [String: Any],
            Set(manifest.keys) == ["files", "files2", "rules", "rules2"],
            let files = manifest["files"] as? [String: Any],
            let files2 = manifest["files2"] as? [String: Any],
            let rules = manifest["rules"] as? [String: Any],
            let rules2 = manifest["rules2"] as? [String: Any],
            rulesMatchSupportedFormat(rules, rules2: rules2)
        else { throw VerificationError.malformedManifest(manifestPath) }

        var scopedEntries: [String: SignatureArchiveEntry] = [:]
        for entry in entries {
            let normalizedEntryName =
                entry.isDirectory && entry.name.hasSuffix("/")
                ? String(entry.name.dropLast()) : entry.name
            guard normalizedEntryName.hasPrefix(prefix) else { continue }
            let relative = String(normalizedEntryName.dropFirst(prefix.count))
            let normalizedRelative =
                entry.isDirectory && relative.hasSuffix("/")
                ? String(relative.dropLast()) : relative
            guard ArchivePathGuard.isSafe(normalizedRelative), isXMLSafe(normalizedRelative) else {
                throw VerificationError.malformedArchivePath(entry.name)
            }
            guard scopedEntries.updateValue(entry, forKey: normalizedRelative) == nil else {
                throw VerificationError.duplicateArchivePath(entry.name)
            }
            try validateAncestors(
                normalizedRelative,
                bundlePath: bundlePath,
                byName: byName)
        }

        var expectedFiles = Set<String>()
        var expectedFiles2 = Set<String>()
        var resourceEntries: [String: (entry: SignatureArchiveEntry, kind: NodeKind)] = [:]
        for (relative, entry) in scopedEntries {
            try cancellationCheck()
            let kind = try nodeKind(entry)
            if kind == .directory { continue }
            if shouldOmit(relative, mainExecutablePaths: mainExecutablePaths) { continue }
            resourceEntries[relative] = (entry, kind)
            switch kind {
            case .regular:
                expectedFiles.insert(relative)
                if relative != "Info.plist", relative != "PkgInfo" {
                    expectedFiles2.insert(relative)
                }
            case .symlink:
                expectedFiles2.insert(relative)
            case .directory:
                break
            }
        }
        guard Set(files.keys) == expectedFiles,
            Set(files2.keys) == expectedFiles2,
            (Set(files.keys).union(files2.keys)).allSatisfy({
                ArchivePathGuard.isSafe($0) && isXMLSafe($0)
            })
        else { throw VerificationError.resourceSetMismatch(bundlePath) }

        for relative in expectedFiles.sorted() {
            try cancellationCheck()
            guard let entry = resourceEntries[relative]?.entry else {
                throw VerificationError.resourceSetMismatch(bundlePath + "/" + relative)
            }
            let digests = try digests(
                entry: entry,
                archive: archive,
                limits: limits,
                totalBytesRead: &totalBytesRead,
                digestCache: &digestCache,
                cancellationCheck: cancellationCheck)
            let recorded = files[relative]
            let optional = isOptionalLocalization(relative)
            guard
                digestRecordMatches(
                    recorded,
                    digest: digests.sha1,
                    optional: optional,
                    allowPlainData: !optional)
            else {
                throw VerificationError.resourceHashMismatch(bundlePath + "/" + relative)
            }
        }

        for relative in expectedFiles2.sorted() {
            try cancellationCheck()
            guard let resource = resourceEntries[relative],
                let recorded = files2[relative] as? [String: Any]
            else { throw VerificationError.resourceHashMismatch(bundlePath + "/" + relative) }
            if resource.kind == .symlink {
                guard resource.entry.uncompressedSize >= 0,
                    resource.entry.uncompressedSize <= 16 * 1_024,
                    resource.entry.uncompressedSize <= limits.maximumTotalResourceBytes - totalBytesRead,
                    Set(recorded.keys) == ["symlink"],
                    let target = recorded["symlink"] as? String,
                    isXMLSafe(target)
                else {
                    throw VerificationError.invalidSymlink(bundlePath + "/" + relative)
                }
                let actualTarget = try archive.signatureSymlinkTarget(
                    named: resource.entry.name,
                    maximumBytes: 16 * 1_024,
                    cancellationCheck: cancellationCheck)
                guard actualTarget == target,
                    try safeArchiveSymlinkTarget(
                        target, linkPath: relative, bundlePath: bundlePath,
                        archive: archive, entries: scopedEntries, byName: byName,
                        cancellationCheck: cancellationCheck)
                else {
                    throw VerificationError.invalidSymlink(bundlePath + "/" + relative)
                }
                totalBytesRead += resource.entry.uncompressedSize
                continue
            }
            let digests = try digests(
                entry: resource.entry,
                archive: archive,
                limits: limits,
                totalBytesRead: &totalBytesRead,
                digestCache: &digestCache,
                cancellationCheck: cancellationCheck)
            guard
                digestRecordMatches(
                    recorded,
                    digest: digests.sha1,
                    optional: isOptionalLocalization(relative),
                    allowPlainData: false,
                    allowSecondDigest: true),
                let secondDigest = recorded["hash2"] as? Data,
                secondDigest.count == 32,
                secondDigest == digests.sha256
            else {
                throw VerificationError.resourceHashMismatch(bundlePath + "/" + relative)
            }
        }
    }

    private static func digests(
        entry: SignatureArchiveEntry,
        archive: any SignatureArchiveAccess,
        limits: Limits,
        totalBytesRead: inout Int64,
        digestCache: inout [String: Digests],
        cancellationCheck: () throws -> Void
    ) throws -> Digests {
        if let cached = digestCache[entry.name] { return cached }
        guard entry.uncompressedSize >= 0,
            entry.uncompressedSize <= limits.maximumResourceBytes,
            entry.uncompressedSize <= limits.maximumTotalResourceBytes - totalBytesRead
        else { throw VerificationError.resourceLimitExceeded("resource byte budget") }
        let bytes = try archive.signatureRead(
            named: entry.name, maximumBytes: limits.maximumResourceBytes,
            cancellationCheck: cancellationCheck)
        guard Int64(bytes.count) == entry.uncompressedSize else {
            throw VerificationError.resourceHashMismatch(entry.name)
        }
        let digest = Digests(
            sha1: Data(Insecure.SHA1.hash(data: bytes)),
            sha256: Data(SHA256.hash(bytes)))
        totalBytesRead += Int64(bytes.count)
        digestCache[entry.name] = digest
        return digest
    }

    /// Compares one seal record against the digests read from the archive.
    ///
    /// A `files2` record carries both `hash` (SHA-1) and `hash2` (SHA-256),
    /// so the accepted key set depends on which seal the record came from.
    /// Requiring `["hash"]` alone rejected every `files2` record the builder
    /// writes, which reported a hash mismatch for resources that matched.
    private static func digestRecordMatches(
        _ record: Any?,
        digest: Data,
        optional: Bool,
        allowPlainData: Bool,
        allowSecondDigest: Bool = false
    ) -> Bool {
        guard digest.count == 20 else { return false }
        if allowPlainData, !optional, let data = record as? Data {
            return data == digest
        }
        guard let fields = record as? [String: Any],
            fields["hash"] as? Data == digest
        else { return false }
        var expected: Set<String> = ["hash"]
        if allowSecondDigest { expected.insert("hash2") }
        if optional {
            return Set(fields.keys) == expected.union(["optional"])
                && boolValue(fields["optional"]) == true
        }
        return Set(fields.keys) == expected
    }

    private static func resolveArchivePath(
        _ initialPath: String,
        bundlePath: String,
        archive: any SignatureArchiveAccess,
        byName: [String: SignatureArchiveEntry],
        cancellationCheck: () throws -> Void
    ) throws -> String? {
        guard ArchivePathGuard.isSafe(initialPath),
            initialPath.hasPrefix(bundlePath + "/")
        else { return nil }
        var pending = String(initialPath.dropFirst(bundlePath.count + 1))
            .split(separator: "/").map(String.init)
        var resolved: [String] = []
        var visited = Set<String>()
        var linkCount = 0
        while !pending.isEmpty {
            let component = pending.removeFirst()
            if component == "." { continue }
            if component == ".." {
                guard !resolved.isEmpty else { return nil }
                resolved.removeLast()
                continue
            }
            guard !component.isEmpty else { return nil }
            resolved.append(component)
            let candidate = bundlePath + "/" + resolved.joined(separator: "/")
            guard let entry = byName[candidate], try nodeKind(entry) == .symlink else {
                continue
            }
            linkCount += 1
            guard linkCount <= 32, visited.insert(candidate).inserted else { return nil }
            let target = try archive.signatureSymlinkTarget(
                named: entry.name, maximumBytes: 16 * 1_024,
                cancellationCheck: cancellationCheck)
            guard !target.isEmpty, !target.hasPrefix("/"), !target.hasPrefix("~"),
                !target.contains("\\"), !target.contains("//"),
                !target.unicodeScalars.contains(where: {
                    CharacterSet.controlCharacters.contains($0)
                })
            else { return nil }
            resolved.removeLast()
            pending =
                target.split(separator: "/", omittingEmptySubsequences: false)
                .map(String.init) + pending
        }
        let result = bundlePath + "/" + resolved.joined(separator: "/")
        guard ArchivePathGuard.isSafe(result) else { return nil }
        if let finalEntry = byName[result] {
            guard try nodeKind(finalEntry) != .symlink else { return nil }
            return result
        }
        return byName.keys.contains(where: { $0.hasPrefix(result + "/") }) ? result : nil
    }

    private static func codeBundlePaths(from entries: [SignatureArchiveEntry]) -> Set<String> {
        var result = Set<String>()
        for entry in entries {
            let components = normalizedEntryName(entry).split(separator: "/").map(String.init)
            guard components.count > 1 else { continue }
            for index in components.indices
            where
                CodeResourcesBuilder
                .isCodeBundleDirectory(components[index])
            {
                result.insert(components.prefix(index + 1).joined(separator: "/"))
            }
        }
        return result
    }

    private static func normalizedEntryName(_ entry: SignatureArchiveEntry) -> String {
        entry.isDirectory && entry.name.hasSuffix("/")
            ? String(entry.name.dropLast()) : entry.name
    }

    private static func requiresExecutable(_ bundlePath: String) -> Bool {
        guard let name = bundlePath.split(separator: "/").last.map(String.init) else { return false }
        return [".app", ".appex", ".framework", ".xctest", ".xpc"].contains {
            name.hasSuffix($0)
        }
    }

    private static func isSafeExecutableName(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && !name.contains("\\")
            && name != "." && name != ".."
            && ArchivePathGuard.isSafe(name) && isXMLSafe(name)
    }

    private static func shouldOmit(_ path: String, mainExecutablePaths: Set<String>) -> Bool {
        path.hasPrefix("_CodeSignature/")
            || mainExecutablePaths.contains(path)
            || path.split(separator: "/").last == ".DS_Store"
            || (path.contains(".lproj/")
                && path.split(separator: "/").last == "locversion.plist")
    }

    private static func isOptionalLocalization(_ path: String) -> Bool {
        path.contains(".lproj/") && !path.hasPrefix("Base.lproj/")
    }

    private static func nodeKind(_ entry: SignatureArchiveEntry) throws -> NodeKind {
        let type = entry.unixMode & 0o170_000
        if entry.isSymbolicLink {
            guard type == 0 || type == 0o120_000 else {
                throw VerificationError.unsupportedArchiveNode(entry.name)
            }
            return .symlink
        }
        if entry.isDirectory {
            guard type == 0 || type == 0o040_000 else {
                throw VerificationError.unsupportedArchiveNode(entry.name)
            }
            return .directory
        }
        guard type == 0 || type == 0o100_000 else {
            throw VerificationError.unsupportedArchiveNode(entry.name)
        }
        return .regular
    }

    private static func validateAncestors(
        _ relative: String,
        bundlePath: String,
        byName: [String: SignatureArchiveEntry]
    ) throws {
        let components = relative.split(separator: "/").map(String.init)
        guard components.count > 1 else { return }
        for length in 1..<components.count {
            let ancestor = bundlePath + "/" + components.prefix(length).joined(separator: "/")
            guard let entry = byName[ancestor] else { continue }
            guard try nodeKind(entry) == .directory else {
                throw VerificationError.unsupportedArchiveNode(ancestor)
            }
        }
    }

    private static func safeArchiveSymlinkTarget(
        _ target: String,
        linkPath: String,
        bundlePath: String,
        archive: any SignatureArchiveAccess,
        entries: [String: SignatureArchiveEntry],
        byName: [String: SignatureArchiveEntry],
        cancellationCheck: () throws -> Void
    ) throws -> Bool {
        guard !target.isEmpty, !target.hasPrefix("/"), !target.hasPrefix("~"),
            !target.contains("\\"), !target.contains("//"),
            !target.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { return false }
        var components = linkPath.split(separator: "/").dropLast().map(String.init)
        for component in target.split(separator: "/", omittingEmptySubsequences: false).map(String.init) {
            if component.isEmpty { return false }
            if component == "." { continue }
            if component == ".." {
                guard !components.isEmpty else { return false }
                components.removeLast()
            } else {
                components.append(component)
            }
        }
        guard !components.isEmpty else { return false }
        let resolved = components.joined(separator: "/")
        guard ArchivePathGuard.isSafe(resolved),
            let resolvedPath = try resolveArchivePath(
                bundlePath + "/" + resolved,
                bundlePath: bundlePath,
                archive: archive,
                byName: byName,
                cancellationCheck: cancellationCheck)
        else { return false }
        let resolvedRelative = String(resolvedPath.dropFirst(bundlePath.count + 1))
        guard
            entries[resolvedRelative] != nil
                || entries.keys.contains(where: { $0.hasPrefix(resolvedRelative + "/") })
        else { return false }
        return true
    }

    private static func rulesMatchSupportedFormat(
        _ rules: [String: Any],
        rules2: [String: Any]
    ) -> Bool {
        let expectedRules: [String: Any] = [
            "^.*": true,
            "^.*\\.lproj/": ["optional": true, "weight": 1000.0],
            "^.*\\.lproj/locversion.plist$": ["omit": true, "weight": 1100.0],
            "^Base\\.lproj/": ["weight": 1010.0],
            "^version.plist$": true,
        ]
        let expectedRules2: [String: Any] = [
            ".*\\.dSYM($|/)": ["weight": 11.0],
            "^(.*/)?\\.DS_Store$": ["omit": true, "weight": 2000.0],
            "^.*": true,
            "^.*\\.lproj/": ["optional": true, "weight": 1000.0],
            "^.*\\.lproj/locversion.plist$": ["omit": true, "weight": 1100.0],
            "^Base\\.lproj/": ["weight": 1010.0],
            "^Info\\.plist$": ["omit": true, "weight": 20.0],
            "^PkgInfo$": ["omit": true, "weight": 20.0],
            "^embedded\\.provisionprofile$": ["weight": 20.0],
            "^version\\.plist$": ["weight": 20.0],
        ]
        return plistEqual(rules, expectedRules) && plistEqual(rules2, expectedRules2)
    }

    private static func plistEqual(_ lhs: Any, _ rhs: Any) -> Bool {
        if let left = lhs as? [String: Any], let right = rhs as? [String: Any] {
            guard Set(left.keys) == Set(right.keys) else { return false }
            return left.allSatisfy { key, value in
                guard let other = right[key] else { return false }
                return plistEqual(value, other)
            }
        }
        if let left = lhs as? NSNumber, let right = rhs as? NSNumber {
            guard CFGetTypeID(left) == CFGetTypeID(right) else { return false }
            return left == right
        }
        if let left = lhs as? Data, let right = rhs as? Data { return left == right }
        if let left = lhs as? String, let right = rhs as? String { return left == right }
        return false
    }

    private static func boolValue(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
            return nil
        }
        return number.boolValue
    }

    private static func isXMLSafe(_ value: String) -> Bool {
        value.unicodeScalars.allSatisfy { scalar in
            let value = scalar.value
            return value == 0x09 || value == 0x0A || value == 0x0D
                || (0x20...0xD7FF).contains(value)
                || (0xE000...0xFFFD).contains(value)
                || (0x10000...0x10FFFF).contains(value)
        }
    }
}
