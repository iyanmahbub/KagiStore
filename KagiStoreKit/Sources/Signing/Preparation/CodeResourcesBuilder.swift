//
//  CodeResourcesBuilder.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation

/// Produces a deterministic `_CodeSignature/CodeResources` plist for a
/// code bundle. Resource bytes are streamed through bounded SHA-1/SHA-256
/// hashers; paths, symlinks, and special files are checked before a record
/// is emitted. The enclosing executable is deliberately excluded because
/// its CodeDirectory hashes it directly.
enum CodeResourcesBuilder {
    struct Limits: Sendable {
        let maximumEntries: Int
        let maximumFileBytes: Int64
        let maximumTotalBytes: Int64
        let maximumManifestBytes: Int = 16 * 1_024 * 1_024

        static let standard = Limits(
            maximumEntries: 250_000,
            maximumFileBytes: 512 * 1_024 * 1_024,
            maximumTotalBytes: 2 * 1_024 * 1_024 * 1_024)
    }

    enum BuildError: Error, Equatable {
        case unreadableBundle(URL)
        case unreadableFile(URL)
        case unsafeResourcePath(String)
        case invalidSymlink(URL)
        case unsupportedFileType(URL)
        case resourceLimitExceeded(String)
    }

    private indirect enum PlistValue {
        case dictionary([String: PlistValue])
        case data(Data)
        case string(String)
        case bool(Bool)
        case real(String)
    }

    /// Code bundle suffixes that carry their own resource seal.
    static func isCodeBundleDirectory(_ name: String) -> Bool {
        name.hasSuffix(".app") || name.hasSuffix(".appex")
            || name.hasSuffix(".framework") || name.hasSuffix(".xctest")
            || name.hasSuffix(".bundle") || name.hasSuffix(".xpc")
    }

