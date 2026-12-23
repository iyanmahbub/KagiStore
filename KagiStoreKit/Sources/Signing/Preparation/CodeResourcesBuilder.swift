//
//  CodeResourcesBuilder.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation

/// Builds the `_CodeSignature/CodeResources` resource seal for a code
/// bundle.
///
/// The seal records every file in the bundle — SHA-1 in `files`, SHA-1
/// plus SHA-256 in `files2` — together with the standard rule sets the
/// platform's validator applies when it re-checks the bundle after
/// install. `_CodeSignature/`, the bundle's own executable, `.DS_Store`,
/// and localized `locversion.plist` are excluded; localization folders
/// other than `Base.lproj` are marked optional; symlinks record their
/// target instead of a hash.
enum CodeResourcesBuilder {
    enum BuildError: Error, Equatable {
        case unreadableBundle(URL)
        case unreadableFile(URL)
    }

    /// Code bundle suffixes that carry their own seal.
    static func isCodeBundleDirectory(_ name: String) -> Bool {
        name.hasSuffix(".app") || name.hasSuffix(".appex")
            || name.hasSuffix(".framework") || name.hasSuffix(".xctest")
            || name.hasSuffix(".bundle") || name.hasSuffix(".xpc")
    }

    /// Produces the CodeResources plist for the bundle at
    /// `bundleDirectory`, excluding `mainExecutableName` (the executable
    /// hashes itself through the code directory, not the seal).
    static func build(
        bundleDirectory: URL,
        mainExecutableName: String?
    ) throws -> Data {
        let manager = FileManager.default
        let rootPath = bundleDirectory.standardizedFileURL.path
        guard
            let enumerator = manager.enumerator(
                at: bundleDirectory,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                options: [])
        else {
            throw BuildError.unreadableBundle(bundleDirectory)
        }

        var entries: [(path: String, url: URL)] = []
        for case let url as URL in enumerator {
            let path = url.standardizedFileURL.path
            guard path.hasPrefix(rootPath + "/") else { continue }
            let relative = String(path.dropFirst(rootPath.count + 1))
            if relative.hasPrefix("_CodeSignature/") { continue }
            if let mainExecutableName, relative == mainExecutableName { continue }
            let name = url.lastPathComponent
            if name == ".DS_Store" { continue }
            if relative.contains(".lproj/"), name == "locversion.plist" { continue }
            entries.append((relative, url))
        }
        entries.sort { $0.path < $1.path }

        var files: [String: Any] = [:]
        var files2: [String: Any] = [:]
        for entry in entries {
            let values: URLResourceValues
            do {
                values = try entry.url.resourceValues(
                    forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            } catch {
                throw BuildError.unreadableFile(entry.url)
            }
            if values.isSymbolicLink == true {
                guard
                    let target = try? manager.destinationOfSymbolicLink(
                        atPath: entry.url.path)
                else {
                    throw BuildError.unreadableFile(entry.url)
                }
                files2[entry.path] = ["symlink": target]
                continue
            }
            guard values.isRegularFile == true else { continue }
            guard let data = try? Data(contentsOf: entry.url) else {
                throw BuildError.unreadableFile(entry.url)
            }
            let sha1 = Data(Insecure.SHA1.hash(data: data))
            let optional =
                entry.path.contains(".lproj/")
                && !entry.path.hasPrefix("Base.lproj/")
            if optional {
                files[entry.path] = ["hash": sha1, "optional": true]
            } else {
                files[entry.path] = sha1
            }
            if entry.path == "Info.plist" || entry.path == "PkgInfo" {
                continue
            }
            let sha256 = SHA256.hash(data)
            if optional {
                files2[entry.path] = [
                    "hash": sha1, "hash2": sha256,
                    "optional": true,
                ]
            } else {
                files2[entry.path] = ["hash": sha1, "hash2": sha256]
            }
        }

        let rules: [String: Any] = [
            "^.*": true,
            "^.*\\.lproj/": ["optional": true, "weight": 1000.0],
            "^.*\\.lproj/locversion.plist$": ["omit": true, "weight": 1100.0],
            "^Base\\.lproj/": ["weight": 1010.0],
            "^version.plist$": true,
        ]
        let rules2: [String: Any] = [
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
        let root: [String: Any] = [
            "files": files,
            "files2": files2,
            "rules": rules,
            "rules2": rules2,
        ]
        return try PropertyListSerialization.data(
            fromPropertyList: root,
            format: .xml, options: 0)
    }
}
