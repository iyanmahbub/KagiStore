import Foundation

/// A parsed Mach-O 64-bit image.
///
/// KagiStore reads just enough of the format to locate and rewrite the code
/// signature: the header, the load-command table, and the `LC_CODE_SIGNATURE`
/// slot that anchors the signature blob at the end of the file. FAT
/// (universal) binaries are detected and rejected with a clear error —
/// packages installed on a single device are always thin.
public struct MachOImage {
    public enum MachOError: Error, Equatable {
        case notMachO
        case universalUnsupported
        case truncated
        case noRoomForSignature
    }

    /// `MH_MAGIC_64`: bytes CF FA ED FE read little-endian.
    public static let magic64: UInt32 = 0xFEED_FACF
    /// `FAT_MAGIC`: bytes CA FE BA BE read little-endian.
    public static let fatMagic: UInt32 = 0xBEBA_FECA
    /// `FAT_CIGAM`: byte-swapped universal header.
    public static let fatMagicSwapped: UInt32 = 0xCAFE_FEBA

    public static let lcCodeSignature: UInt32 = 0x1D
    public static let lcSegment64: UInt32 = 0x19

    /// Raw bytes of the image; mutated in place by the signer.
    public private(set) var bytes: [UInt8]
    /// Offset of the `LC_CODE_SIGNATURE` command, when present.
    public private(set) var codeSignatureCommandOffset: Int?
    /// `dataoff` of the existing signature, when present.
    public private(set) var signatureDataOffset: Int?
    /// `datasize` of the existing signature, when present.
    public private(set) var signatureDataSize: Int?

    private let headerSize = 32
    private var ncmds: UInt32
    private var sizeofcmds: UInt32

    /// Offset where the load-command table ends (header + commands).
    public var loadCommandsEnd: Int { headerSize + Int(sizeofcmds) }

    /// File range of the `__TEXT` segment, when present — the code
    /// directory's executable-segment fields describe it.
    public private(set) var textSegmentRange: Range<Int>?

    /// True when the image already carries a signature slot.
    public var hasSignatureSlot: Bool { codeSignatureCommandOffset != nil }

    public init(data: Data) throws {
        self.bytes = [UInt8](data)
        guard bytes.count >= 32 else { throw MachOError.truncated }

        let magic = Self.u32(bytes, at: 0)
        if magic == Self.fatMagic || magic == Self.fatMagicSwapped {
            throw MachOError.universalUnsupported
        }
        guard magic == Self.magic64 else { throw MachOError.notMachO }

        self.ncmds = Self.u32(bytes, at: 16)
        self.sizeofcmds = Self.u32(bytes, at: 20)
        guard loadCommandsEnd <= bytes.count else { throw MachOError.truncated }

        // Walk the load commands looking for the code signature slot.
        var cursor = headerSize
        let commandsEnd = loadCommandsEnd
        for _ in 0..<ncmds {
            guard cursor + 8 <= commandsEnd else { throw MachOError.truncated }
            let command = Self.u32(bytes, at: cursor)
            let commandSize = Self.u32(bytes, at: cursor + 4)
            guard commandSize >= 8, cursor + Int(commandSize) <= commandsEnd else {
                throw MachOError.truncated
            }
            if command == Self.lcCodeSignature, commandSize >= 16 {
                codeSignatureCommandOffset = cursor
                signatureDataOffset = Int(Self.u32(bytes, at: cursor + 8))
                signatureDataSize = Int(Self.u32(bytes, at: cursor + 12))
            }
            if command == Self.lcSegment64, commandSize >= 72 {
                // segname lives at +8 for 16 bytes.
                let nameBytes = bytes[(cursor + 8)..<(cursor + 24)]
                let name = String(decoding: nameBytes.prefix(while: { $0 != 0 }), as: UTF8.self)
                if name == "__TEXT" {
                    let fileoff = Int(Self.u32(bytes, at: cursor + 40))
                    let filesize = Int(Self.u32(bytes, at: cursor + 48))
                    // filesize is 64-bit; read the high half too.
                    let filesizeHigh = Int(Self.u32(bytes, at: cursor + 52))
                    let fullSize = filesizeHigh << 32 | filesize
                    if fullSize > 0 {
                        textSegmentRange = fileoff..<(fileoff + fullSize)
                    }
                }
            }
            cursor += Int(commandSize)
        }
    }

    /// True for thin arm64/arm64e and FAT headers at a glance.
    public static func looksLikeMachO(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        let prefix = [UInt8](data.prefix(4))
        return prefix == [0xCF, 0xFA, 0xED, 0xFE]   // 64-bit LE
            || prefix == [0xCE, 0xFA, 0xED, 0xFE]   // 32-bit LE
            || prefix == [0xCA, 0xFE, 0xBA, 0xBE]   // FAT
            || prefix == [0xBE, 0xBA, 0xFE, 0xCA]   // FAT swapped
    }

