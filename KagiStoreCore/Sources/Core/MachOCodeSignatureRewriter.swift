// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Replaces existing LC_CODE_SIGNATURE payloads in thin or universal Mach-O images.
/// This transformation is deliberately capacity-preserving: it never guesses how to insert
/// load commands or move segment data. A slice without a valid preallocated signature region fails.
public enum MachOCodeSignatureRewriter {
    public enum RewriteError: Error, Equatable, Sendable {
        case malformedMachO
        case invalidFatArchitectureTable
        case overlappingFatSlices
        case unsupportedUniversalBinary
        case missingSignatureCommand
        case invalidSignatureRange
        case signatureDoesNotFit(existingCapacity: Int, required: Int)
    }

    public struct SignatureSlot: Equatable, Sendable {
        public let offset: Int
        public let capacity: Int
        public let is64Bit: Bool
    }

    private struct FatSlice {
        let offset: Int
        let size: Int
    }

    public static func signatureSlot(in macho: Data) throws -> SignatureSlot {
        let parsed = try parseThin(macho)
        return parsed.slot
    }

    public static func replacingSignature(in macho: Data, with signature: Data) throws -> Data {
        guard !signature.isEmpty else { throw RewriteError.invalidSignatureRange }
        return try rebuildingSignatures(in: macho) { _, _ in signature }
    }

    /// Creates a separate signature for every architecture slice. The callback receives only
    /// the thin slice and its signature slot, allowing each CodeDirectory to hash its own code.
    public static func rebuildingSignatures(
        in macho: Data,
        createSignature: (Data, SignatureSlot) throws -> Data
    ) throws -> Data {
        switch try fatSlices(in: macho) {
        case .none:
            let parsed = try parseThin(macho)
            let signature = try createSignature(macho, parsed.slot)
            return try replaceThin(macho, signature: signature, parsed: parsed)
        case .some(let slices):
            var result = macho
            for slice in slices {
                let end = slice.offset + slice.size
                let thin = Data(macho[slice.offset..<end])
                let parsed = try parseThin(thin)
                let signature = try createSignature(thin, parsed.slot)
                let rewritten = try replaceThin(thin, signature: signature, parsed: parsed)
                guard rewritten.count == slice.size else { throw RewriteError.invalidFatArchitectureTable }
                result.replaceSubrange(slice.offset..<end, with: rewritten)
            }
            return result
        }
    }

    private static func replaceThin(
        _ macho: Data,
        signature: Data,
        parsed: (slot: SignatureSlot, commandOffset: Int, littleEndian: Bool)
    ) throws -> Data {
        guard !signature.isEmpty else { throw RewriteError.invalidSignatureRange }
        guard signature.count <= parsed.slot.capacity else {
            throw RewriteError.signatureDoesNotFit(
                existingCapacity: parsed.slot.capacity,
                required: signature.count
            )
        }
        var result = macho
        let slotEnd = parsed.slot.offset + parsed.slot.capacity
        var replacement = signature
        replacement.append(Data(repeating: 0, count: parsed.slot.capacity - signature.count))
        result.replaceSubrange(parsed.slot.offset..<slotEnd, with: replacement)
        try writeUInt32(
            UInt32(signature.count),
            to: &result,
            at: parsed.commandOffset + 12,
            littleEndian: parsed.littleEndian
        )
        return result
    }

    private static func parseThin(
        _ data: Data
    ) throws -> (slot: SignatureSlot, commandOffset: Int, littleEndian: Bool) {
        guard data.count >= 4 else { throw RewriteError.malformedMachO }
        let magic = Array(data.prefix(4))
        let is64: Bool
        let little: Bool
        switch magic {
        case [0xcf, 0xfa, 0xed, 0xfe]: is64 = true; little = true
        case [0xfe, 0xed, 0xfa, 0xcf]: is64 = true; little = false
        case [0xce, 0xfa, 0xed, 0xfe]: is64 = false; little = true
        case [0xfe, 0xed, 0xfa, 0xce]: is64 = false; little = false
        default: throw RewriteError.malformedMachO
        }
        let headerSize = is64 ? 32 : 28
        guard data.count >= headerSize else { throw RewriteError.malformedMachO }
        let count = try int32(data, 16, little)
        let commandBytes = try int32(data, 20, little)
        let (commandsEnd, overflow) = headerSize.addingReportingOverflow(commandBytes)
        guard !overflow, commandsEnd <= data.count else { throw RewriteError.malformedMachO }

        var cursor = headerSize
        var found: (SignatureSlot, Int)?
        for _ in 0..<count {
            guard cursor <= commandsEnd - 8 else { throw RewriteError.malformedMachO }
            let command = try uint32(data, cursor, little)
            let size = try int32(data, cursor + 4, little)
            guard size >= 8, size <= commandsEnd - cursor else { throw RewriteError.malformedMachO }
            if command == 0x1d {
                guard size >= 16, found == nil else { throw RewriteError.malformedMachO }
                let offset = try int32(data, cursor + 8, little)
                let capacity = try int32(data, cursor + 12, little)
                let (end, rangeOverflow) = offset.addingReportingOverflow(capacity)
                guard !rangeOverflow, offset >= commandsEnd, end <= data.count else {
                    throw RewriteError.invalidSignatureRange
                }
                // After a valid SuperBlob is written, LC_CODE_SIGNATURE.datasize records its
                // declared length rather than the original zero-filled reservation. Recover the
                // tail reservation only for that case; an empty preallocated slot's zero padding
                // must not enlarge the capacity declared by its load command.
                let hasDeclaredSuperBlob: Bool
                if capacity >= 12 {
                    let magic = try uint32(data, offset, false)
                    let declaredLength = try uint32(data, offset + 4, false)
                    hasDeclaredSuperBlob = magic == 0xfade0cc0 && declaredLength == capacity
                } else {
                    hasDeclaredSuperBlob = false
                }
                let reservedCapacity: Int
                if hasDeclaredSuperBlob,
                   end < data.count,
                   data[end..<data.count].allSatisfy({ $0 == 0 }) {
                    reservedCapacity = data.count - offset
                } else {
                    reservedCapacity = capacity
                }
                found = (SignatureSlot(offset: offset, capacity: reservedCapacity, is64Bit: is64), cursor)
            }
            cursor += size
        }
        guard cursor == commandsEnd else { throw RewriteError.malformedMachO }
        guard let found else { throw RewriteError.missingSignatureCommand }
        return (found.0, found.1, little)
    }

