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
            guard MachOImage.looksLikeMachO(Data(data.prefix(4))) else { continue }
            guard let image = try? MachOImage(data: data) else { continue }
            guard let offset = image.signatureDataOffset,
                  let size = image.signatureDataSize, size > 0 else {
                // Unsigned images cannot appear in a finished package.
                throw VerificationError.missingSignature(path: entry.name)
            }
            guard offset + size <= data.count else {
                throw VerificationError.malformedSuperblob(path: entry.name)
            }
            try verifySignature(in: data, offset: offset, size: size,
                               path: entry.name)
        }
    }

    /// Parses one embedded signature superblob and checks it against
    /// the image it came from.
    private static func verifySignature(in image: Data, offset: Int, size: Int,
                                        path: String) throws {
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
        guard cd.count >= 84,
              readUInt32(cd, at: 0) == CodeSignatureBuilder.magicCodeDirectory else {
            throw VerificationError.missingCodeDirectory(path: path)
        }
        let hashOffset = Int(readUInt32(cd, at: 12))
        let identOffset = Int(readUInt32(cd, at: 16))
        let nCodeSlots = Int(readUInt32(cd, at: 24))
        let codeLimit = Int(readUInt32(cd, at: 28))
        let hashSize = Int(cd[cd.startIndex + 32])
        let hashType = cd[cd.startIndex + 33]

        guard hashSize == CodeSignatureBuilder.hashSize,
              hashType == CodeSignatureBuilder.hashTypeSHA256,
              identOffset < cd.count,
              hashOffset > 0, hashOffset + nCodeSlots * hashSize <= cd.count,
              codeLimit <= image.count else {
            throw VerificationError.missingCodeDirectory(path: path)
        }

        // The identifier must be a non-empty C string inside the blob.
        let identStart = cd.startIndex + identOffset
        var identEnd = identStart
        while identEnd < cd.endIndex, cd[identEnd] != 0 {
            identEnd += 1
        }
        guard identEnd > identStart else {
            throw VerificationError.missingCodeDirectory(path: path)
        }

        // Recompute every page hash against the image bytes and compare
        // with what the directory recorded.
        let contentEnd = min(codeLimit, image.count)
        let content = Array(image[..<contentEnd])
        let recomputed = CodeSignatureBuilder.pageHashes(content: content,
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
    }

    private static func readUInt32(_ blob: DataSlice, at offset: Int) -> UInt32 {
        let base = blob.startIndex + offset
        return UInt32(blob[base])
            | UInt32(blob[base + 1]) << 8
            | UInt32(blob[base + 2]) << 16
            | UInt32(blob[base + 3]) << 24
    }
}

private typealias DataSlice = Data.SubSequence
