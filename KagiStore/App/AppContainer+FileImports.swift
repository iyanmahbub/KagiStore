// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreArchives
import KagiStoreMachO
import Signing
import Storage
import SwiftData

extension AppContainer {
    func uniqueImportDestination(named fileName: String) -> URL {
        let directory = importedArchivesDirectory
        let safeName = URL(fileURLWithPath: fileName).lastPathComponent
        let candidate = directory.appendingPathComponent(safeName)
        guard !FileManager.default.fileExists(atPath: candidate.path) else {
            let stem = candidate.deletingPathExtension().lastPathComponent
            let fileExtension = candidate.pathExtension.isEmpty ? "ipa" : candidate.pathExtension
            return directory.appendingPathComponent("\(stem)-\(UUID().uuidString.prefix(8)).\(fileExtension)")
        }
        return candidate
    }

    func importArchiveRoute(_ url: URL) async throws -> String {
        let staged = try SecurityScopedFileCopier.copy(
            from: url,
            to: try SecurityScopedFileCopier.applicationSupportDirectory()
        )
        let extraction = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiIncomingArchive-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: extraction) }
        do {
            try ZipArchiveService.extractArchive(at: staged, to: extraction)
            if extraction.firstPayloadAppBundle() != nil {
                let fileName = URL(fileURLWithPath: staged.lastPathComponent)
                    .deletingPathExtension().lastPathComponent + ".ipa"
                let destination = uniqueImportDestination(named: fileName)
                try FileManager.default.moveItem(at: staged, to: destination)
                tabs.selectImportDestination(.library)
                return "App archive imported as \(destination.lastPathComponent)."
            }
            let extensions = FileManager.default.enumerator(
                at: extraction,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            )?.compactMap { $0 as? URL }
                .filter { file in
                    guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else {
                        return false
                    }
                    return values.isRegularFile == true && values.isSymbolicLink != true
                }.map { $0.pathExtension.lowercased() } ?? []
            let hasP12 = extensions.filter { ["p12", "pfx"].contains($0) }.count == 1
            let hasProfile = extensions.filter { ["mobileprovision", "provisionprofile"].contains($0) }.count == 1
            if hasP12 && hasProfile {
                tabs.requestCertificateBundleImport(staged)
                return "Certificate bundle opened in Certificates for pairing and validation."
            }
            let destination = uniqueImportDestination(named: staged.lastPathComponent)
            try FileManager.default.moveItem(at: staged, to: destination)
            return "ZIP saved to the Library inbox for review."
        } catch {
            try? FileManager.default.removeItem(at: staged)
            throw KagiError.invalidInput("The selected ZIP could not be safely imported: \(error.localizedDescription)")
        }
    }

    func importTweakRoute(_ url: URL) async throws -> String {
        let staged = try SecurityScopedFileCopier.copy(
            from: url,
            to: try SecurityScopedFileCopier.applicationSupportDirectory(),
            maximumSize: 512 * 1_024 * 1_024
        )
        defer { try? FileManager.default.removeItem(at: staged) }
        let item = try tweakService.importTweak(from: staged, intoVaultDirectory: tweakVaultDirectory)
        let report = try? tweakService.inspectDependencies(for: item)
        let attributes = try? FileManager.default.attributesOfItem(atPath: item.fileURL.path)
        let byteSize = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        let stored = StoredTweak(
            id: item.id,
            name: item.name,
            fileURL: item.fileURL,
            isEnabled: true,
            kindRaw: item.fileURL.pathExtension.lowercased(),
            sizeBytes: byteSize,
            architectures: report?.architectures ?? [],
            dependencies: report?.linkedLibraries ?? [],
            requiresSubstrateLoader: report?.requiresSubstrateLoader ?? false
        )
        let context = persistence.container.mainContext
        context.insert(stored)
        try context.save()
        tabs.selectImportDestination(.studio)
        return "Imported tweak \(item.name) into Studio."
    }


}
