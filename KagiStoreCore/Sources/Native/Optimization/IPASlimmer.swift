// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation

// / App Cloner bundle identifier rewriting, PPQ protection, and IPA Slimmer path pruning for embedded `Watch/` apps and
// unused `.lproj` directories.
public struct IPASlimmer: Sendable {
    public init() {}

// / Evaluates whether a bundle-relative path (e.g. `"Watch/Companion.app/Info.plist"` or
    // `"fr.lproj/Localizable.strings"`) should be stripped.
    public func shouldRemoveRelativePath(_ relativePath: String, options: IPASlimmingOptions) -> Bool {
        let components = relativePath
            .replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
        guard !components.isEmpty else { return false }

        if options.stripWatchApps {
            let rootItem = components[0]
            if rootItem == "Watch" || rootItem == "_WatchKitStub" || rootItem == "com.apple.WatchPlaceholder" {
                return true
            }
        }

        if options.stripUnusedLocalizations {
            let retained = Set(options.retainedLocalizations.flatMap { Self.expandedLocaleIdentifiers(for: $0) })
            for component in components where component.lowercased().hasSuffix(".lproj") {
                let localeName = String(component.dropLast(6)).lowercased()
                if !retained.contains(localeName) {
                    return true
                }
            }
        }

        return false
    }

// / Computes the final bundle identifier after applying optional custom bundle ID, App Cloner suffix, and PPQ
    // protection token.
    public func resolveBundleIdentifier(
        originalBundleIdentifier: String,
        customBundleIdentifier: String? = nil,
        options: IPASlimmingOptions
    ) -> String {
        var resolved = originalBundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        if let custom = customBundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            resolved = custom
        }

        if let rawClone = options.cloneSuffix?.trimmingCharacters(in: .whitespacesAndNewlines), !rawClone.isEmpty {
            let sanitized = Self.sanitizeBundleToken(rawClone)
            if !sanitized.isEmpty && !resolved.hasSuffix(".clone.\(sanitized)") {
                resolved += ".clone.\(sanitized)"
            }
        }

        if options.enablePPQProtection {
            let rawToken = options.ppqToken?.trimmingCharacters(in: .whitespacesAndNewlines)
            let token = (rawToken?.isEmpty == false)
                ? Self.sanitizeBundleToken(rawToken ?? "")
                : Self.generatePPQToken()
            if !token.isEmpty {
                resolved += ".\(token)"
            }
        }

