// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreArchives
import Storage

public struct ExtractedCertificateFiles: Sendable {
    public let p12: [URL]
    public let profiles: [URL]
    public let discoveredPassword: String?
}

public func extractCertificateFiles(from archiveURL: URL, into extractionRoot: URL) async throws -> ExtractedCertificateFiles {
    try await Task.detached(priority: .userInitiated) {
        let maximumArchiveSize = AppContainer.maximumIncomingCredentialFileSize
        let stagedArchive = try SecurityScopedFileCopier.copy(
            from: archiveURL,
            to: try SecurityScopedFileCopier.applicationSupportDirectory(),
            maximumSize: maximumArchiveSize
        )
        defer { try? FileManager.default.removeItem(at: stagedArchive) }
        let stagedValues = try stagedArchive.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard stagedValues.isRegularFile == true,
              let stagedSize = stagedValues.fileSize,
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
            let name = fileURL.lastPathComponent
            if name == "__MACOSX" {
                enumerator?.skipDescendants()
                continue
            }
            guard name != ".DS_Store", !name.hasPrefix("._"),
                  let values = try? fileURL.resourceValues(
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
