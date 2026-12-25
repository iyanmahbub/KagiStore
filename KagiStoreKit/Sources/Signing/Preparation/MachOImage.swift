//
//  MachOImage.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// A parsed Mach-O 64-bit image.
///
/// KagiStore reads just enough of the format to locate and rewrite the code
/// signature: the header, the load-command table, and the `LC_CODE_SIGNATURE`
/// slot that anchors the signature blob at the end of the file. FAT
/// (universal) binaries are detected and rejected with a clear error —
/// packages installed on a single device are always thin.
public struct MachOImage {
    public enum MachOError: LocalizedError, Equatable {
        case notMachO
        case universalUnsupported
        case truncated
        case noRoomForSignature
        case missingLinkedit
        case encryptedBinary
        case notExecutable
        case malformedCodeSignatureCommand
        case duplicateCodeSignature
        case invalidCodeSignatureRange
        case unsupportedCodeSignatureSize

        public var errorDescription: String? {
            switch self {
            case .notMachO: "The file is not a supported thin Mach-O image."
            case .universalUnsupported: "A universal Mach-O slice was passed where a thin image is required."
            case .truncated: "The Mach-O header, load commands, or referenced data are truncated."
            case .noRoomForSignature: "The Mach-O has no safe room for a code-signature command."
            case .missingLinkedit: "The Mach-O has no usable __LINKEDIT segment for its code signature."
            case .encryptedBinary: "The Mach-O is FairPlay-encrypted and cannot be resigned."
            case .notExecutable: "The Mach-O file type is not supported for this signing operation."
            case .malformedCodeSignatureCommand: "The Mach-O contains a malformed LC_CODE_SIGNATURE command."
            case .duplicateCodeSignature: "The Mach-O contains multiple LC_CODE_SIGNATURE commands; refusing ambiguous signature replacement."
            case .invalidCodeSignatureRange: "The existing LC_CODE_SIGNATURE range is invalid or not at the end of the file; refusing to overwrite or discard image bytes."
            case .unsupportedCodeSignatureSize: "This Mach-O exceeds the 32-bit LC_CODE_SIGNATURE offset or size limits supported by this signer."
            }
        }
    }

    /// `MH_MAGIC_64`: bytes CF FA ED FE read little-endian.
    public static let magic64: UInt32 = 0xFEED_FACF
    /// `FAT_MAGIC`: bytes CA FE BA BE read little-endian.
    public static let fatMagic: UInt32 = 0xBEBA_FECA
    /// `FAT_CIGAM`: byte-swapped universal header read little-endian.
    public static let fatMagicSwapped: UInt32 = 0xCAFE_BABE

    public static let lcCodeSignature: UInt32 = 0x1D
    public static let lcEncryptionInfo: UInt32 = 0x21
    public static let lcEncryptionInfo64: UInt32 = 0x2C
    public static let lcSegment64: UInt32 = 0x19

    /// Raw bytes of the image; mutated in place by the signer.
    public private(set) var bytes: [UInt8]
    /// Offset of the `LC_CODE_SIGNATURE` command, when present.
    public private(set) var codeSignatureCommandOffset: Int?
    /// File offset of the existing signature blob, when present.
    public private(set) var signatureDataOffset: Int?
    /// `datasize` of the existing signature, when present.
    public private(set) var signatureDataSize: Int?
    /// CPU type and subtype from the validated thin Mach-O header.
    public let cpuType: UInt32
    public let cpuSubtype: UInt32
    /// Mach-O file type from the validated header (for example MH_EXECUTE or MH_DYLIB).
    public let fileType: UInt32

    /// Canonical architecture label used by package-injection preflight.
    public var architectureName: String {
        Self.architectureName(cpuType: cpuType, cpuSubtype: cpuSubtype)
    }

    private let headerSize = 32
    private var ncmds: UInt32
    private var sizeofcmds: UInt32

    /// Offset where the load-command table ends (header + commands).
    public var loadCommandsEnd: Int { headerSize + Int(sizeofcmds) }

    /// File range of the `__TEXT` segment, when present — the code
    /// directory's executable-segment fields describe it.
    public private(set) var textSegmentRange: Range<Int>?

