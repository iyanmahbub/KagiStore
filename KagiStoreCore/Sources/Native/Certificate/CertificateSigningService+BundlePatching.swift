// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreMachO

extension CertificateSigningService {
    /// Accepts dotted numeric versions only so a typo cannot write an invalid plist value.
    static func isValidVersionNumber(_ value: String) -> Bool {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return false }
        return parts.allSatisfy { part in !part.isEmpty && part.allSatisfy(\.isNumber) }
    }

    public static func applyBundleCustomizations(
        to appBundleURL: URL,
        configuration: SigningConfiguration,
        fileManager: FileManager = .default
    ) throws {
        let infoURL = appBundleURL.appendingPathComponent("Info.plist")
        guard let infoData = try? Data(contentsOf: infoURL),
              var info = try? PropertyListSerialization.propertyList(
                  from: infoData,
                  options: [.mutableContainersAndLeaves],
                  format: nil
              ) as? [String: Any] else {
            throw KagiError.invalidInput("Missing or invalid Info.plist in \(appBundleURL.lastPathComponent).")
        }

        applyDisplayAndVersionMetadata(configuration, to: &info)
        applyAppearanceAndFileSharing(configuration, to: &info)
        try applyMinimumOSOverride(configuration, to: &info, bundleURL: appBundleURL, fileManager: fileManager)
        applyLiquidGlassCompatibility(configuration, to: &info, bundleURL: appBundleURL)
        try applyCustomIcon(configuration, to: &info, bundleURL: appBundleURL)

        let serialized = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try serialized.write(to: infoURL, options: .atomic)
    }

    private static func applyDisplayAndVersionMetadata(
        _ configuration: SigningConfiguration,
        to info: inout [String: Any]
    ) {
        if let displayName = configuration.customDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !displayName.isEmpty {
            info["CFBundleDisplayName"] = displayName
            info["CFBundleName"] = displayName
        }
        if let customVersion = configuration.customVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
           !customVersion.isEmpty {
            info["CFBundleShortVersionString"] = customVersion
            info["CFBundleVersion"] = customVersion
        }
    }

    private static func applyAppearanceAndFileSharing(
        _ configuration: SigningConfiguration,
        to info: inout [String: Any]
    ) {
        switch configuration.appearanceOverride {
        case .automatic: break
        case .light: info["UIUserInterfaceStyle"] = "Light"
        case .dark: info["UIUserInterfaceStyle"] = "Dark"
        }
        guard configuration.enableFilesAccess else { return }
        info["UIFileSharingEnabled"] = true
        info["UISupportsDocumentBrowser"] = true
        info["LSSupportsOpeningDocumentsInPlace"] = true
    }

    private static func applyMinimumOSOverride(
        _ configuration: SigningConfiguration,
        to info: inout [String: Any],
        bundleURL: URL,
        fileManager: FileManager
    ) throws {
        guard let version = configuration.minimumOSVersionOverride?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !version.isEmpty,
            Self.isValidVersionNumber(version) else {
            return
        }
        info["MinimumOSVersion"] = version
        if let executableName = info["CFBundleExecutable"] as? String {
            try patchMinimumOSVersion(
                inExecutableNamed: executableName,
                bundleURL: bundleURL,
                version: version,
                fileManager: fileManager
            )
        }
        try patchEmbeddedExtensions(in: bundleURL, version: version, fileManager: fileManager)
    }

    private static func applyLiquidGlassCompatibility(
        _ configuration: SigningConfiguration,
        to info: inout [String: Any],
        bundleURL: URL
    ) {
        guard configuration.enableLiquidGlassCompatibility else { return }
        info["UIDesignRequiresCompatibility"] = true
        guard let executableName = info["CFBundleExecutable"] as? String else { return }
        let executableURL = bundleURL.appendingPathComponent(executableName)
        guard let executableData = try? Data(contentsOf: executableURL),
              let patchedData = try? TweakDependencyInspector.patchBuildVersionSDK(
                  in: executableData,
                  sdkVersion: 0x001A0000
              ) else {
            return
        }
        try? patchedData.write(to: executableURL, options: .atomic)
    }

    private static func applyCustomIcon(
        _ configuration: SigningConfiguration,
        to info: inout [String: Any],
        bundleURL: URL
    ) throws {
        guard let iconData = configuration.customIconPNGData, !iconData.isEmpty else { return }
        let iconFileName = "KagiCustomAppIcon60x60@3x.png"
        try iconData.write(to: bundleURL.appendingPathComponent(iconFileName), options: .atomic)
        let primaryIcon: [String: Any] = [
            "CFBundleIconFiles": ["KagiCustomAppIcon60x60"],
            "UIPrerenderedIcon": false
        ]
        info["CFBundleIcons"] = ["CFBundlePrimaryIcon": primaryIcon]
        info["CFBundleIcons~ipad"] = ["CFBundlePrimaryIcon": primaryIcon]
        info["CFBundleIconFile"] = iconFileName
    }

    private static func patchMinimumOSVersion(
        inExecutableNamed name: String,
        bundleURL: URL,
        version: String,
        fileManager: FileManager
    ) throws {
        let executableURL = bundleURL.appendingPathComponent(name)
        guard fileManager.fileExists(atPath: executableURL.path) else { return }
        let original = try Data(contentsOf: executableURL)
        let patched = try TweakDependencyInspector.patchMinimumOSVersion(in: original, version: version)
        if patched != original {
            try patched.write(to: executableURL, options: .atomic)
        }
    }

    private static func patchEmbeddedExtensions(
        in appBundleURL: URL,
        version: String,
        fileManager: FileManager
    ) throws {
        guard let enumerator = fileManager.enumerator(at: appBundleURL, includingPropertiesForKeys: nil) else { return }
        for case let infoURL as URL in enumerator where infoURL.lastPathComponent == "Info.plist" {
            let extensionURL = infoURL.deletingLastPathComponent()
            let parentName = extensionURL.deletingLastPathComponent().lastPathComponent
            guard ["PlugIns", "Extensions"].contains(parentName) else { continue }
            let data = try Data(contentsOf: infoURL)
            guard var info = try? PropertyListSerialization.propertyList(
                from: data,
                options: [.mutableContainersAndLeaves],
                format: nil
            ) as? [String: Any] else {
                throw KagiError.invalidInput("An embedded extension contains an invalid Info.plist.")
            }
            info["MinimumOSVersion"] = version
            let updated = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            try updated.write(to: infoURL, options: .atomic)
            if let executableName = info["CFBundleExecutable"] as? String {
                try patchMinimumOSVersion(
                    inExecutableNamed: executableName,
                    bundleURL: extensionURL,
                    version: version,
                    fileManager: fileManager
                )
            }
        }
    }
}
