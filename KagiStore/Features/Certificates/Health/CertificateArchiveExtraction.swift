// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreArchives
import Storage

struct ExtractedCertificateFiles: Sendable {
    let p12: [URL]
    let profiles: [URL]
}

func extractCertificateFiles(from archiveURL: URL, into extractionRoot: URL) async throws -> ExtractedCertificateFiles {
    try await Task.detached(priority: .userInitiated) {
        let archiveData = try BoundedFileReader.read(
            from: archiveURL,
            maximumSize: AppContainer.maximumIncomingCredentialFileSize
        )
        try ZipArchiveService.extractArchive(
            data: archiveData,
            to: extractionRoot,
            maximumUncompressedBytes: 64 * 1_024 * 1_024
        )
        let enumerator = FileManager.default.enumerator(
            at: extractionRoot,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        )
        var p12Files: [URL] = []
        var profiles: [URL] = []
        while let fileURL = enumerator?.nextObject() as? URL {
            guard let values = try? fileURL.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey]
            ), values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            switch fileURL.pathExtension.lowercased() {
            case "p12", "pfx": p12Files.append(fileURL)
            case "mobileprovision", "provisionprofile": profiles.append(fileURL)
            default: break
            }
        }
        return ExtractedCertificateFiles(
            p12: p12Files.sorted { $0.path < $1.path },
            profiles: profiles.sorted { $0.path < $1.path }
        )
    }.value
}