    /// File range of `__LINKEDIT` plus its load-command offset. A new
    /// signature is laid out after this segment, and the segment grows
    /// to cover it — the platform's layout rule.
    public private(set) var linkeditRange: Range<Int>?
    private var linkeditCommandOffset: Int?

    /// True when an encryption-info command reports a live cryptid —
    /// the binary is still FairPlay-encrypted and cannot be signed.
    public private(set) var isEncrypted: Bool = false

    /// True when the image already carries a signature slot.
    public var hasSignatureSlot: Bool { codeSignatureCommandOffset != nil }

    public init(data: Data) throws {
        self.bytes = [UInt8](data)
        if bytes.count >= 4, MachOFatImage.isFatContainer(Data(bytes.prefix(4))) {
            throw MachOError.universalUnsupported
        }
        guard bytes.count >= 32 else {
            if !bytes.isEmpty, bytes.count <= 4,
                !Self.looksLikeMachO(Data(bytes)),
                ![0xCF, 0xFA, 0xED, 0xFE].starts(with: bytes),
                ![0xCE, 0xFA, 0xED, 0xFE].starts(with: bytes),
                ![0xFE, 0xED, 0xFA, 0xCF].starts(with: bytes),
                ![0xFE, 0xED, 0xFA, 0xCE].starts(with: bytes),
                ![0xCA, 0xFE, 0xBA].starts(with: bytes),
                ![0xBE, 0xBA, 0xFE].starts(with: bytes),
                ![0xBF, 0xBA, 0xFE].starts(with: bytes)
            { throw MachOError.notMachO }
            throw MachOError.truncated
        }

        let magic = Self.u32(bytes, at: 0)
        self.cpuType = Self.u32(bytes, at: 4)
        self.cpuSubtype = Self.u32(bytes, at: 8)
        self.fileType = Self.u32(bytes, at: 12)
        guard magic == Self.magic64 else { throw MachOError.notMachO }

        self.ncmds = Self.u32(bytes, at: 16)
        self.sizeofcmds = Self.u32(bytes, at: 20)
        guard loadCommandsEnd <= bytes.count else { throw MachOError.truncated }

        // Walk the load commands looking for exactly one well-formed code
        // signature slot. Ambiguous slots are never safe to replace.
        var sawCodeSignature = false
        var sawEncryption = false
        var sawText = false
        var sawLinkedit = false
        var cursor = headerSize
        let commandsEnd = loadCommandsEnd
        for _ in 0..<ncmds {
            guard cursor + 8 <= commandsEnd else { throw MachOError.truncated }
            let command = Self.u32(bytes, at: cursor)
            let commandSize = Self.u32(bytes, at: cursor + 4)
            guard commandSize >= 8, cursor + Int(commandSize) <= commandsEnd else {
                throw MachOError.truncated
            }
            if command == Self.lcCodeSignature {
                guard commandSize == 16 else {
                    throw MachOError.malformedCodeSignatureCommand
                }
                guard !sawCodeSignature else { throw MachOError.duplicateCodeSignature }
                sawCodeSignature = true
                codeSignatureCommandOffset = cursor
                signatureDataOffset = Int(Self.u32(bytes, at: cursor + 8))
                signatureDataSize = Int(Self.u32(bytes, at: cursor + 12))
            }
            if command == Self.lcSegment64 {
                guard commandSize >= 72 else { throw MachOError.truncated }
                let sectionCount = UInt64(Self.u32(bytes, at: cursor + 64))
                guard sectionCount <= UInt64((commandSize - 72) / 80),
                    sectionCount * 80 == UInt64(commandSize - 72)
                else { throw MachOError.truncated }
                // segname lives at +8 for 16 bytes.
                let nameBytes = bytes[(cursor + 8)..<(cursor + 24)]
                let name = String(decoding: nameBytes.prefix(while: { $0 != 0 }), as: UTF8.self)
                if name == "__TEXT" {
                    guard !sawText else { throw MachOError.truncated }
                    sawText = true
                } else if name == "__LINKEDIT" {
                    guard !sawLinkedit else { throw MachOError.truncated }
                    sawLinkedit = true
                }
                let fileoff = Self.u64(bytes, at: cursor + 40)
                let filesize = Self.u64(bytes, at: cursor + 48)
                if filesize > 0 {
                    guard fileoff <= UInt64(bytes.count),
                        filesize <= UInt64(bytes.count) - fileoff,
                        let start = Int(exactly: fileoff), let size = Int(exactly: filesize)
                    else { throw MachOError.truncated }
                    if name == "__TEXT" { textSegmentRange = start..<(start + size) }
                    if name == "__LINKEDIT" {
                        linkeditRange = start..<(start + size)
                        linkeditCommandOffset = cursor
                    }
                }
            }
            if command == Self.lcEncryptionInfo || command == Self.lcEncryptionInfo64 {
                guard !sawEncryption,
                    commandSize == (command == Self.lcEncryptionInfo ? 20 : 24)
                else { throw MachOError.truncated }
                sawEncryption = true
                if Self.u32(bytes, at: cursor + 16) != 0 { isEncrypted = true }
            }
            cursor += Int(commandSize)
        }
        guard cursor == commandsEnd else { throw MachOError.truncated }
        if let offset = signatureDataOffset {
            let size = signatureDataSize ?? 0
            guard size == 0 || offset > 0,
                offset == 0 || offset >= loadCommandsEnd,
                offset <= bytes.count,
                size <= bytes.count - offset,
                offset == 0 || offset + size == bytes.count
            else {
                throw MachOError.invalidCodeSignatureRange
            }
        }
    }

