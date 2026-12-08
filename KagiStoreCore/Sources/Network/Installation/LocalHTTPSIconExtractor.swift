// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreArchives
import KagiStoreDomain

/// Resolves a safe PNG icon from an IPA's bundle metadata for local installation manifests.
enum LocalHTTPSIconExtractor {
    static func extract(from archiveURL: URL, in directory: URL, fileManager: FileManager) throws -> URL? {
        let extractionDirectory = directory.appendingPathComponent("IconInspection", isDirectory: true)
        defer { try? fileManager.removeItem(at: extractionDirectory) }
        try ZipArchiveService.extractArchive(at: archiveURL, to: extractionDirectory, fileManager: fileManager)
        guard let appDirectory = extractionDirectory.firstPayloadAppBundle(fileManager: fileManager) else {
            return nil
        }
        return try copyFirstIcon(
            named: iconNames(in: appDirectory),
            from: appDirectory,
            into: directory,
            fileManager: fileManager
        )
    }

    private static func iconNames(in appDirectory: URL) -> [String] {
        let infoURL = appDirectory.appendingPathComponent("Info.plist")
        guard let infoData = try? Data(contentsOf: infoURL),
              let propertyList = try? PropertyListSerialization.propertyList(
                  from: infoData,
                  options: [],
                  format: nil
              ),
              let info = propertyList as? [String: Any] else {
            return []
        }
        var names = info["CFBundleIconFiles"] as? [String] ?? []
        for key in ["CFBundleIcons", "CFBundleIcons~ipad"] {
            guard let icons = info[key] as? [String: Any],
                  let primaryIcon = icons["CFBundlePrimaryIcon"] as? [String: Any],
                  let files = primaryIcon["CFBundleIconFiles"] as? [String] else {
                continue
            }
            names.append(contentsOf: files)
        }
        return Array(Set(names)).sorted { lhs, rhs in
            let lhsScale = iconScale(lhs)
            let rhsScale = iconScale(rhs)
            return lhsScale == rhsScale
                ? lhs.localizedStandardCompare(rhs) == .orderedAscending
                : lhsScale > rhsScale
        }
    }

    private static func copyFirstIcon(
        named names: [String],
        from appDirectory: URL,
        into directory: URL,
        fileManager: FileManager
    ) throws -> URL? {
        for name in names {
            guard isSafeIconName(name) else { continue }
            var candidate = appDirectory.appendingPathComponent(name)
            if URL(fileURLWithPath: name).pathExtension.isEmpty {
                candidate.appendPathExtension("png")
            }
            candidate = candidate.standardizedFileURL
            guard candidate.path.hasPrefix(appDirectory.standardizedFileURL.path + "/"),
                  fileManager.fileExists(atPath: candidate.path) else {
                continue
            }
            let destination = directory.appendingPathComponent("icon.png")
            try fileManager.copyItem(at: candidate, to: destination)
            return destination
        }
        return nil
    }

    private static func isSafeIconName(_ name: String) -> Bool {
        let components = name.split(separator: "/", omittingEmptySubsequences: false)
        let fileExtension = URL(fileURLWithPath: name).pathExtension.lowercased()
        return !components.isEmpty
            && !components.contains(where: { $0 == "." || $0 == ".." })
            && !name.hasPrefix("/")
            && (fileExtension.isEmpty || fileExtension == "png")
    }

    private static func iconScale(_ name: String) -> Int {
        if name.contains("@3x") { return 3 }
        if name.contains("@2x") { return 2 }
        return 1
    }
}
