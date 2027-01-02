//
//  CertificateArchiveExtraction.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// One identity, one profile, and any password a sidecar file revealed.
public struct ExtractedCertificateFiles: Sendable {
    public let p12: [URL]
    public let profiles: [URL]
    public let discoveredPassword: String?

    public init(p12: [URL], profiles: [URL], discoveredPassword: String?) {
        self.p12 = p12
        self.profiles = profiles
        self.discoveredPassword = discoveredPassword
    }
}

/// Unpacks a credential ZIP and pairs its contents for the import sheet.
///
/// The archive is staged inside app storage first, its declared payload is
/// checked against `maximumUncompressedBytes` before a single entry is
/// inflated, and the extraction itself runs through the guarded archive
/// reader (path, symlink, and disk-space checks included).
public func extractCertificateFiles(
    from archiveURL: URL,
    into extractionRoot: URL,
    maximumArchiveSize: Int64 = 32 * 1_048_576,
    maximumUncompressedBytes: Int64 = 64 * 1_048_576
) async throws -> ExtractedCertificateFiles {
    try await Task.detached(priority: .userInitiated) {
        do {
            let stagedArchive = try SecurityScopedFileCopier.copy(
                from: archiveURL,
                to: try SecurityScopedFileCopier.applicationSupportDirectory(),
                maximumSize: maximumArchiveSize
            )
            defer { try? FileManager.default.removeItem(at: stagedArchive) }
            let stagedValues = try stagedArchive.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard stagedValues.isRegularFile == true,
                let stagedSize = stagedValues.fileSize,
                Int64(stagedSize) <= maximumArchiveSize
            else {
                throw SecurityScopedFileCopier.CopyError.exceedsMaximumSize
            }
            let reader = try FileBackedZipArchiveReader(contentsOf: stagedArchive)
            var declared: Int64 = 0
            for entry in reader.allEntries {
                guard entry.uncompressedSize >= 0 else {
                    throw SecurityScopedFileCopier.CopyError.exceedsMaximumSize
                }
                let (next, overflow) = declared.addingReportingOverflow(entry.uncompressedSize)
                guard !overflow, next <= maximumUncompressedBytes else {
                    throw SecurityScopedFileCopier.CopyError.exceedsMaximumSize
                }
                declared = next
            }
            let limits = ArchiveExtractionLimits(
                maximumEntryCount: 10_000,
                maximumEntryBytes: maximumUncompressedBytes,
                maximumTotalBytes: maximumUncompressedBytes,
                minimumFreeBytes: 16 * 1_048_576)
            try reader.extract(
                prefix: "", to: extractionRoot, limits: limits,
                cancellationCheck: { try Task.checkCancellation() })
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
                    ), values.isRegularFile == true, values.isSymbolicLink != true
                else { continue }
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
        } catch {
            StoreLog.shared.capture(
                error, category: "certificates.archive", context: "Extract certificate ZIP archive")
            throw error
        }
    }.value
}