    /// Maps CPU fields to the conservative architecture names used by the
    /// injection preflight. Unknown CPU values stay explicit, never inferred.
    public static func architectureName(cpuType: UInt32, cpuSubtype: UInt32 = 0) -> String {
        switch cpuType {
        case 0x0100_000C:
            return cpuSubtype & 0x00FF_FFFF == 2 ? "arm64e" : "arm64"
        case 0x0100_0007:
            return cpuSubtype & 0x00FF_FFFF == 8 ? "x86_64h" : "x86_64"
        case 12: return "arm"
        case 7: return "i386"
        case 0x0200_000C: return "arm64_32"
        default: return "cpu-0x" + String(cpuType, radix: 16)
        }
    }

    /// True for recognized thin and universal Mach-O headers at a glance.
    /// Recognition does not imply signing support; unsupported widths/orders
    /// are rejected explicitly by the signer.
    public static func looksLikeMachO(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        let prefix = [UInt8](data.prefix(4))
        return prefix == [0xCF, 0xFA, 0xED, 0xFE]  // 64-bit LE
            || prefix == [0xCE, 0xFA, 0xED, 0xFE]  // 32-bit LE
            || prefix == [0xFE, 0xED, 0xFA, 0xCF]  // 64-bit BE
            || prefix == [0xFE, 0xED, 0xFA, 0xCE]  // 32-bit BE
            || MachOFatImage.isFatContainer(data)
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
        if codeSignatureCommandOffset == nil {
            guard let firstSection = firstSectionOffset(),
                firstSection - loadCommandsEnd >= 16
            else { throw MachOError.noRoomForSignature }
        }
        // A first-time signature is laid out after __LINKEDIT,
        // 16-byte aligned — never inside the section data.
        guard let linkedit = linkeditRange else {
            throw MachOError.missingLinkedit
        }
        let contentEnd = (linkedit.upperBound + 15) & ~15
        guard contentEnd <= Int(UInt32.max) else {
            throw MachOError.unsupportedCodeSignatureSize
        }
        return contentEnd
    }

