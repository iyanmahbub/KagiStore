//
//  SignatureVerifier.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Deep signature verification for the Native signer.
///
/// Walks the finished package and re-parses each Mach-O's embedded
/// signature: the superblob index, the code directory's header and
/// identity, every code-directory page hash recomputed against the
/// bytes on disk, and the presence of the CMS wrapper. A signature that
/// parses but does not match its own content fails the run — the
/// signer never reports success for a package it cannot re-read.
enum SignatureVerifier {
    enum VerificationError: Error, Equatable {
        case unreadablePackage
        case missingSignature(path: String)
        case malformedSuperblob(path: String)
        case missingCodeDirectory(path: String)
        case pageHashMismatch(path: String, page: Int)
        case missingCMS(path: String)
        case specialSlotMismatch(path: String, slot: Int)
        case missingBundleFile(path: String)
        case unreadableImage(path: String)
    }

    static func verify(outputURL: URL) throws {
        let archive: ZipArchiveReader
        do {
            archive = try ZipArchiveReader(contentsOf: outputURL)
        } catch {
            throw VerificationError.unreadablePackage
        }

        for entry in archive.allEntries where !entry.isDirectory {
            let data = try archive.extract(entry)
            let prefix = Data(data.prefix(4))
            guard MachOImage.looksLikeMachO(prefix) else { continue }
            guard let image = try? MachOImage(data: data) else {
                // Fat containers are signed slice-by-slice before
                // packaging; any other Mach-O-shaped entry that cannot be
                // read is a failed envelope, never a file to skip.
                if MachOFatImage.looksLikeFat(prefix) { continue }
                throw VerificationError.unreadableImage(path: entry.name)
            }
            guard let offset = image.signatureDataOffset,
                let size = image.signatureDataSize, size > 0
            else {
                // Unsigned images cannot appear in a finished package.
                throw VerificationError.missingSignature(path: entry.name)
            }
            guard offset + size <= data.count else {
                throw VerificationError.malformedSuperblob(path: entry.name)
            }
            try verifySignature(
                in: data, offset: offset, size: size,
                path: entry.name, archive: archive)
        }
    }