    /// Where the signed content ends and the signature blob begins.
    ///
    /// For an image with an existing slot that is the slot's `dataoff`; for
    /// a new slot it is the command table plus the 16 bytes the new command
    /// occupies. The caller needs this before building the blob because the
    /// blob's size depends on how many code pages the content has.
    public func signatureContentEnd() throws -> Int {
        if let offset = signatureDataOffset, offset > 0 {
            guard offset <= bytes.count else { throw MachOError.truncated }
            return offset
        }
        guard let firstSection = firstSectionOffset(),
              firstSection - loadCommandsEnd >= 16 else {
            throw MachOError.noRoomForSignature
        }
        return loadCommandsEnd + 16
    }

    /// Commits the signature slot: rewrites (or inserts) the
    /// `LC_CODE_SIGNATURE` command so it points at `contentEnd` with a blob
    /// of `blobSize` bytes. Returns the content range the code directory
    /// must hash.
    public mutating func prepareSignatureSlot(contentEnd: Int, blobSize: Int) throws -> Range<Int> {
        guard contentEnd <= bytes.count else { throw MachOError.truncated }

        if let commandOffset = codeSignatureCommandOffset {
            writeUInt32(UInt32(contentEnd), at: commandOffset + 8)
            writeUInt32(UInt32(blobSize), at: commandOffset + 12)
            signatureDataOffset = contentEnd
            signatureDataSize = blobSize
            return 0..<contentEnd
        }

        // No slot yet: claim 16 bytes of padding after the command table.
        guard let firstSection = firstSectionOffset(),
              firstSection - loadCommandsEnd >= 16,
              loadCommandsEnd + 16 <= bytes.count else {
            throw MachOError.noRoomForSignature
        }
        let commandOffset = loadCommandsEnd
        var commandBytes = Data()
        commandBytes.appendUInt32(Self.lcCodeSignature)
        commandBytes.appendUInt32(16)
        commandBytes.appendUInt32(UInt32(contentEnd))
        commandBytes.appendUInt32(UInt32(blobSize))
        for (index, byte) in commandBytes.enumerated() {
            bytes[commandOffset + index] = byte
        }

        ncmds &+= 1
        sizeofcmds &+= 16
        writeUInt32(ncmds, at: 16)
        writeUInt32(sizeofcmds, at: 20)

        codeSignatureCommandOffset = commandOffset
        signatureDataOffset = contentEnd
        signatureDataSize = blobSize
        return 0..<contentEnd
    }

    /// The content bytes after slot preparation (everything before the
    /// signature, including the rewritten load commands).
    public var signedContent: [UInt8] { bytes }

    /// Replaces the file's tail with the signature blob.
    public mutating func attachSignature(_ blob: Data, at offset: Int) {
        if bytes.count > offset {
            bytes.removeSubrange(offset..<bytes.count)
        }
        bytes.append(contentsOf: blob)
        signatureDataSize = blob.count
    }

    /// Serialized image bytes.
    public var data: Data { Data(bytes) }

    // MARK: - Helpers

    private mutating func writeUInt32(_ value: UInt32, at offset: Int) {
        guard offset + 4 <= bytes.count else { return }
        bytes[offset] = UInt8(truncatingIfNeeded: value)
        bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
        bytes[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
        bytes[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
    }

    /// Lowest file offset of any section, which bounds the space available
    /// for extra load commands.
    private func firstSectionOffset() -> Int? {
        var cursor = headerSize
        let commandsEnd = loadCommandsEnd
        var lowest: Int?

        for _ in 0..<ncmds {
            guard cursor + 8 <= commandsEnd else { break }
            let command = Self.u32(bytes, at: cursor)
            let commandSize = Int(Self.u32(bytes, at: cursor + 4))
            guard commandSize >= 8, cursor + commandSize <= commandsEnd else { break }
            if command == Self.lcSegment64, commandSize >= 72 {
                // LC_SEGMENT_64: nsects at offset 64; each section_64 is 80
                // bytes with its file offset at +40 within the structure.
                let nsects = Int(Self.u32(bytes, at: cursor + 64))
                var sectionCursor = cursor + 72
                for _ in 0..<nsects where sectionCursor + 80 <= cursor + commandSize {
                    let sectionOffset = Int(Self.u32(bytes, at: sectionCursor + 40))
                    if sectionOffset > 0 {
                        lowest = min(lowest ?? sectionOffset, sectionOffset)
                    }
                    sectionCursor += 80
                }
            }
            cursor += commandSize
        }
        return lowest
    }

    private static func u32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        guard offset + 4 <= bytes.count else { return 0 }
        return UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }
}

extension Data {
    /// Appends a little-endian 32-bit value.
    mutating func appendUInt32(_ value: UInt32) {
        append(UInt8(truncatingIfNeeded: value))
        append(UInt8(truncatingIfNeeded: value >> 8))
        append(UInt8(truncatingIfNeeded: value >> 16))
        append(UInt8(truncatingIfNeeded: value >> 24))
    }
}