    private static func fatSlices(in data: Data) throws -> [FatSlice]? {
        guard data.count >= 4 else { throw RewriteError.malformedMachO }
        let magic = Array(data.prefix(4))
        let little: Bool
        let is64: Bool
        switch magic {
        case [0xca, 0xfe, 0xba, 0xbe]: little = false; is64 = false
        case [0xbe, 0xba, 0xfe, 0xca]: little = true; is64 = false
        case [0xca, 0xfe, 0xba, 0xbf]: little = false; is64 = true
        case [0xbf, 0xba, 0xfe, 0xca]: little = true; is64 = true
        default: return nil
        }
        guard data.count >= 8 else { throw RewriteError.invalidFatArchitectureTable }
        let count = try int32(data, 4, little)
        let archSize = is64 ? 32 : 20
        let (tableBytes, multOverflow) = count.multipliedReportingOverflow(by: archSize)
        let (tableEnd, addOverflow) = 8.addingReportingOverflow(tableBytes)
        guard count > 0, !multOverflow, !addOverflow, tableEnd <= data.count else {
            throw RewriteError.invalidFatArchitectureTable
        }
        var slices: [FatSlice] = []
        slices.reserveCapacity(count)
        for index in 0..<count {
            let entry = 8 + index * archSize
            let offset: Int
            let size: Int
            if is64 {
                offset = try int64(data, entry + 8, little)
                size = try int64(data, entry + 16, little)
            } else {
                offset = try int32(data, entry + 8, little)
                size = try int32(data, entry + 12, little)
            }
            let (end, overflow) = offset.addingReportingOverflow(size)
            guard offset >= tableEnd, size > 0, !overflow, end <= data.count else {
                throw RewriteError.invalidFatArchitectureTable
            }
            slices.append(FatSlice(offset: offset, size: size))
        }
        let ordered = slices.sorted { $0.offset < $1.offset }
        for pair in zip(ordered, ordered.dropFirst()) where pair.0.offset + pair.0.size > pair.1.offset {
            throw RewriteError.overlappingFatSlices
        }
        return slices
    }

    private static func int32(_ data: Data, _ offset: Int, _ little: Bool) throws -> Int {
        let value = try uint32(data, offset, little)
        guard let result = Int(exactly: value) else { throw RewriteError.invalidFatArchitectureTable }
        return result
    }

    private static func int64(_ data: Data, _ offset: Int, _ little: Bool) throws -> Int {
        guard offset >= 0, offset <= data.count - 8 else { throw RewriteError.invalidFatArchitectureTable }
        let low = UInt64(try uint32(data, offset + (little ? 0 : 4), little))
        let high = UInt64(try uint32(data, offset + (little ? 4 : 0), little))
        let value = little ? low | (high << 32) : (low << 32) | high
        guard value <= UInt64(Int.max) else { throw RewriteError.invalidFatArchitectureTable }
        return Int(value)
    }

    private static func uint32(_ data: Data, _ offset: Int, _ little: Bool) throws -> UInt32 {
        guard offset >= 0, offset <= data.count - 4 else { throw RewriteError.malformedMachO }
        let bytes = (0..<4).map { data[data.index(data.startIndex, offsetBy: offset + $0)] }
        if little {
            return UInt32(bytes[0])
                | (UInt32(bytes[1]) << 8)
                | (UInt32(bytes[2]) << 16)
                | (UInt32(bytes[3]) << 24)
        }
        return (UInt32(bytes[0]) << 24)
            | (UInt32(bytes[1]) << 16)
            | (UInt32(bytes[2]) << 8)
            | UInt32(bytes[3])
    }

    private static func writeUInt32(
        _ value: UInt32,
        to data: inout Data,
        at offset: Int,
        littleEndian: Bool
    ) throws {
        guard offset >= 0, offset <= data.count - 4 else { throw RewriteError.malformedMachO }
        let bytes: [UInt8]
        if littleEndian {
            bytes = [
                UInt8(truncatingIfNeeded: value),
                UInt8(truncatingIfNeeded: value >> 8),
                UInt8(truncatingIfNeeded: value >> 16),
                UInt8(truncatingIfNeeded: value >> 24)
            ]
        } else {
            bytes = [
                UInt8(truncatingIfNeeded: value >> 24),
                UInt8(truncatingIfNeeded: value >> 16),
                UInt8(truncatingIfNeeded: value >> 8),
                UInt8(truncatingIfNeeded: value)
            ]
        }
        for (index, byte) in bytes.enumerated() {
            data[data.index(data.startIndex, offsetBy: offset + index)] = byte
        }
    }
}
