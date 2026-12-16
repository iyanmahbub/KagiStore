// Copyright (c) KagiStore. All rights reserved.

import Foundation

enum MachOSignatureSlices {
    static func slices(in data: Data) throws -> [Data] {
        let bytes = Array(data)
        guard bytes.count >= 4 else {
            throw CoreSigningIntegrityVerifier.VerificationError.invalidCodeDirectory("Short Mach-O header")
        }
        let magic = Array(bytes.prefix(4))
        if magic == [0xCA, 0xFE, 0xBA, 0xBE] || magic == [0xCA, 0xFE, 0xBA, 0xBF] {
            return try fatSlices(data, bigEndian: true, is64Bit: magic[3] == 0xBF)
        }
        if magic == [0xBE, 0xBA, 0xFE, 0xCA] || magic == [0xBF, 0xBA, 0xFE, 0xCA] {
            return try fatSlices(data, bigEndian: false, is64Bit: magic[0] == 0xBF)
        }
        return [data]
    }

    private static func fatSlices(_ data: Data, bigEndian: Bool, is64Bit: Bool) throws -> [Data] {
        let count = Int(try read32(data, at: 4, bigEndian: bigEndian))
        guard count > 0, count <= 64 else {
            throw CoreSigningIntegrityVerifier.VerificationError.invalidCodeDirectory("Invalid fat Mach-O slice count")
        }
        let recordSize = is64Bit ? 32 : 20
        var slices: [Data] = []
        for index in 0..<count {
            let record = 8 + index * recordSize
            let offset: UInt64
            let size: UInt64
            if is64Bit {
                offset = try read64(data, at: record + 8, bigEndian: bigEndian)
                size = try read64(data, at: record + 16, bigEndian: bigEndian)
            } else {
                offset = UInt64(try read32(data, at: record + 8, bigEndian: bigEndian))
                size = UInt64(try read32(data, at: record + 12, bigEndian: bigEndian))
            }
            guard offset <= UInt64(data.count), size <= UInt64(data.count) - offset else {
                throw CoreSigningIntegrityVerifier.VerificationError.invalidCodeDirectory(
                    "Fat Mach-O slice exceeds file bounds"
                )
            }
            slices.append(data.subdata(in: Int(offset)..<Int(offset + size)))
        }
        return slices
    }

    static func verifyCodeDirectory(in data: Data, name: String, specialFiles: [Int: URL]) throws {
        try MachOCodeDirectoryVerifier.verifyCodeDirectory(
            in: data,
            name: name,
            specialFiles: specialFiles
        )
    }

    private static func read32(_ data: Data, at offset: Int, bigEndian: Bool) throws -> UInt32 {
        guard offset >= 0, offset + 4 <= data.count else {
            throw CoreSigningIntegrityVerifier.VerificationError.invalidCodeDirectory("Truncated fat header")
        }
        let bytes = [UInt8](data[offset..<(offset + 4)])
        return bigEndian
            ? UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3])
            : UInt32(bytes[3]) << 24 | UInt32(bytes[2]) << 16 | UInt32(bytes[1]) << 8 | UInt32(bytes[0])
    }

    private static func read64(_ data: Data, at offset: Int, bigEndian: Bool) throws -> UInt64 {
        let first = offset + (bigEndian ? 0 : 4)
        let second = offset + (bigEndian ? 4 : 0)
        return UInt64(try read32(data, at: first, bigEndian: bigEndian)) << 32
            | UInt64(try read32(data, at: second, bigEndian: bigEndian))
    }
}
