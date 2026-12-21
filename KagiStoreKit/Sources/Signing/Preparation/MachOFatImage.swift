//
//  MachOFatImage.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// A universal (fat) Mach-O container: slice parsing, reassembly with
/// re-aligned offsets, and whole-container patching.
///
/// Signing works slice-by-slice — each slice is a complete thin image
/// whose `LC_CODE_SIGNATURE` offsets are relative to the slice — and the
/// container is rebuilt afterwards with the original alignments.
public enum MachOFatImage {
    public enum FatError: Error, Equatable {
        case notFat
        case badLayout
        case tooManySlices
        case notSignable(String)
    }

    /// One slice as read from the container.
    public struct Slice {
        public let cputype: UInt32
        public let cpusubtype: UInt32
        public let align: UInt32
        public let offset: Int
        public let data: Data
    }

    /// One slice's replacement payload for `reassemble`.
    public struct SlicePatch {
        public let cputype: UInt32
        public let cpusubtype: UInt32
        public let align: UInt32
        public let data: Data

        public init(cputype: UInt32, cpusubtype: UInt32, align: UInt32, data: Data) {
            self.cputype = cputype
            self.cpusubtype = cpusubtype
            self.align = align
            self.data = data
        }
    }

    /// True for a big-endian `FAT_MAGIC` header whose slice table fits.
    /// (Java class files share the magic; the count check separates them.)
    public static func looksLikeFat(_ data: Data) -> Bool {
        guard data.count >= 8 else { return false }
        let bytes = [UInt8](data.prefix(8))
        guard bytes[0] == 0xCA, bytes[1] == 0xFE,
            bytes[2] == 0xBA, bytes[3] == 0xBE
        else { return false }
        let count = Int(readBE32(bytes, 4))
        return count >= 1 && count <= 32 && 8 + count * 20 <= data.count
    }

    /// Reads the 32-bit-entry fat header (`FAT_MAGIC`) into slices.
    /// The 64-bit header (`FAT_MAGIC_64`) is only used by container
    /// patching, not by signing — matching the engine's own scope.
    public static func parse(_ data: Data) throws -> [Slice] {
        let bytes = [UInt8](data)
        guard bytes.count >= 8,
            bytes[0] == 0xCA, bytes[1] == 0xFE,
            bytes[2] == 0xBA, bytes[3] == 0xBE
        else {
            throw FatError.notFat
        }
        let count = Int(readBE32(bytes, 4))
        guard count >= 1, count <= 32 else { throw FatError.tooManySlices }
        guard 8 + count * 20 <= bytes.count else { throw FatError.badLayout }

        var slices: [Slice] = []
        for index in 0..<count {
            let base = 8 + index * 20
            let cputype = readBE32(bytes, base)
            let cpusubtype = readBE32(bytes, base + 4)
            let offset = Int(readBE32(bytes, base + 8))
            let size = Int(readBE32(bytes, base + 12))
            let align = readBE32(bytes, base + 16)
            guard align < 31, offset >= 0, size > 0,
                offset <= bytes.count, size <= bytes.count - offset
            else {
                throw FatError.badLayout
            }
            slices.append(
                Slice(
                    cputype: cputype, cpusubtype: cpusubtype,
                    align: align, offset: offset,
                    data: Data(bytes[offset..<(offset + size)])))
        }
        return slices
    }

    /// Rebuilds the container from patched slices: `FAT_MAGIC`, a fresh
    /// slice table, and payloads aligned to each slice's recorded
    /// alignment with zero-filled gaps.
    public static func reassemble(_ patches: [SlicePatch]) throws -> Data {
        guard !patches.isEmpty else { throw FatError.badLayout }
        guard patches.count <= 32 else { throw FatError.tooManySlices }

        var offsets: [Int] = []
        var cursor = 8 + patches.count * 20
        for patch in patches {
            let alignment = 1 << min(Int(patch.align), 30)
            cursor = (cursor + alignment - 1) & ~(alignment - 1)
            offsets.append(cursor)
            cursor += patch.data.count
        }

        var out = Data([0xCA, 0xFE, 0xBA, 0xBE])
        appendBE32(UInt32(patches.count), to: &out)
        for (index, patch) in patches.enumerated() {
            appendBE32(patch.cputype, to: &out)
            appendBE32(patch.cpusubtype, to: &out)
            appendBE32(UInt32(offsets[index]), to: &out)
            appendBE32(UInt32(patch.data.count), to: &out)
            appendBE32(patch.align, to: &out)
        }
        var written = 8 + patches.count * 20
        for (index, patch) in patches.enumerated() {
            while written < offsets[index] {
                out.append(0)
                written += 1
            }
            out.append(patch.data)
            written += patch.data.count
        }
        return out
    }

    /// Applies the container-level dylib preparation (both fat header
    /// flavours) and returns the patched bytes. 64-bit slices are
    /// converted in place; 32-bit slices are left alone.
    public static func makeDylib(_ data: Data) throws -> Data {
        let bytes = [UInt8](data)
        guard bytes.count >= 8 else { throw FatError.badLayout }
        let magic = readBE32(bytes, 0)
        guard magic == 0xCAFEBABE || magic == 0xCAFEBABF else {
            throw FatError.notFat
        }
        let entrySize = magic == 0xCAFEBABE ? 20 : 32
        let count = Int(readBE32(bytes, 4))
        guard count >= 1, count <= 32, 8 + count * entrySize <= bytes.count else {
            throw FatError.badLayout
        }

        var out = bytes
        for index in 0..<count {
            let base = 8 + index * entrySize
            let offset: Int
            let size: Int
            if entrySize == 20 {
                offset = Int(readBE32(bytes, base + 8))
                size = Int(readBE32(bytes, base + 12))
            } else {
                offset = Int(readBE64(bytes, base + 8))
                size = Int(readBE64(bytes, base + 16))
            }
            guard offset >= 0, size >= 0, offset <= bytes.count,
                size <= bytes.count - offset
            else {
                throw FatError.badLayout
            }
            // 32-bit slices cannot run anyway — leave them untouched.
            guard size >= 4, readLE32(bytes, offset) == 0xFEEDFACF else { continue }
            var slice = Array(out[offset..<(offset + size)])
            if try patchSlice(&slice) {
                for (i, byte) in slice.enumerated() {
                    out[offset + i] = byte
                }
            }
        }
        return Data(out)
    }