    /// Commits the signature slot: rewrites (or inserts) the
    /// `LC_CODE_SIGNATURE` command so it points at `contentEnd` with a blob
    /// of `blobSize` bytes. Returns the content range the code directory
    /// must hash.
    public mutating func prepareSignatureSlot(contentEnd: Int, blobSize: Int) throws -> Range<Int> {
        guard contentEnd >= 0, contentEnd <= Int(UInt32.max),
            blobSize >= 0, blobSize <= Int(UInt32.max),
            contentEnd <= Int.max - blobSize
        else { throw MachOError.unsupportedCodeSignatureSize }
        guard contentEnd >= loadCommandsEnd else { throw MachOError.invalidCodeSignatureRange }
        if bytes.count < contentEnd {
            // Zero-fill up to the aligned signature offset.
            bytes.append(contentsOf: repeatElement(UInt8(0), count: contentEnd - bytes.count))
        }
        guard contentEnd <= bytes.count else { throw MachOError.truncated }

        if let commandOffset = codeSignatureCommandOffset {
            writeUInt32(UInt32(contentEnd), at: commandOffset + 8)
            writeUInt32(UInt32(blobSize), at: commandOffset + 12)
            signatureDataOffset = contentEnd
            signatureDataSize = blobSize
            extendLinkedit(toCover: contentEnd + blobSize)
            return 0..<contentEnd
        }

        // No slot yet: claim 16 bytes of padding after the command table.
        guard let firstSection = firstSectionOffset(),
            firstSection - loadCommandsEnd >= 16,
            loadCommandsEnd + 16 <= bytes.count,
            bytes[loadCommandsEnd..<(loadCommandsEnd + 16)].allSatisfy({ $0 == 0 })
        else {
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
        extendLinkedit(toCover: contentEnd + blobSize)
        return 0..<contentEnd
    }

    /// Grows `__LINKEDIT` so the segment covers the signature blob,
    /// keeping the virtual size on the platform's rounding rule.
    private mutating func extendLinkedit(toCover upper: Int) {
        guard let range = linkeditRange, let command = linkeditCommandOffset,
            upper > range.upperBound
        else { return }
        let newSize = upper - range.lowerBound
        writeUInt64(UInt64(newSize), at: command + 48)
        let virtual = ((newSize + 4095) & ~4095) + 4096
        writeUInt64(UInt64(virtual), at: command + 32)
        linkeditRange = range.lowerBound..<upper
    }

    private mutating func writeUInt64(_ value: UInt64, at offset: Int) {
        writeUInt32(UInt32(truncatingIfNeeded: value), at: offset)
        writeUInt32(UInt32(truncatingIfNeeded: value >> 32), at: offset + 4)
    }

    // MARK: - Guest-dylib preparation

    /// Prepares the image to be loaded inside a host app the way guest
    /// containers do it: `MH_EXECUTE` becomes `MH_DYLIB` so `dlopen`
    /// accepts it, `__PAGEZERO` shrinks to one page at `0xFFFFC000` so
    /// it cannot collide with the host's own zero page, and
    /// `@executable_path` is rewritten to `@loader_path` so bundled
    /// frameworks resolve relative to the guest binary. `LC_MAIN` stays
    /// — the host jumps to it after loading.
    ///
    /// Run this before signing: the signature covers the header.
    /// Returns whether anything changed (false when already a dylib).
    @discardableResult
    public mutating func makeDylib() throws -> Bool {
        let filetype = Self.u32(bytes, at: 12)
        if filetype == 6 { return false }  // already MH_DYLIB
        guard filetype == 2 else { throw MachOError.notExecutable }

        var cursor = headerSize
        let commandsEnd = loadCommandsEnd
        for _ in 0..<ncmds {
            guard cursor + 8 <= commandsEnd else { throw MachOError.truncated }
            let command = Self.u32(bytes, at: cursor)
            let commandSize = Int(Self.u32(bytes, at: cursor + 4))
            guard commandSize >= 8, cursor + commandSize <= commandsEnd else {
                throw MachOError.truncated
            }
            if command == Self.lcSegment64, commandSize >= 72 {
                let nameBytes = bytes[(cursor + 8)..<(cursor + 24)]
                let name = String(
                    decoding: nameBytes.prefix(while: { $0 != 0 }),
                    as: UTF8.self)
                if name == "__PAGEZERO" {
                    writeUInt64(0xFFFFC000, at: cursor + 24)  // vmaddr
                    writeUInt64(0x4000, at: cursor + 32)  // vmsize
                }
            } else if (command == 0x0C
                || command == (0x18 | 0x8000_0000)
                || command == (0x1F | 0x8000_0000)
                || command == 0x20), commandSize >= 24
            {
                // dylib_command: name offset follows timestamp and the
                // two version fields.
                replaceExecutablePath(at: cursor, size: commandSize, offsetField: 20)
            } else if command == (0x1C | 0x8000_0000), commandSize >= 16 {
                replaceExecutablePath(at: cursor, size: commandSize, offsetField: 8)
            }
            cursor += commandSize
        }
        writeUInt32(6, at: 12)  // MH_DYLIB
        return true
    }

    /// Rewrites a leading `@executable_path` to `@loader_path` inside
    /// the load command's string table.
    private mutating func replaceExecutablePath(
        at command: Int, size: Int,
        offsetField: Int
    ) {
        let stringOffset = Int(Self.u32(bytes, at: command + offsetField))
        guard stringOffset >= 0, stringOffset < size else { return }
        let start = command + stringOffset
        let limit = command + size
        guard start + 16 <= limit else { return }
        let prefix = [UInt8]("@executable_path".utf8)
        guard Array(bytes[start..<(start + 16)]) == prefix else { return }

        var length = 0
        while start + length < limit, bytes[start + length] != 0 {
            length += 1
        }
        guard length >= 16 else { return }
        for (index, byte) in "@loader_path".utf8.enumerated() {
            bytes[start + index] = byte
        }
        let tail = length - 16 + 1
        for index in 0..<tail {
            bytes[start + 12 + index] = bytes[start + 16 + index]
        }
        for index in 0..<4 where start + length + index < limit {
            bytes[start + length + index] = 0
        }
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

    // MARK: - Dylib load commands

    public static let lcLoadDylib: UInt32 = 0x0C
    public static let lcIdDylib: UInt32 = 0x0D
    public static let lcLoadWeakDylib: UInt32 = 0x18
    public static let lcReexportDylib: UInt32 = 0x1F
    public static let lcLazyLoadDylib: UInt32 = 0x20
    public static let lcLoadUpwardDylib: UInt32 = 0x8000_0023
    public static let lcRpath: UInt32 = 0x8000_001C

    /// Runtime search paths declared by `LC_RPATH` commands.
    public var runPaths: [String] {
        var paths: [String] = []
        var cursor = headerSize
        for _ in 0..<ncmds {
            guard cursor + 8 <= loadCommandsEnd else { break }
            let command = Self.u32(bytes, at: cursor)
            let commandSize = Int(Self.u32(bytes, at: cursor + 4))
            guard commandSize >= 8, cursor + commandSize <= loadCommandsEnd else { break }
            if command == Self.lcRpath {
                guard commandSize >= 12 else { break }
                let stringOffset = Int(Self.u32(bytes, at: cursor + 8))
                let start = cursor + stringOffset
                let end = cursor + commandSize
                if stringOffset >= 12, start < end {
                    let value = String(decoding: bytes[start..<end].prefix(while: { $0 != 0 }), as: UTF8.self)
                    if !value.isEmpty { paths.append(value) }
                }
            }
            cursor += commandSize
        }
        return paths
    }

    /// Paths referenced by the image's dylib load commands, in table order.
    public var dylibLoadPaths: [String] {
        var paths: [String] = []
        var cursor = headerSize
        for _ in 0..<ncmds {
            guard cursor + 8 <= loadCommandsEnd else { break }
            let command = Self.u32(bytes, at: cursor)
            let commandSize = Int(Self.u32(bytes, at: cursor + 4))
            guard commandSize >= 8, cursor + commandSize <= loadCommandsEnd else { break }
            if command == Self.lcLoadDylib || command == Self.lcIdDylib
                || command == Self.lcLoadWeakDylib || command == Self.lcReexportDylib
                || command == Self.lcLazyLoadDylib || command == Self.lcLoadUpwardDylib,
                let path = dylibPath(at: cursor)
            {
                paths.append(path)
            }
            cursor += commandSize
        }
        return paths
    }

    /// Non-ID load references used for dependency discovery.
    public var dylibDependencies: [String] {
        var paths: [String] = []
        var cursor = headerSize
        for _ in 0..<ncmds {
            guard cursor + 8 <= loadCommandsEnd else { break }
            let command = Self.u32(bytes, at: cursor)
            let commandSize = Int(Self.u32(bytes, at: cursor + 4))
            guard commandSize >= 8, cursor + commandSize <= loadCommandsEnd else { break }
            if command == Self.lcLoadDylib || command == Self.lcLoadWeakDylib
                || command == Self.lcReexportDylib || command == Self.lcLazyLoadDylib
                || command == Self.lcLoadUpwardDylib,
                let path = dylibPath(at: cursor)
            {
                paths.append(path)
            }
            cursor += commandSize
        }
        return paths
    }

    /// Appends an `LC_LOAD_DYLIB` command into the padding after the
    /// command table, making the image link against `path`. The bytes
    /// written live in the gap before the first section, so no file
    /// offsets move.
    public mutating func addLoadDylib(_ path: String) throws {
        guard !dylibLoadPaths.contains(path) else { return }
        guard let firstSection = firstSectionOffset() else {
            throw MachOError.noRoomForSignature
        }
        let raw = Array(path.utf8) + [0]
        let paddedCount = (raw.count + 7) & ~7
        let commandSize = 24 + paddedCount
        guard loadCommandsEnd + commandSize <= firstSection else {
            throw MachOError.noRoomForSignature
        }

        let offset = loadCommandsEnd
        writeUInt32(Self.lcLoadDylib, at: offset)
        writeUInt32(UInt32(commandSize), at: offset + 4)
        writeUInt32(24, at: offset + 8)  // lc_str offset within the command
        writeUInt32(0, at: offset + 12)  // timestamp
        writeUInt32(0, at: offset + 16)  // current version
        writeUInt32(0, at: offset + 20)  // compatibility version
        for (index, byte) in raw.enumerated() {
            bytes[offset + 24 + index] = byte
        }
        for index in raw.count..<paddedCount {
            bytes[offset + 24 + index] = 0
        }

        ncmds &+= 1
        sizeofcmds &+= UInt32(commandSize)
        writeUInt32(ncmds, at: 16)
        writeUInt32(sizeofcmds, at: 20)
    }

    /// Deletes every dylib load command whose path is in `paths`.
    /// Returns how many commands were removed.
    @discardableResult
    public mutating func removeLoadDylib(matching paths: Set<String>) -> Int {
        guard !paths.isEmpty else { return 0 }
        var kept = Data()
        var removed = 0
        var cursor = headerSize
        for _ in 0..<ncmds {
            guard cursor + 8 <= loadCommandsEnd else { break }
            let command = Self.u32(bytes, at: cursor)
            let commandSize = Int(Self.u32(bytes, at: cursor + 4))
            guard commandSize >= 8, cursor + commandSize <= loadCommandsEnd else { break }
            let isDylib =
                command == Self.lcLoadDylib || command == Self.lcLoadWeakDylib
                || command == Self.lcReexportDylib || command == Self.lcLazyLoadDylib
                || command == Self.lcLoadUpwardDylib
            let path = isDylib ? dylibPath(at: cursor) : nil
            if let path, paths.contains(path) {
                removed += 1
            } else {
                kept.append(contentsOf: bytes[cursor..<(cursor + commandSize)])
            }
            cursor += commandSize
        }
        guard removed > 0 else { return 0 }

        let tableStart = headerSize
        let oldEnd = loadCommandsEnd
        for index in tableStart..<oldEnd {
            bytes[index] = 0
        }
        for (index, byte) in kept.enumerated() {
            bytes[tableStart + index] = byte
        }
        ncmds &-= UInt32(removed)
        sizeofcmds = UInt32(kept.count)
        writeUInt32(ncmds, at: 16)
        writeUInt32(sizeofcmds, at: 20)
        refreshSignatureSlotOffsets()
        return removed
    }

    /// Rewrites an install name referenced by the image — for example
    /// pointing a hard-linked substrate reference at the bundled
    /// framework instead. Returns true when a command was changed.
    @discardableResult
    public mutating func rewriteInstallName(from oldPath: String, to newPath: String) -> Bool {
        guard oldPath != newPath else { return false }
        var cursor = headerSize
        for _ in 0..<ncmds {
            guard cursor + 8 <= loadCommandsEnd else { break }
            let command = Self.u32(bytes, at: cursor)
            let commandSize = Int(Self.u32(bytes, at: cursor + 4))
            guard commandSize >= 8, cursor + commandSize <= loadCommandsEnd else { break }
            let isDylib =
                command == Self.lcLoadDylib || command == Self.lcIdDylib
                || command == Self.lcLoadWeakDylib || command == Self.lcReexportDylib
            if isDylib, let path = dylibPath(at: cursor), path == oldPath {
                rewritePath(at: cursor, commandSize: commandSize, to: newPath)
                return true
            }
            cursor += commandSize
        }
        return false
    }

    /// Reads the NUL-terminated path out of a dylib command.
    private func dylibPath(at cursor: Int) -> String? {
        let commandSize = Int(Self.u32(bytes, at: cursor + 4))
        let nameOffset = Int(Self.u32(bytes, at: cursor + 8))
        let start = cursor + nameOffset
        let limit = cursor + commandSize
        guard nameOffset >= 24, start < limit, start < bytes.count else { return nil }
        var end = start
        while end < limit, end < bytes.count, bytes[end] != 0 {
            end += 1
        }
        return String(decoding: bytes[start..<end], as: UTF8.self)
    }

    /// Places `newPath` inside an existing dylib command, growing the
    /// command into the padding after the table when the name is longer
    /// than the space it had. Nothing outside the command table moves.
    private mutating func rewritePath(at cursor: Int, commandSize: Int, to newPath: String) {
        let nameOffset = Int(Self.u32(bytes, at: cursor + 8))
        let start = cursor + nameOffset
        let oldLength = Int(commandSize) - nameOffset
        let newRaw = Array(newPath.utf8) + [0]
        let delta = newRaw.count - oldLength

        if delta > 0 {
            // Shift the commands after this one right inside the table.
            guard let firstSection = firstSectionOffset(),
                loadCommandsEnd + delta <= firstSection
            else { return }
            let tailStart = cursor + commandSize
            let tailEnd = loadCommandsEnd
            if tailEnd > tailStart {
                for index in stride(from: tailEnd - 1, through: tailStart, by: -1) {
                    bytes[index + delta] = bytes[index]
                }
            }
            for index in tailStart..<(tailStart + delta) {
                bytes[index] = 0
            }
            sizeofcmds &+= UInt32(delta)
            writeUInt32(UInt32(commandSize + delta), at: cursor + 4)
            writeUInt32(sizeofcmds, at: 20)
            refreshSignatureSlotOffsets()
        }

        for (index, byte) in newRaw.enumerated() where start + index < bytes.count {
            bytes[start + index] = byte
        }
        if delta < 0 {
            for index in (start + newRaw.count)..<(start + oldLength)
            where index < bytes.count {
                bytes[index] = 0
            }
        }
    }

    /// Re-derives the `LC_CODE_SIGNATURE` bookkeeping after the command
    /// table has been rearranged.
    private mutating func refreshSignatureSlotOffsets() {
        codeSignatureCommandOffset = nil
        signatureDataOffset = nil
        signatureDataSize = nil
        var cursor = headerSize
        for _ in 0..<ncmds {
            guard cursor + 8 <= loadCommandsEnd else { break }
            let command = Self.u32(bytes, at: cursor)
            let commandSize = Int(Self.u32(bytes, at: cursor + 4))
            guard commandSize >= 8, cursor + commandSize <= loadCommandsEnd else { break }
            if command == Self.lcCodeSignature, commandSize >= 16 {
                codeSignatureCommandOffset = cursor
                signatureDataOffset = Int(Self.u32(bytes, at: cursor + 8))
                signatureDataSize = Int(Self.u32(bytes, at: cursor + 12))
                return
            }
            cursor += commandSize
        }
    }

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
                // bytes with its file offset at +48 within the structure.
                let nsects = Int(Self.u32(bytes, at: cursor + 64))
                var sectionCursor = cursor + 72
                for _ in 0..<nsects where sectionCursor + 80 <= cursor + commandSize {
                    let sectionOffset = Int(Self.u32(bytes, at: sectionCursor + 48))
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

    private static func u64(_ bytes: [UInt8], at offset: Int) -> UInt64 {
        UInt64(u32(bytes, at: offset)) | UInt64(u32(bytes, at: offset + 4)) << 32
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
