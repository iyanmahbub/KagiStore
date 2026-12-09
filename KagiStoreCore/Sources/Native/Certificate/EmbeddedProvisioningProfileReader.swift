// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreArchives

/// A profile embedded in the local signed IPA, including its app or extension identifier.
public struct EmbeddedProvisioningProfile: Sendable, Equatable {
    public let bundleIdentifier: String
    public let profileData: Data
    public let profileUUID: String?

    public init(bundleIdentifier: String, profileData: Data, profileUUID: String?) {
        self.bundleIdentifier = bundleIdentifier
        self.profileData = profileData
        self.profileUUID = profileUUID
    }
}

/// Reads embedded profiles from a local IPA without downloading or installing the archive.
public enum EmbeddedProvisioningProfileReader {
    public enum ReadError: LocalizedError, Equatable {
        case invalidArchive
        case missingMainBundle
        case invalidInfoPlist
        case missingBundleIdentifier
        case missingEmbeddedProfile(String)
        case noProfiles

        public var errorDescription: String? {
            switch self {
            case .invalidArchive:
                "The local IPA could not be opened for profile inspection."
            case .missingMainBundle:
                "The local IPA does not contain a Payload application bundle."
            case .invalidInfoPlist:
                "An application or extension has an unreadable Info.plist."
            case .missingBundleIdentifier:
                "An application or extension is missing its bundle identifier."
            case .missingEmbeddedProfile(let bundleIdentifier):
                "Bundle \(bundleIdentifier) has no embedded provisioning profile."
            case .noProfiles:
                "No embedded provisioning profiles were found in the local IPA."
            }
        }
    }

    public static func read(
        from archiveURL: URL,
        fileManager: FileManager = .default
    ) throws -> [EmbeddedProvisioningProfile] {
        guard archiveURL.isFileURL,
              archiveURL.pathExtension.lowercased() == "ipa",
              fileManager.fileExists(atPath: archiveURL.path) else {
            throw ReadError.invalidArchive
        }
        let workspace = fileManager.temporaryDirectory
            .appendingPathComponent("KagiProfileRead-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: workspace) }

        do {
            try ZipArchiveService.extractArchive(at: archiveURL, to: workspace, fileManager: fileManager)
        } catch {
            throw ReadError.invalidArchive
        }
        guard let mainBundle = workspace.firstPayloadAppBundle(fileManager: fileManager) else {
            throw ReadError.missingMainBundle
        }

        let bundleURLs = [mainBundle] + appExtensionBundles(in: mainBundle, fileManager: fileManager)

        var profiles: [EmbeddedProvisioningProfile] = []
        for bundleURL in bundleURLs {
            let infoURL = bundleURL.appendingPathComponent("Info.plist")
            guard let infoData = try? Data(contentsOf: infoURL),
                  let info = try? PropertyListSerialization.propertyList(
                      from: infoData,
                      format: nil
                  ) as? [String: Any] else {
                throw ReadError.invalidInfoPlist
            }
            guard let bundleIdentifier = info["CFBundleIdentifier"] as? String,
                  !bundleIdentifier.isEmpty else {
                throw ReadError.missingBundleIdentifier
            }
            let profileURL = bundleURL.appendingPathComponent("embedded.mobileprovision")
            guard let profileData = try? Data(contentsOf: profileURL), !profileData.isEmpty else {
                throw ReadError.missingEmbeddedProfile(bundleIdentifier)
            }
            let profile = try MobileProvisionParser.propertyList(from: profileData)
            profiles.append(EmbeddedProvisioningProfile(
                bundleIdentifier: bundleIdentifier,
                profileData: profileData,
                profileUUID: profile["UUID"] as? String
            ))
        }
        guard !profiles.isEmpty else { throw ReadError.noProfiles }
        return profiles
    }

    /// Lists extension bundle identifiers in an IPA without requiring embedded profiles.
    public static func extensionBundleIdentifiers(
        in archiveURL: URL,
        fileManager: FileManager = .default
    ) throws -> [String] {
        guard archiveURL.isFileURL,
              archiveURL.pathExtension.lowercased() == "ipa",
              fileManager.fileExists(atPath: archiveURL.path) else {
            throw ReadError.invalidArchive
        }
        let workspace = fileManager.temporaryDirectory
            .appendingPathComponent("KagiExtensionList-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: workspace) }
        do {
            try ZipArchiveService.extractArchive(at: archiveURL, to: workspace, fileManager: fileManager)
        } catch {
            throw ReadError.invalidArchive
        }
        guard let mainBundle = workspace.firstPayloadAppBundle(fileManager: fileManager) else {
            throw ReadError.missingMainBundle
        }
        var identifiers: [String] = []
        for url in appExtensionBundles(in: mainBundle, fileManager: fileManager) {
            let infoURL = url.appendingPathComponent("Info.plist")
            guard let infoData = try? Data(contentsOf: infoURL),
                  let info = try? PropertyListSerialization.propertyList(
                      from: infoData,
                      format: nil
                  ) as? [String: Any] else {
                throw ReadError.invalidInfoPlist
            }
            guard let identifier = info["CFBundleIdentifier"] as? String,
                  !identifier.isEmpty else {
                throw ReadError.missingBundleIdentifier
            }
            identifiers.append(identifier)
        }
        return identifiers.sorted()
    }

    private static func appExtensionBundles(in mainBundle: URL, fileManager: FileManager) -> [URL] {
        var bundles: [URL] = []
        for folder in ["PlugIns", "Extensions"] {
            let directory = mainBundle.appendingPathComponent(folder, isDirectory: true)
            guard let items = try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }
            bundles.append(contentsOf: items.filter { $0.pathExtension.lowercased() == "appex" })
        }
        return bundles.sorted { $0.path < $1.path }
    }
}
