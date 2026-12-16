// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreArchives

/// Verifies the signed bundle's CodeResources SHA-256 entries and Mach-O CodeDirectory page hashes.
public enum CoreSigningIntegrityVerifier {
    public enum VerificationError: Error, Equatable {
        case missingSignedBundle
        case missingCodeResources(String)
        case invalidCodeResources(String)
        case resourceHashMismatch(String)
        case missingCodeDirectory(String)
        case invalidCodeDirectory(String)
        case codeDirectoryHashMismatch(String)
    }

    /// Checks that the executable's embedded XML or DER entitlements are exactly the profile-derived values.
    /// This is a structural/content check; it does not authenticate the CMS signer or Apple trust chain.
    public static func verifyEmbeddedEntitlements(
        at executableURL: URL,
        profileData: Data,
        bundleIdentifier: String,
        customEntitlementsXML: String? = nil,
        selectedAppGroups: [String]? = nil
    ) throws {
        let expected = try SigningEntitlements.encodedPair(
            profileData: profileData,
            customEntitlementsXML: customEntitlementsXML,
            bundleIdentifier: bundleIdentifier,
            selectedAppGroups: selectedAppGroups
        )
        let executable = try Data(contentsOf: executableURL, options: [.mappedIfSafe])
        let slices = try MachOSignatureSlices.slices(in: executable)
        for slice in slices {
            try MachOCodeDirectoryVerifier.verifyEmbeddedEntitlements(
                in: slice,
                expectedXML: expected.xml,
                expectedDER: expected.der,
                name: executableURL.lastPathComponent
            )
        }
    }

    public static func verifyIPA(at archiveURL: URL) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CoreVerify-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try ZipArchiveService.extractArchive(at: archiveURL, to: root)
        let fileManager = FileManager.default
        let bundleURLs = collectBundleURLs(in: root)
        guard !bundleURLs.isEmpty else { throw VerificationError.missingSignedBundle }
        var verifiedCodeDirectory = false
        for bundleURL in bundleURLs {
            let codeResourcesURL = bundleURL.appendingPathComponent("_CodeSignature/CodeResources")
            guard fileManager.fileExists(atPath: codeResourcesURL.path) else {
                throw VerificationError.missingCodeResources(bundleURL.lastPathComponent)
            }
            try await verifyCodeResources(at: codeResourcesURL, bundleURL: bundleURL)
            if let executable = try executableURL(in: bundleURL) {
                try verifyCodeDirectories(
                    at: executable,
                    bundleURL: bundleURL,
                    codeResourcesURL: codeResourcesURL
                )
                if bundleURL.pathExtension.lowercased() == "app" { verifiedCodeDirectory = true }
            }
        }
        guard verifiedCodeDirectory else {
            throw VerificationError.missingCodeDirectory("Main application executable was not found.")
        }
    }

    private static func collectBundleURLs(in rootURL: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var bundleURLs: [URL] = []
        for case let url as URL in enumerator {
            guard ["app", "appex", "framework"].contains(url.pathExtension.lowercased()) else { continue }
            bundleURLs.append(url)
        }
        return bundleURLs
    }

    private static func verifyCodeResources(at url: URL, bundleURL: URL) async throws {
        let plistData = try Data(contentsOf: url)
        guard let plist = try PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
              let files2 = plist["files2"] as? [String: Any] else {
            throw VerificationError.invalidCodeResources(url.path)
        }
        var digests: [String: String] = [:]
        for (path, value) in files2 {
            guard let dictionary = value as? [String: Any] else {
                throw VerificationError.invalidCodeResources(url.path)
            }
            if let hash = dictionary["hash2"] as? String, hash.hasPrefix("data:") {
                digests[path] = String(hash.dropFirst("data:".count))
            } else if let hash = dictionary["hash2"] as? Data {
                digests[path] = hash.base64EncodedString()
            } else if dictionary["cdhash"] == nil {
                throw VerificationError.invalidCodeResources(url.path)
            }
        }
        let paths = digests.keys.sorted()
        let calculated = try await CodeResourcesHasher.hashFiles(under: bundleURL, relativePaths: paths)
        for digest in calculated {
            guard let expected = digests[digest.relativePath], expected == digest.base64 else {
                throw VerificationError.resourceHashMismatch(digest.relativePath)
            }
        }
    }

    private static func executableURL(in bundleURL: URL) throws -> URL? {
        let infoURL = bundleURL.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let name = plist["CFBundleExecutable"] as? String,
              !name.isEmpty,
              !name.contains("/") else { return nil }
        return bundleURL.appendingPathComponent(name)
    }

    private static func verifyCodeDirectories(
        at executableURL: URL,
        bundleURL: URL,
        codeResourcesURL: URL
    ) throws {
        let data = try Data(contentsOf: executableURL, options: [.mappedIfSafe])
        let slices = try MachOSignatureSlices.slices(in: data)
        let specialFiles = [
            -1: bundleURL.appendingPathComponent("Info.plist"),
            -3: codeResourcesURL
        ]
        for slice in slices {
            try MachOSignatureSlices.verifyCodeDirectory(
                in: slice,
                name: executableURL.lastPathComponent,
                specialFiles: specialFiles
            )
        }
    }
}