    /// Produces the standard `files`, `files2`, `rules`, and `rules2` maps.
    /// The walk is deterministic, safe-path constrained, cancellation-aware,
    /// and bounded by both file count and total bytes read.
    static func build(
        bundleDirectory: URL,
        mainExecutableName: String?,
        limits: Limits = .standard,
        cancellationCheck: () throws -> Void = {}
    ) throws -> Data {
        guard limits.maximumEntries > 0,
            limits.maximumFileBytes >= 0,
            limits.maximumTotalBytes >= 0,
            limits.maximumManifestBytes > 0
        else { throw BuildError.resourceLimitExceeded("invalid configured limits") }

        let manager = FileManager.default
        let bundleURL = bundleDirectory.standardizedFileURL
        let rootPaths = acceptedRootPaths(bundleURL)
        var mainExecutablePaths = Set<String>()
        if let mainExecutableName {
            guard !mainExecutableName.contains("/"),
                !mainExecutableName.contains("\\"),
                ArchivePathGuard.isSafe(mainExecutableName),
                isXMLSafe(mainExecutableName)
            else { throw BuildError.unsafeResourcePath(mainExecutableName) }
            mainExecutablePaths.insert(mainExecutableName)
            let executableURL = bundleURL.appendingPathComponent(mainExecutableName)
                .resolvingSymlinksInPath().standardizedFileURL
            let executableRelative = containedRelativePath(
                executableURL.path, rootPaths: rootPaths)
            if let executableRelative {
                mainExecutablePaths.insert(executableRelative)
            }
        }
        let rootValues: URLResourceValues
        do {
            rootValues = try bundleURL.resourceValues(
                forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        } catch {
            throw BuildError.unreadableBundle(bundleDirectory)
        }
        guard rootValues.isDirectory == true, rootValues.isSymbolicLink != true else {
            throw BuildError.unreadableBundle(bundleDirectory)
        }
        guard
            let enumerator = manager.enumerator(
                at: bundleURL,
                includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey],
                options: [])
        else { throw BuildError.unreadableBundle(bundleDirectory) }

        var entries: [(path: String, url: URL)] = []
        var seenPaths = Set<String>()
        var canonicalPaths = Set<String>()
        for case let url as URL in enumerator {
            try cancellationCheck()
            let path = url.standardizedFileURL.path
            guard let relative = containedRelativePath(path, rootPaths: rootPaths) else {
                throw BuildError.unsafeResourcePath(url.path)
            }
            let canonical = relative.precomposedStringWithCanonicalMapping.lowercased()
            guard ArchivePathGuard.isSafe(relative), isXMLSafe(relative),
                seenPaths.insert(relative).inserted,
                canonicalPaths.insert(canonical).inserted
            else { throw BuildError.unsafeResourcePath(relative) }
            entries.append((relative, url))
        }
        entries.sort { $0.path < $1.path }

        var files: [String: PlistValue] = [:]
        var files2: [String: PlistValue] = [:]
        var totalBytes: Int64 = 0
        var resourceCount = 0
        for entry in entries {
            try cancellationCheck()
            let values: URLResourceValues
            do {
                values = try entry.url.resourceValues(
                    forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
            } catch {
                throw BuildError.unreadableFile(entry.url)
            }

            if values.isSymbolicLink == true {
                guard let target = try? manager.destinationOfSymbolicLink(atPath: entry.url.path),
                    target.utf8.count <= 16 * 1_024,
                    isXMLSafe(target),
                    try safeSymlinkTarget(target, linkPath: entry.path, bundleRoot: bundleURL)
                else { throw BuildError.invalidSymlink(entry.url) }
                if shouldOmit(entry.path, mainExecutablePaths: mainExecutablePaths) { continue }
                resourceCount += 1
                guard resourceCount <= limits.maximumEntries else {
                    throw BuildError.resourceLimitExceeded("resource entry count")
                }
                files2[entry.path] = .dictionary(["symlink": .string(target)])
                continue
            }
            if values.isDirectory == true { continue }
            guard values.isRegularFile == true else {
                throw BuildError.unsupportedFileType(entry.url)
            }
            if shouldOmit(entry.path, mainExecutablePaths: mainExecutablePaths) { continue }
            resourceCount += 1
            guard resourceCount <= limits.maximumEntries else {
                throw BuildError.resourceLimitExceeded("resource entry count")
            }

            let hashes = try hashFile(
                at: entry.url,
                maximumFileBytes: limits.maximumFileBytes,
                maximumRemainingBytes: limits.maximumTotalBytes - totalBytes,
                cancellationCheck: cancellationCheck)
            totalBytes += hashes.size
            let optional = isOptionalLocalization(entry.path)
            if optional {
                files[entry.path] = .dictionary([
                    "hash": .data(hashes.sha1), "optional": .bool(true),
                ])
            } else {
                files[entry.path] = .data(hashes.sha1)
            }
            if entry.path == "Info.plist" || entry.path == "PkgInfo" { continue }
            var record: [String: PlistValue] = [
                "hash": .data(hashes.sha1), "hash2": .data(hashes.sha256),
            ]
            if optional { record["optional"] = .bool(true) }
            files2[entry.path] = .dictionary(record)
        }

        let manifest = serialize(
            .dictionary([
                "files": .dictionary(files),
                "files2": .dictionary(files2),
                "rules": rules,
                "rules2": rules2,
            ]))
        guard manifest.count <= limits.maximumManifestBytes else {
            throw BuildError.resourceLimitExceeded("CodeResources manifest bytes")
        }
        return manifest
    }

    private static func hashFile(
        at url: URL,
        maximumFileBytes: Int64,
        maximumRemainingBytes: Int64,
        cancellationCheck: () throws -> Void
    ) throws -> (sha1: Data, sha256: Data, size: Int64) {
        let input: FileHandle
        do { input = try FileHandle(forReadingFrom: url) } catch {
            throw BuildError.unreadableFile(url)
        }
        defer { try? input.close() }

        var sha1 = Insecure.SHA1()
        var sha256 = SHA256()
        var size: Int64 = 0
        while true {
            try cancellationCheck()
            let chunk: Data
            do { chunk = try input.read(upToCount: 64 * 1_024) ?? Data() } catch {
                throw BuildError.unreadableFile(url)
            }
            if chunk.isEmpty { break }
            let (nextSize, overflow) = size.addingReportingOverflow(Int64(chunk.count))
            guard !overflow, nextSize <= maximumFileBytes,
                nextSize <= maximumRemainingBytes
            else { throw BuildError.resourceLimitExceeded("resource bytes") }
            size = nextSize
            sha1.update(data: chunk)
            sha256.process(chunk)
        }
        return (Data(sha1.finalize()), Data(sha256.finalize()), size)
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

    /// Validates a relative symlink lexically and after filesystem resolution.
    /// `..` is permitted only while the resolved path remains under the bundle.
    /// Every absolute spelling of one bundle directory.
    ///
    /// macOS resolves a temporary directory under `/var` to `/private/var`
    /// whenever a symlink is involved, and `FileManager`'s enumerator can hand
    /// back the resolved spelling. Both spellings name the same directory, so
    /// the containment checks below accept either one and reject a path that
    /// matches neither.
    private static func acceptedRootPaths(_ bundleURL: URL) -> [String] {
        var paths = [bundleURL.standardizedFileURL.path]
        let resolved = bundleURL.resolvingSymlinksInPath().standardizedFileURL.path
        if resolved != paths[0] { paths.append(resolved) }
        return paths
    }

    /// The path of `path` relative to one of `rootPaths`, or nil when it is
    /// outside all of them, or is the root itself.
    private static func containedRelativePath(_ path: String, rootPaths: [String]) -> String? {
        for root in rootPaths where path.hasPrefix(root + "/") {
            return String(path.dropFirst(root.count + 1))
        }
        return nil
    }

    private static func safeSymlinkTarget(
        _ target: String,
        linkPath: String,
        bundleRoot: URL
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
        let resolved = components.reduce(bundleRoot) {
            $0.appendingPathComponent($1, isDirectory: false)
        }.standardizedFileURL
        let rootPaths = acceptedRootPaths(bundleRoot)
        guard containedRelativePath(resolved.path, rootPaths: rootPaths) != nil else {
            return false
        }
        let actual = resolved.resolvingSymlinksInPath().standardizedFileURL.path
        guard containedRelativePath(actual, rootPaths: rootPaths) != nil else { return false }
        return FileManager.default.fileExists(atPath: resolved.path)
    }

    private static var rules: PlistValue {
        .dictionary([
            "^.*": .bool(true),
            "^.*\\.lproj/": .dictionary(["optional": .bool(true), "weight": .real("1000.0")]),
            "^.*\\.lproj/locversion.plist$": .dictionary(["omit": .bool(true), "weight": .real("1100.0")]),
            "^Base\\.lproj/": .dictionary(["weight": .real("1010.0")]),
            "^version.plist$": .bool(true),
        ])
    }

    private static var rules2: PlistValue {
        .dictionary([
            ".*\\.dSYM($|/)": .dictionary(["weight": .real("11.0")]),
            "^(.*/)?\\.DS_Store$": .dictionary(["omit": .bool(true), "weight": .real("2000.0")]),
            "^.*": .bool(true),
            "^.*\\.lproj/": .dictionary(["optional": .bool(true), "weight": .real("1000.0")]),
            "^.*\\.lproj/locversion.plist$": .dictionary(["omit": .bool(true), "weight": .real("1100.0")]),
            "^Base\\.lproj/": .dictionary(["weight": .real("1010.0")]),
            "^Info\\.plist$": .dictionary(["omit": .bool(true), "weight": .real("20.0")]),
            "^PkgInfo$": .dictionary(["omit": .bool(true), "weight": .real("20.0")]),
            "^embedded\\.provisionprofile$": .dictionary(["weight": .real("20.0")]),
            "^version\\.plist$": .dictionary(["weight": .real("20.0")]),
        ])
    }

    private static func serialize(_ value: PlistValue) -> Data {
        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        xml += "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n"
        xml += "<plist version=\"1.0\">\n"
        appendXML(value, to: &xml)
        xml += "\n</plist>\n"
        return Data(xml.utf8)
    }

    private static func appendXML(_ value: PlistValue, to output: inout String) {
        switch value {
        case .dictionary(let dictionary):
            output += "<dict>"
            for key in dictionary.keys.sorted() {
                output += "<key>\(escapeXML(key))</key>"
                if let value = dictionary[key] { appendXML(value, to: &output) }
            }
            output += "</dict>"
        case .data(let data): output += "<data>\(data.base64EncodedString())</data>"
        case .string(let string): output += "<string>\(escapeXML(string))</string>"
        case .bool(let value): output += value ? "<true/>" : "<false/>"
        case .real(let value): output += "<real>\(value)</real>"
        }
    }

    private static func escapeXML(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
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
