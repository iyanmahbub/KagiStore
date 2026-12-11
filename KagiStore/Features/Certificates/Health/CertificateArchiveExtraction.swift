// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreArchives
import Storage

struct ExtractedCertificateFiles: Sendable {
    let p12: [URL]
    let profiles: [URL]
    let discoveredPassword: String?
}

func extractCertificateFiles(from archiveURL: URL, into extractionRoot: URL) async throws -> ExtractedCertificateFiles {
    try await Task.detached(priority: .userInitiated) {
        let maximumArchiveSize = AppContainer.maximumIncomingCredentialFileSize
        let values = try archiveURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true,
              let size = values.fileSize,
              Int64(size) <= maximumArchiveSize else {
            throw BoundedFileReader.ReadError.exceedsMaximumSize
        }

        // Stage the externally scoped document locally before parsing it. The ZIP reader then seeks
        // and streams entry data to disk; neither the archive nor expanded credentials are buffered whole.
        let stagedArchive = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiCertificateInput-\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: stagedArchive) }
        try FileManager.default.copyItem(at: archiveURL, to: stagedArchive)
        let stagedValues = try stagedArchive.resourceValues(forKeys: [.fileSizeKey])
        guard let stagedSize = stagedValues.fileSize,
              Int64(stagedSize) <= maximumArchiveSize else {
            throw BoundedFileReader.ReadError.exceedsMaximumSize
        }
        try ZipArchiveService.extractArchive(
            at: stagedArchive,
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
        var extractedFiles: [URL] = []
        while let fileURL = enumerator?.nextObject() as? URL {
            guard let values = try? fileURL.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey]
            ), values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            extractedFiles.append(fileURL)
            switch fileURL.pathExtension.lowercased() {
            case "p12", "pfx": p12Files.append(fileURL)
            case "mobileprovision", "provisionprofile": profiles.append(fileURL)
            default: break
            }
        }
        return ExtractedCertificateFiles(
            p12: p12Files.sorted { $0.path < $1.path },
            profiles: profiles.sorted { $0.path < $1.path },
            discoveredPassword: CertificateArchivePasswordDiscovery.discover(in: extractedFiles)
        )
    }.value
}
