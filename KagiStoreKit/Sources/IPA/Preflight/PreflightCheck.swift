//
//  PreflightCheck.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Pre-signing validation of a package archive.
///
/// Answers one question before any material is spent: would this
/// package survive the signing pipeline? Checks cover hostile paths
/// (a package is untrusted input), structure (payload, readable app
/// metadata), and executables (main and every extension). Each
/// finding names the exact problem so the caller can say what is
/// wrong instead of failing later with a generic error.
public enum PreflightCheck {
    public enum Finding: Equatable, Sendable {
        case unreadableArchive
        case missingPayload
        case missingAppBundle(String)
        case unsupportedBundleLayout(String)
        case missingExecutable(String)
        case missingExtensionExecutable(bundle: String, executable: String)
        case unsafeEntryPath(String)

        /// The user-facing description of the finding.
        public var message: String {
            switch self {
            case .unreadableArchive:
                return "The package could not be opened as an archive."
            case .missingPayload:
                return "The package has no Payload directory."
            case .missingAppBundle(let path):
                return "The Payload contains no app bundle at \(path)."
            case .unsupportedBundleLayout(let path):
                return "Unsupported IPA bundle layout at \(path). "
                    + "KagiStore accepts one iOS Payload app with Info.plist at the .app root; "
                    + "macOS-style Contents bundles are not supported."
            case .missingExecutable(let path):
                return "The app executable \(path) is missing from the package."
            case .missingExtensionExecutable(let bundle, let executable):
                return "Extension \(bundle) is missing its executable \(executable)."
            case .unsafeEntryPath(let path):
                return "The package contains an unsafe path: \(path)."
            }
        }
    }

    /// Runs every check against an archive already open.
    public static func check(archive: ZipArchiveReader) -> [Finding] {
        var findings: [Finding] = []

        // Hostile paths first: nothing else matters if extraction
        // would escape the workspace.
        for entry in archive.allEntries where !entry.isDirectory {
            let relative =
                entry.name.hasPrefix("Payload/")
                ? String(entry.name.dropFirst("Payload/".count))
                : entry.name
            if !ArchivePathGuard.isSafe(relative) {
                findings.append(.unsafeEntryPath(entry.name))
            }
        }
        if !findings.isEmpty {
            return findings
        }

        let hasPayload = archive.allEntries.contains {
            $0.name.hasPrefix("Payload/")
        }
        let info: AppBundleInfo
        do {
            info = try IPAInspector().inspect(archive)
        } catch IPAInspector.InspectError.unsupportedBundleLayout(let path) {
            return [.unsupportedBundleLayout(path)]
        } catch IPAInspector.InspectError.missingAppBundle {
            return hasPayload ? [.missingAppBundle("Payload/")] : [.missingPayload]
        } catch {
            return hasPayload ? [.unreadableArchive] : [.missingPayload]
        }

        // The inspector required a readable Info.plist; the pipeline
        // additionally dereferences the executable by path.
        if let executable = info.executableName,
            archive.entry(named: info.appDirectory + executable) == nil
        {
            findings.append(.missingExecutable(info.appDirectory + executable))
        }

        // Every extension bundle must carry its executable next to the
        // Info.plist the inspector read.
        let pluginsPrefix = info.appDirectory + "PlugIns/"
        for entry in archive.allEntries
        where entry.name.hasPrefix(pluginsPrefix)
            && entry.name.hasSuffix(".appex/Info.plist")
        {
            guard let data = try? archive.extract(entry),
                let plist = try? PropertyListSerialization.propertyList(
                    from: data,
                    options: [],
                    format: nil) as? [String: Any],
                let executable = plist["CFBundleExecutable"] as? String
            else {
                continue
            }
            let extensionDirectory = String(entry.name.dropLast("Info.plist".count))
            if archive.entry(named: extensionDirectory + executable) == nil {
                let identifier =
                    (plist["CFBundleIdentifier"] as? String)
                    ?? extensionDirectory
                findings.append(
                    .missingExtensionExecutable(
                        bundle: identifier, executable: executable))
            }
        }
        return findings
    }

    /// Opens a file-backed archive and runs checks without materializing the
    /// whole IPA/TIPA in memory. Small metadata plists are read under a budget.
    public static func check(url: URL) -> [Finding] {
        guard let archive = try? FileBackedZipArchiveReader(contentsOf: url) else {
            return [.unreadableArchive]
        }
        var findings: [Finding] = []
        for entry in archive.entries where !entry.isDirectory {
            let path =
                entry.name.hasPrefix("Payload/")
                ? String(entry.name.dropFirst("Payload/".count))
                : entry.name
            if !ArchivePathGuard.isSafe(path) || entry.isSymbolicLink {
                findings.append(.unsafeEntryPath(entry.name))
            }
        }
        guard findings.isEmpty else { return findings }
        let hasPayload = archive.entries.contains { $0.name.hasPrefix("Payload/") }
        let info: AppBundleInfo
        do {
            info = try IPAInspector().inspect(contentsOf: url)
        } catch IPAInspector.InspectError.unsupportedBundleLayout(let path) {
            return [.unsupportedBundleLayout(path)]
        } catch IPAInspector.InspectError.missingAppBundle {
            return hasPayload ? [.missingAppBundle("Payload/")] : [.missingPayload]
        } catch {
            return hasPayload ? [.unreadableArchive] : [.missingPayload]
        }
        if let executable = info.executableName,
            !archive.entries.contains(where: { $0.name == info.appDirectory + executable })
        {
            findings.append(.missingExecutable(info.appDirectory + executable))
        }
        let pluginsPrefix = info.appDirectory + "PlugIns/"
        for entry in archive.entries
        where entry.name.hasPrefix(pluginsPrefix)
            && entry.name.hasSuffix(".appex/Info.plist")
        {
            guard let data = try? archive.readEntry(named: entry.name, maximumBytes: 8 * 1_024 * 1_024),
                let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
                let executable = plist["CFBundleExecutable"] as? String
            else { continue }
            let directory = String(entry.name.dropLast("Info.plist".count))
            guard !archive.entries.contains(where: { $0.name == directory + executable }) else { continue }
            findings.append(
                .missingExtensionExecutable(
                    bundle: (plist["CFBundleIdentifier"] as? String) ?? directory,
                    executable: executable))
        }
        return findings
    }
}
