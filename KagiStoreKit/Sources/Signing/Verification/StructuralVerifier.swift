//
//  StructuralVerifier.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Structural post-sign verification shared by the Standard and
/// Native signers.
///
/// Confirms the output is a readable package whose identifier matches
/// what was signed, whose profile is embedded, and whose Mach-O images
/// all carry a signature blob. It does not re-parse signature contents
/// — that is the Native signer's deep verification.
enum StructuralVerifier {
    static func verify(
        outputURL: URL, expectedIdentifier: String,
        expectedImageCount: Int
    ) throws {
        let inspector = IPAInspector()
        guard let info = try? inspector.inspect(contentsOf: outputURL) else {
            throw StoreError.signingFailed("Post-sign verification: output is unreadable")
        }
        guard info.bundleIdentifier == expectedIdentifier else {
            throw StoreError.signingFailed(
                "Post-sign verification mismatch: \(info.bundleIdentifier) != \(expectedIdentifier)")
        }
        guard info.hasEmbeddedProfile else {
            throw StoreError.signingFailed(
                "Post-sign verification: embedded profile missing")
        }

        // Every Mach-O in the repacked archive must carry a signature.
        let archive = try ZipArchiveReader(contentsOf: outputURL)
        var signedImages = 0
        for entry in archive.allEntries where !entry.isDirectory {
            let data = try archive.extract(entry)
            let prefix = Data(data.prefix(4))
            guard MachOImage.looksLikeMachO(prefix) else { continue }
            guard let image = try? MachOImage(data: data) else {
                // Fat containers are signed slice-by-slice before
                // packaging; any other Mach-O-shaped entry that cannot be
                // read is a failed envelope, never a file to skip.
                if MachOFatImage.looksLikeFat(prefix) { continue }
                throw StoreError.signingFailed(
                    "Post-sign verification: unreadable image \(entry.name)")
            }
            guard image.hasSignatureSlot, (image.signatureDataSize ?? 0) > 0 else {
                throw StoreError.signingFailed(
                    "Post-sign verification: unsigned image \(entry.name)")
            }
            signedImages += 1
        }
        guard signedImages >= expectedImageCount else {
            throw StoreError.signingFailed(
                "Post-sign verification: \(signedImages) signed images, expected \(expectedImageCount)")
        }
    }
}