    /// Patches one thin 64-bit slice: `MH_EXECUTE` becomes `MH_DYLIB`,
    /// `__PAGEZERO` shrinks to one page at `0xFFFFC000`, and
    /// `@executable_path` becomes `@loader_path` in dylib load commands
    /// and rpaths. Returns whether anything changed.
    private static func patchSlice(_ slice: inout [UInt8]) throws -> Bool {
        guard slice.count >= 32, readLE32(slice, 0) == 0xFEEDFACF else {
            throw FatError.notSignable("not a 64-bit Mach-O")
        }
        let filetype = readLE32(slice, 12)
        if filetype == 6 { return false }  // already MH_DYLIB
        guard filetype == 2 else {
            throw FatError.notSignable("not an executable")
        }
        let ncmds = readLE32(slice, 16)
        let sizeofcmds = Int(readLE32(slice, 20))
        guard 32 + sizeofcmds <= slice.count else {
            throw FatError.badLayout
        }
        var cursor = 32
        let end = 32 + sizeofcmds
        for _ in 0..<ncmds {
            guard cursor + 8 <= end else { throw FatError.badLayout }
            let cmd = readLE32(slice, cursor)
            let size = Int(readLE32(slice, cursor + 4))
            guard size >= 8, cursor + size <= end else { throw FatError.badLayout }

            if cmd == 0x19, size >= 72,
                String(
                    decoding: slice[(cursor + 8)..<(cursor + 24)]
                        .prefix(while: { $0 != 0 }), as: UTF8.self) == "__PAGEZERO"
            {
                writeLE64(0xFFFFC000, to: &slice, at: cursor + 24)  // vmaddr
                writeLE64(0x4000, to: &slice, at: cursor + 32)  // vmsize
            } else if (cmd == 0x0C || cmd == (0x18 | 0x8000_0000)
                || cmd == (0x1F | 0x8000_0000) || cmd == 0x20),
                size >= 24
            {
                replaceExecutablePath(
                    &slice, command: cursor, size: size,
                    offsetField: 20)
            } else if cmd == (0x1C | 0x8000_0000), size >= 16 {
                replaceExecutablePath(
                    &slice, command: cursor, size: size,
                    offsetField: 8)
            }
            cursor += size
        }
        writeLE32(6, to: &slice, at: 12)  // MH_DYLIB
        return true
    }

    /// Rewrites a leading `@executable_path` to `@loader_path` inside
    /// the load command's string table.
    private static func replaceExecutablePath(
        _ slice: inout [UInt8],
        command: Int, size: Int,
        offsetField: Int
    ) {
        let stringOffset = Int(readLE32(slice, command + offsetField))
        guard stringOffset >= 0, stringOffset < size else { return }
        let start = command + stringOffset
        let limit = command + size
        guard start + 16 <= limit else { return }
        let prefix = [UInt8]("@executable_path".utf8)
        guard Array(slice[start..<(start + 16)]) == prefix else { return }

        var length = 0
        while start + length < limit, slice[start + length] != 0 {
            length += 1
        }
        guard length >= 16 else { return }
        let replacement = [UInt8]("@loader_path".utf8)
        for (index, byte) in replacement.enumerated() {
            slice[start + index] = byte
        }
        // Shift the remainder (including the terminator) left by four.
        let tailLength = length - 16 + 1
        for index in 0..<tailLength {
            slice[start + 12 + index] = slice[start + 16 + index]
        }
        for index in 0..<4 where start + length + index < limit {
            slice[start + length + index] = 0
        }
    }

    // MARK: - Byte helpers

    private static func readBE32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
        (UInt32(bytes[at]) << 24) | (UInt32(bytes[at + 1]) << 16)
            | (UInt32(bytes[at + 2]) << 8) | UInt32(bytes[at + 3])
    }

    private static func readBE64(_ bytes: [UInt8], _ at: Int) -> Int {
        (Int(readBE32(bytes, at)) << 32) | Int(readBE32(bytes, at + 4))
    }

    private static func readLE32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
        UInt32(bytes[at]) | (UInt32(bytes[at + 1]) << 8)
            | (UInt32(bytes[at + 2]) << 16) | (UInt32(bytes[at + 3]) << 24)
    }

    private static func writeLE32(
        _ value: UInt32, to bytes: inout [UInt8],
        at offset: Int
    ) {
        bytes[offset] = UInt8(truncatingIfNeeded: value)
        bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
        bytes[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
        bytes[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
    }

    private static func writeLE64(
        _ value: UInt64, to bytes: inout [UInt8],
        at offset: Int
    ) {
        for index in 0..<8 {
            bytes[offset + index] = UInt8(truncatingIfNeeded: value >> (8 * index))
        }
    }

    private static func appendBE32(_ value: UInt32, to data: inout Data) {
        data.append(UInt8(truncatingIfNeeded: value >> 24))
        data.append(UInt8(truncatingIfNeeded: value >> 16))
        data.append(UInt8(truncatingIfNeeded: value >> 8))
        data.append(UInt8(truncatingIfNeeded: value))
    }
}