        return resolved
    }

    /// Applies IPA slimming and bundle-identifier cloning/PPQ rewriting to a staged `.app` directory on disk.
    public func apply(
        to appBundleURL: URL,
        customBundleIdentifier: String? = nil,
        options: IPASlimmingOptions,
        fileManager: FileManager = .default
    ) throws -> IPASlimmingReport {
        let infoURL = appBundleURL.appendingPathComponent("Info.plist")
        guard let infoData = try? Data(contentsOf: infoURL),
              var rootPlist = try? PropertyListSerialization.propertyList(
                  from: infoData,
                  options: [.mutableContainersAndLeaves],
                  format: nil
              ) as? [String: Any],
              let originalBundleID = rootPlist["CFBundleIdentifier"] as? String else {
            throw KagiError.invalidInput("Unable to read CFBundleIdentifier from application Info.plist.")
        }

        let removal = try removeUnusedContent(
            from: appBundleURL,
            options: options,
            fileManager: fileManager
        )

        let effectiveBundleID = resolveBundleIdentifier(
            originalBundleIdentifier: originalBundleID,
            customBundleIdentifier: customBundleIdentifier,
            options: options
        )

        if effectiveBundleID != originalBundleID {
            rootPlist["CFBundleIdentifier"] = effectiveBundleID
            let encoded = try PropertyListSerialization.data(fromPropertyList: rootPlist, format: .xml, options: 0)
            try encoded.write(to: infoURL, options: .atomic)
            Self.rewriteNestedExtensionBundleIdentifiers(
                in: appBundleURL,
                oldPrefix: originalBundleID,
                newPrefix: effectiveBundleID,
                fileManager: fileManager
            )
        }

        return IPASlimmingReport(
            originalBundleIdentifier: originalBundleID,
            effectiveBundleIdentifier: effectiveBundleID,
            removedRelativePaths: removal.paths.sorted(),
            reclaimedBytes: removal.reclaimedBytes
        )
    }

    private struct RemovalSummary {
        let paths: [String]
        let reclaimedBytes: Int64
    }

    private func removeUnusedContent(
        from appBundleURL: URL,
        options: IPASlimmingOptions,
        fileManager: FileManager
    ) throws -> RemovalSummary {
        guard options.stripWatchApps || options.stripUnusedLocalizations else {
            return RemovalSummary(paths: [], reclaimedBytes: 0)
        }

        let standardizedRoot = appBundleURL.standardizedFileURL
        guard let enumerator = fileManager.enumerator(
            at: standardizedRoot,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return RemovalSummary(paths: [], reclaimedBytes: 0)
        }

        var targetsToRemove: [(url: URL, relative: String)] = []
        for case let itemURL as URL in enumerator {
            let standardizedItem = itemURL.standardizedFileURL
            guard standardizedItem.path.hasPrefix(standardizedRoot.path + "/") else { continue }
            let relative = String(standardizedItem.path.dropFirst(standardizedRoot.path.count + 1))
            if shouldRemoveRelativePath(relative, options: options) {
                targetsToRemove.append((standardizedItem, relative))
                enumerator.skipDescendants()
            }
        }

        var removedPaths: [String] = []
        var reclaimedBytes: Int64 = 0
        for target in targetsToRemove where fileManager.fileExists(atPath: target.url.path) {
            reclaimedBytes += Self.directoryOrFileSize(at: target.url, fileManager: fileManager)
            try fileManager.removeItem(at: target.url)
            removedPaths.append(target.relative)
        }
        return RemovalSummary(paths: removedPaths, reclaimedBytes: reclaimedBytes)
    }

    // MARK: - Helpers

    public static func generatePPQToken(length: Int = 6) -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        var output = "ppq"
        for _ in 0..<max(4, length) {
            let randomIndex = Int.random(in: 0..<alphabet.count)
            output.append(alphabet[randomIndex])
        }
        return output
    }

    private static func sanitizeBundleToken(_ input: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-"))
        let cleaned = input.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        return String(cleaned)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
            .lowercased()
    }

    private static func expandedLocaleIdentifiers(for rawLocale: String) -> [String] {
        let normalized = rawLocale
            .replacingOccurrences(of: ".lproj", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !normalized.isEmpty else { return [] }
        var variants = [normalized]
        if normalized == "en" {
            variants.append("english")
            variants.append("en_us")
            variants.append("en-us")
        }
        if let primary = normalized.split(whereSeparator: { $0 == "-" || $0 == "_" }).first {
            variants.append(String(primary))
        }
        return variants
    }

    private static func rewriteNestedExtensionBundleIdentifiers(
        in appBundleURL: URL,
        oldPrefix: String,
        newPrefix: String,
        fileManager: FileManager
    ) {
        for folderName in ["PlugIns", "Extensions", "Watch"] {
            let folderURL = appBundleURL.appendingPathComponent(folderName, isDirectory: true)
            guard fileManager.fileExists(atPath: folderURL.path),
                  let enumerator = fileManager.enumerator(at: folderURL, includingPropertiesForKeys: nil) else {
                continue
            }
            for case let fileURL as URL in enumerator where fileURL.lastPathComponent == "Info.plist" {
                guard let data = try? Data(contentsOf: fileURL),
                      var plist = try? PropertyListSerialization.propertyList(
                          from: data,
                          options: [.mutableContainersAndLeaves],
                          format: nil
                      ) as? [String: Any],
                      let bundleID = plist["CFBundleIdentifier"] as? String else {
                    continue
                }
                var modified = false
                if bundleID == oldPrefix {
                    plist["CFBundleIdentifier"] = newPrefix
                    modified = true
                } else if bundleID.hasPrefix(oldPrefix + ".") {
                    let suffix = String(bundleID.dropFirst(oldPrefix.count))
                    plist["CFBundleIdentifier"] = newPrefix + suffix
                    modified = true
                }
                if let wkAppBundleID = plist["WKCompanionAppBundleIdentifier"] as? String, wkAppBundleID == oldPrefix {
                    plist["WKCompanionAppBundleIdentifier"] = newPrefix
                    modified = true
                }
                if var nsExtension = plist["NSExtension"] as? [String: Any],
                   var attributes = nsExtension["NSExtensionAttributes"] as? [String: Any],
                   let wkAppID = attributes["WKAppBundleIdentifier"] as? String,
                   wkAppID.hasPrefix(oldPrefix) {
                    attributes["WKAppBundleIdentifier"] = newPrefix + String(wkAppID.dropFirst(oldPrefix.count))
                    nsExtension["NSExtensionAttributes"] = attributes
                    plist["NSExtension"] = nsExtension
                    modified = true
                }
                if modified,
                   let out = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
                    try? out.write(to: fileURL, options: .atomic)
                }
            }
        }
    }

    private static func directoryOrFileSize(at url: URL, fileManager: FileManager) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
        if values?.isDirectory != true {
            return Int64(values?.fileSize ?? 0)
        }
        guard let enumerator = fileManager.enumerator(at: url,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey]) else {
            return 0
        }
        var bytes: Int64 = 0
        for case let child as URL in enumerator {
            let childVals = try? child.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            if childVals?.isDirectory != true {
                bytes += Int64(childVals?.fileSize ?? 0)
            }
        }
        return bytes
    }
}
