//
//  EmbeddedEntitlements.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Reads the entitlements a finished Mach-O image already carries.
///
/// Walks the image's embedded signature superblob to the entitlements
/// member and decodes its plist — the shared pre-sign diagnostic that
/// lets a caller compare what a package declares against what a
/// profile grants (see `PlistDiff`) before deciding what it should
/// declare. Fat images are read from their arm64 slice (falling back
/// to the first slice), because slice offsets are slice-relative.
public enum EmbeddedEntitlements {
    private static let arm64CPUType: UInt32 = 0x0100000c

    /// Returns the decoded entitlements, or `nil` when the image is
    /// unsigned or carries no entitlements member.
    public static func read(from data: Data) throws -> [String: Any]? {
        var imageData = data
        if MachOFatImage.looksLikeFat(data) {
            let slices = try MachOFatImage.parse(data)
            guard
                let slice = slices.first(where: { $0.cputype == arm64CPUType })
                    ?? slices.first
            else {
                return nil
            }
            imageData = slice.data
        }
        guard let image = try? MachOImage(data: imageData),
            let offset = image.signatureDataOffset,
            let size = image.signatureDataSize, size > 0,
            offset + 12 <= imageData.count
        else {
            return nil
        }
        let end = min(offset + size, imageData.count)
        let blob = imageData[offset..<end]

        func uint32(_ at: Int) -> UInt32? {
            guard at + 4 <= blob.count else { return nil }
            let base = blob.startIndex + at
            return UInt32(blob[base])
                | UInt32(blob[base + 1]) << 8
                | UInt32(blob[base + 2]) << 16
                | UInt32(blob[base + 3]) << 24
        }

        guard uint32(0) == CodeSignatureBuilder.magicEmbeddedSignature else {
            return nil
        }
        let count = Int(uint32(8) ?? 0)
        guard count > 0, 12 + count * 8 <= blob.count else { return nil }

        for index in 0..<count {
            let base = 12 + index * 8
            guard let slot = uint32(base), let memberOffset = uint32(base + 4) else {
                return nil
            }
            guard slot == CodeSignatureBuilder.slotEntitlements else { continue }
            let at = Int(memberOffset)
            guard at + 8 <= blob.count,
                uint32(at) == CodeSignatureBuilder.magicEntitlements
            else {
                return nil
            }
            let length = Int(uint32(at + 4) ?? 0)
            guard length >= 8, at + length <= blob.count else { return nil }
            let plistStart = blob.startIndex + at + 8
            let plistData = Data(blob[plistStart..<(plistStart + length - 8)])
            return try PropertyListSerialization.propertyList(
                from: plistData,
                options: [],
                format: nil) as? [String: Any]
        }
        return nil
    }
}
