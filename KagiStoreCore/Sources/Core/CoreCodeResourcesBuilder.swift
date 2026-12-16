// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation

/// Creates a deterministic CodeResources plist for a bundle with no nested code bundles.
/// Nested code must be signed child-first and represented by its CodeDirectory hash; this builder
/// rejects nested code rather than treating a bundle as an ordinary file.
public struct CoreCodeResourcesBuilder: Sendable {
    public enum BuildError: Error, Equatable, Sendable {
        case invalidBundle
        case unsafeRelativePath(String)
        case symbolicLinkUnsupported(String)
        case nestedCodeRequiresChildFirstSigning(String)
        case unreadableResource(String)
        case invalidPropertyList
    }

    public struct Result: Sendable, Equatable {
        public let propertyListData: Data
        public let sealedPaths: [String]
    }

    private struct ResourceDigest: Sendable {
        let sha1: Data
        let sha256: Data
    }

    public init() {}

    public func write(for bundleURL: URL, mainExecutableRelativePath: String? = nil) throws -> Result {
        let result = try build(for: bundleURL, mainExecutableRelativePath: mainExecutableRelativePath)
        let directory = bundleURL.appendingPathComponent("_CodeSignature", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try result.propertyListData.write(
            to: directory.appendingPathComponent("CodeResources"),
            options: .atomic
        )
        return result
    }

    public func build(for bundleURL: URL, mainExecutableRelativePath: String? = nil) throws -> Result {
        let root = bundleURL.standardizedFileURL.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw BuildError.invalidBundle
        }
        let executablePath = try mainExecutablePath(in: root, override: mainExecutableRelativePath)

        var files: [String: [String: String]] = [:]
        var filePaths: [String] = []
        let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey],
            options: []
        )
        while let url = enumerator?.nextObject() as? URL {
            let enumeratedURL = url.standardizedFileURL
            let values = try enumeratedURL.resourceValues(
                forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey]
            )
            // Normalize parent symlinks for diagnostics while preserving a leaf symlink's
            // in-bundle name; resolving that final component would hide the unsupported link.
            let relativeURL: URL
            if values.isSymbolicLink == true {
                relativeURL = enumeratedURL.deletingLastPathComponent()
                    .resolvingSymlinksInPath()
                    .appendingPathComponent(enumeratedURL.lastPathComponent)
            } else {
                relativeURL = enumeratedURL.resolvingSymlinksInPath()
            }
            let relative = try bundleRelativePath(relativeURL, under: root)
            try validate(relativePath: relative)
            if values.isSymbolicLink == true {
                throw BuildError.symbolicLinkUnsupported(relative)
            }
            if values.isDirectory == true {
                if relative != "_CodeSignature", isNestedCodeBundle(url) {
                    throw BuildError.nestedCodeRequiresChildFirstSigning(relative)
                }
                continue
            }
            guard values.isRegularFile == true else { continue }
            if relative == "Info.plist" || relative == "PkgInfo" || relative == "_CodeSignature/CodeResources" {
                continue
            }
            if relative.hasPrefix("_CodeSignature/") { continue }
            if try isMachO(at: url, relativePath: relative) {
                guard relative == executablePath else {
                    throw BuildError.nestedCodeRequiresChildFirstSigning(relative)
                }
                continue
            }

            let digest = try digestFile(at: url, relativePath: relative)
            files[relative] = [
                "hash": "data:\(digest.sha1.base64EncodedString())",
                "hash2": "data:\(digest.sha256.base64EncodedString())"
            ]
            filePaths.append(relative)
        }

        let rootPlist: [String: Any] = [
            "files": [:] as [String: Any],
            "files2": files,
            "rules": Self.makeRules(),
            "rules2": Self.makeRules()
        ]
        guard PropertyListSerialization.propertyList(rootPlist, isValidFor: .xml) else {
            throw BuildError.invalidPropertyList
        }
        let data = try PropertyListSerialization.data(fromPropertyList: rootPlist, format: .xml, options: 0)
        return Result(propertyListData: data, sealedPaths: filePaths.sorted())
    }

    private func mainExecutablePath(in bundleURL: URL, override: String?) throws -> String? {
        let candidate: String?
        if let override {
            candidate = override
        } else {
            let infoURL = bundleURL.appendingPathComponent("Info.plist")
            guard FileManager.default.fileExists(atPath: infoURL.path) else { return nil }
            do {
                let data = try Data(contentsOf: infoURL)
                let propertyList = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
                candidate = (propertyList as? [String: Any])?["CFBundleExecutable"] as? String
            } catch {
                throw BuildError.invalidBundle
            }
        }
        guard var candidate else { return nil }
        let rootComponent = bundleURL.lastPathComponent
        let rootPrefix = rootComponent + "/"
        if candidate.hasPrefix(rootPrefix) {
            candidate.removeFirst(rootPrefix.count)
        }
        try validate(relativePath: candidate)
        return candidate
    }

    private func bundleRelativePath(_ childURL: URL, under rootURL: URL) throws -> String {
        let rootComponents = rootURL.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        let childComponents = childURL.standardizedFileURL.pathComponents
        guard childComponents.count > rootComponents.count,
              childComponents.starts(with: rootComponents) else {
            throw BuildError.unsafeRelativePath(childURL.path)
        }
        return childComponents.dropFirst(rootComponents.count).joined(separator: "/")
    }

    private func validate(relativePath: String) throws {
        guard !relativePath.isEmpty,
              !relativePath.hasPrefix("/"),
              !relativePath.split(separator: "/").contains(".."),
              !relativePath.contains("\0") else {
            throw BuildError.unsafeRelativePath(relativePath)
        }
    }

    private func isNestedCodeBundle(_ url: URL) -> Bool {
        ["app", "appex", "framework", "xpc", "bundle"].contains(url.pathExtension.lowercased())
    }

    private func isMachO(at url: URL, relativePath: String) throws -> Bool {
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            guard let header = try handle.read(upToCount: 4), header.count == 4 else { return false }
            let magic = Array(header)
            return [
                [0xcf, 0xfa, 0xed, 0xfe], [0xfe, 0xed, 0xfa, 0xcf],
                [0xce, 0xfa, 0xed, 0xfe], [0xfe, 0xed, 0xfa, 0xce],
                [0xca, 0xfe, 0xba, 0xbe], [0xbe, 0xba, 0xfe, 0xca],
                [0xca, 0xfe, 0xba, 0xbf], [0xbf, 0xba, 0xfe, 0xca]
            ].contains(magic)
        } catch {
            throw BuildError.unreadableResource(relativePath)
        }
    }

    private func digestFile(at url: URL, relativePath: String) throws -> ResourceDigest {
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var sha1 = Insecure.SHA1()
            var sha256 = SHA256()
            while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
                sha1.update(data: chunk)
                sha256.update(data: chunk)
            }
            return ResourceDigest(sha1: Data(sha1.finalize()), sha256: Data(sha256.finalize()))
        } catch {
            throw BuildError.unreadableResource(relativePath)
        }
    }

    private static func makeRules() -> [String: Any] {
        [
        "^.*": true,
        "^Info\\.plist$": ["omit": true, "weight": 20],
        "^PkgInfo$": ["omit": true, "weight": 20],
        "^embedded\\.provisionprofile$": ["weight": 20],
        ".*\\.dSYM($|/)": ["weight": 11],
        "^(.*/)?\\.DS_Store$": ["omit": true, "weight": 2000],
        "^.*\\.lproj/": ["optional": true, "weight": 1000],
        "^.*\\.lproj/locversion\\.plist$": ["omit": true, "weight": 1100],
        "^Base\\.lproj/": ["weight": 1010],
        "^version\\.plist$": ["weight": 20]
        ]
    }
}