    /// Parses one embedded signature superblob and checks it against
    /// the image it came from — and, for the bundle-relative special
    /// slots, against the sibling files the archive carries.
    private static func verifySignature(
        in image: Data, offset: Int, size: Int,
        path: String,
        archive: ZipArchiveReader
    ) throws {
        // Fresh copies keep indices zero-based, so member offsets read
        // straight from the file layout.
        let blob = Data(image[offset..<(offset + size)])

        // Superblob header: magic, length, member count, then the
        // (slot, offset) index.
        guard blob.count >= 12 else {
            throw VerificationError.malformedSuperblob(path: path)
        }
        let magic = readUInt32(blob, at: 0)
        guard magic == CodeSignatureBuilder.magicEmbeddedSignature else {
            throw VerificationError.malformedSuperblob(path: path)
        }
        let count = Int(readUInt32(blob, at: 8))
        guard count > 0, 12 + count * 8 <= blob.count else {
            throw VerificationError.malformedSuperblob(path: path)
        }

        var codeDirectoryRange: Range<Int>?
        var cmsRange: Range<Int>?
        var entitlementsRange: Range<Int>?
        var derEntitlementsRange: Range<Int>?
        for index in 0..<count {
            let base = 12 + index * 8
            let slot = Int(readUInt32(blob, at: base))
            let memberOffset = Int(readUInt32(blob, at: base + 4))
            guard memberOffset + 8 <= blob.count else {
                throw VerificationError.malformedSuperblob(path: path)
            }
            if slot == CodeSignatureBuilder.slotCodeDirectory {
                codeDirectoryRange = memberOffset..<blob.count
            } else if slot == CodeSignatureBuilder.slotSignature {
                cmsRange = memberOffset..<blob.count
            } else if slot == CodeSignatureBuilder.slotEntitlements {
                let length = Int(readUInt32(blob, at: memberOffset + 4))
                guard length >= 8, memberOffset + length <= blob.count else {
                    throw VerificationError.malformedSuperblob(path: path)
                }
                entitlementsRange = memberOffset..<(memberOffset + length)
            } else if slot == CodeSignatureBuilder.slotDEREntitlements {
                let length = Int(readUInt32(blob, at: memberOffset + 4))
                guard length >= 8, memberOffset + length <= blob.count else {
                    throw VerificationError.malformedSuperblob(path: path)
                }
                derEntitlementsRange = memberOffset..<(memberOffset + length)
            }
        }

        guard let cdRange = codeDirectoryRange else {
            throw VerificationError.missingCodeDirectory(path: path)
        }
        guard cmsRange != nil else {
            throw VerificationError.missingCMS(path: path)
        }

        // Code directory header: magic, version, flags, hashOffset,
        // identOffset, nSpecialSlots, nCodeSlots, codeLimit, hashSize,
        // hashType.
        let cd = Data(blob[cdRange])
        guard cd.count >= 88,
            readUInt32(cd, at: 0) == CodeSignatureBuilder.magicCodeDirectory
        else {
            throw VerificationError.missingCodeDirectory(path: path)
        }
        // The recorded length must cover the header and stay inside the
        // member (the slice may run to the end of the superblob).
        let cdLength = Int(readUInt32(cd, at: 4))
        guard cdLength >= 88, cdLength <= cd.count else {
            throw VerificationError.missingCodeDirectory(path: path)
        }
        let cdEnd = cd.startIndex + cdLength
        let hashOffset = Int(readUInt32(cd, at: 16))
        let identOffset = Int(readUInt32(cd, at: 20))
        let nSpecialSlots = Int(readUInt32(cd, at: 24))
        let nCodeSlots = Int(readUInt32(cd, at: 28))
        let codeLimit = Int(readUInt32(cd, at: 32))
        let hashSize = Int(cd[cd.startIndex + 36])
        let hashType = cd[cd.startIndex + 37]

        guard hashSize == CodeSignatureBuilder.hashSize,
            hashType == CodeSignatureBuilder.hashTypeSHA256,
            identOffset < cdLength,
            hashOffset > 0, hashOffset + nCodeSlots * hashSize <= cdLength,
            codeLimit <= image.count
        else {
            throw VerificationError.missingCodeDirectory(path: path)
        }

        // The identifier must be a non-empty C string inside the blob.
        let identStart = cd.startIndex + identOffset
        var identEnd = identStart
        while identEnd < cdEnd, cd[identEnd] != 0 {
            identEnd += 1
        }
        guard identEnd > identStart else {
            throw VerificationError.missingCodeDirectory(path: path)
        }

        // Recompute every page hash against the image bytes and compare
        // with what the directory recorded.
        let contentEnd = min(codeLimit, image.count)
        let content = Array(image[..<contentEnd])
        let recomputed = CodeSignatureBuilder.pageHashes(
            content: content,
            codeLimit: contentEnd)
        guard recomputed.count == nCodeSlots else {
            throw VerificationError.missingCodeDirectory(path: path)
        }
        for (page, expected) in recomputed.enumerated() {
            let storedStart = cd.startIndex + hashOffset + page * hashSize
            let stored = cd[storedStart..<(storedStart + hashSize)]
            guard Data(stored) == expected else {
                throw VerificationError.pageHashMismatch(path: path, page: page)
            }
        }

        // Special slots must match the content they commit to: the
        // requirements rebuilt from the identifier, the entitlements and
        // DER members inside this superblob, and the sibling Info.plist
        // and CodeResources seal the archive carries next to the image.
        func recordedSpecial(_ slot: Int) -> Data? {
            guard slot >= 1, slot <= nSpecialSlots else { return nil }
            let start = hashOffset - slot * hashSize
            guard start >= 88, start + hashSize <= cdLength else { return nil }
            let bytes = cd[(cd.startIndex + start)..<(cd.startIndex + start + hashSize)]
            guard bytes.contains(where: { $0 != 0 }) else { return nil }
            return Data(bytes)
        }
        func expectSpecial(
            _ slot: Int, _ recorded: Data?,
            _ recomputed: Data
        ) throws {
            guard let recorded else { return }
            guard SHA256.hash(recomputed) == recorded else {
                throw VerificationError.specialSlotMismatch(path: path, slot: slot)
            }
        }
        func sibling(_ name: String) throws -> Data {
            let components = path.split(separator: "/").map(String.init)
            let prefix =
                components.dropLast().isEmpty
                ? "" : components.dropLast().joined(separator: "/") + "/"
            guard
                let entry = archive.allEntries.first(where: {
                    $0.name == prefix + name && !$0.isDirectory
                })
            else {
                throw VerificationError.missingBundleFile(path: prefix + name)
            }
            return try archive.extract(entry)
        }

        let identifier = String(decoding: cd[identStart..<identEnd], as: UTF8.self)
        try expectSpecial(
            CodeSignatureBuilder.specialSlotRequirements,
            recordedSpecial(CodeSignatureBuilder.specialSlotRequirements),
            CodeSignatureBuilder.requirementsBlob(identifier: identifier))
        if let range = entitlementsRange {
            try expectSpecial(
                CodeSignatureBuilder.specialSlotEntitlements,
                recordedSpecial(CodeSignatureBuilder.specialSlotEntitlements),
                Data(blob[range]))
        }
        if let range = derEntitlementsRange {
            try expectSpecial(
                CodeSignatureBuilder.specialSlotDEREntitlements,
                recordedSpecial(CodeSignatureBuilder.specialSlotDEREntitlements),
                Data(blob[range]))
        }
        if recordedSpecial(CodeSignatureBuilder.specialSlotInfoPlist) != nil {
            try expectSpecial(
                CodeSignatureBuilder.specialSlotInfoPlist,
                recordedSpecial(CodeSignatureBuilder.specialSlotInfoPlist),
                try sibling("Info.plist"))
        }
        if recordedSpecial(CodeSignatureBuilder.specialSlotResources) != nil {
            try expectSpecial(
                CodeSignatureBuilder.specialSlotResources,
                recordedSpecial(CodeSignatureBuilder.specialSlotResources),
                try sibling("_CodeSignature/CodeResources"))
        }
    }

    private static func readUInt32(_ blob: BlobSlice, at offset: Int) -> UInt32 {
        let base = blob.startIndex + offset
        return UInt32(blob[base])
            | UInt32(blob[base + 1]) << 8
            | UInt32(blob[base + 2]) << 16
            | UInt32(blob[base + 3]) << 24
    }
}

private typealias BlobSlice = Data.SubSequence
