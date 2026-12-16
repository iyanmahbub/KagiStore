// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation

enum MachOCodeDirectoryVerifier {
    private static func embeddedSignatureRange(in data: Data, name: String) throws -> Range<Int> {
        let magic = Array(data.prefix(4))
        let isLittleEndian: Bool
        switch magic {
        case [0xCF, 0xFA, 0xED, 0xFE], [0xCE, 0xFA, 0xED, 0xFE]: isLittleEndian = true
        case [0xFE, 0xED, 0xFA, 0xCF], [0xFE, 0xED, 0xFA, 0xCE]: isLittleEndian = false
        default:
            throw CoreSigningIntegrityVerifier.VerificationError.invalidCodeDirectory(
                "Unsupported Mach-O format: \(name)"
            )
        }
        let is64Bit = magic == [0xCF, 0xFA, 0xED, 0xFE]
            || magic == [0xFE, 0xED, 0xFA, 0xCF]
        let headerSize = is64Bit ? 32 : 28
        let commandCount = Int(try read32(data, at: 16, bigEndian: !isLittleEndian))
        let commandBytes = Int(try read32(data, at: 20, bigEndian: !isLittleEndian))
        guard commandCount <= 100_000, headerSize + commandBytes <= data.count else {
            throw CoreSigningIntegrityVerifier.VerificationError.invalidCodeDirectory(
                "Invalid load command region: \(name)"
            )
        }
        var offset = headerSize
        for _ in 0..<commandCount {
            let command = try read32(data, at: offset, bigEndian: !isLittleEndian)
            let commandSize = Int(try read32(data, at: offset + 4, bigEndian: !isLittleEndian))
            guard commandSize >= 8, offset + commandSize <= headerSize + commandBytes else {
                throw CoreSigningIntegrityVerifier.VerificationError.invalidCodeDirectory(
                    "Malformed load command: \(name)"
                )
            }
            if command == 0x1D, commandSize >= 16 {
                let start = Int(try read32(data, at: offset + 8, bigEndian: !isLittleEndian))
                let size = Int(try read32(data, at: offset + 12, bigEndian: !isLittleEndian))
                guard size >= 12, start <= data.count, size <= data.count - start else {
                    throw CoreSigningIntegrityVerifier.VerificationError.missingCodeDirectory(name)
                }
                return start..<(start + size)
            }
            offset += commandSize
        }
        throw CoreSigningIntegrityVerifier.VerificationError.missingCodeDirectory(name)
    }

    private static func codeDirectoryOffset(in blob: Data, name: String) throws -> Int {
        let bytes = Array(blob)
        guard readBigEndian32(bytes, at: 0) == 0xFADE0CC0 else {
            throw CoreSigningIntegrityVerifier.VerificationError.invalidCodeDirectory(
                "Invalid embedded signature: \(name)"
            )
        }
        let count = Int(readBigEndian32(bytes, at: 8))
        guard count > 0, count <= 256, 12 + count * 8 <= bytes.count else {
            throw CoreSigningIntegrityVerifier.VerificationError.invalidCodeDirectory(
                "Invalid signature index: \(name)"
            )
        }
        for index in 0..<count {
            let entry = 12 + index * 8
            if readBigEndian32(bytes, at: entry) == 0 {
                return Int(readBigEndian32(bytes, at: entry + 4))
            }
        }
        throw CoreSigningIntegrityVerifier.VerificationError.missingCodeDirectory(name)
    }

    private struct CodeDirectoryLayout {
        let offset: Int
        let hashOffset: Int
        let specialSlots: Int
        let codeSlots: Int
        let codeLimit: UInt64
        let hashSize: Int
        let pageSize: Int
    }

    private static func verifyCodeDirectoryBlob(
        _ blob: Data,
        offset: Int,
        executable: Data,
        specialFiles: [Int: Data],
        name: String
    ) throws {
        let layout = try codeDirectoryLayout(
            blob,
            offset: offset,
            executableSize: executable.count,
            name: name
        )
        try verifyCodePageHashes(blob, executable: executable, layout: layout, name: name)
        try verifySpecialFileHashes(blob, specialFiles: specialFiles, layout: layout, name: name)
    }

    private struct CodeDirectoryFields {
        let length: Int
        let version: UInt32
        let hashOffset: Int
        let specialSlots: Int
        let codeSlots: Int
        let codeLimit32: UInt64
        let codeLimit64: UInt64?
        let hashSize: Int
        let hashType: UInt8
        let pageExponent: Int
    }

    private static func codeDirectoryLayout(
        _ blob: Data,
        offset: Int,
        executableSize: Int,
        name: String
    ) throws -> CodeDirectoryLayout {
        let bytes = Array(blob)
        guard offset >= 0, offset + 40 <= bytes.count,
              readBigEndian32(bytes, at: offset) == 0xFADE0C02 else {
            throw CoreSigningIntegrityVerifier.VerificationError.invalidCodeDirectory(
                "Malformed CodeDirectory: \(name)"
            )
        }
        let codeDirectoryLength = Int(readBigEndian32(bytes, at: offset + 4))
        let version = readBigEndian32(bytes, at: offset + 8)
        let codeLimit64 = version >= 0x20300 && codeDirectoryLength >= 64
            ? readBigEndian64(bytes, at: offset + 56)
            : nil
        let fields = CodeDirectoryFields(
            length: codeDirectoryLength,
            version: version,
            hashOffset: Int(readBigEndian32(bytes, at: offset + 16)),
            specialSlots: Int(readBigEndian32(bytes, at: offset + 24)),
            codeSlots: Int(readBigEndian32(bytes, at: offset + 28)),
            codeLimit32: UInt64(readBigEndian32(bytes, at: offset + 32)),
            codeLimit64: codeLimit64,
            hashSize: Int(bytes[offset + 36]),
            hashType: bytes[offset + 37],
            pageExponent: Int(bytes[offset + 39])
        )
        return try validatedCodeDirectoryLayout(
            fields,
            offset: offset,
            blobSize: bytes.count,
            executableSize: executableSize,
            name: name
        )
    }

    private static func validatedCodeDirectoryLayout(
        _ fields: CodeDirectoryFields,
        offset: Int,
        blobSize: Int,
        executableSize: Int,
        name: String
    ) throws -> CodeDirectoryLayout {
        guard fields.length >= 40, offset + fields.length <= blobSize,
              fields.hashSize > 0, fields.hashSize <= 32,
              fields.codeSlots > 0, fields.pageExponent <= 30 else {
            throw CoreSigningIntegrityVerifier.VerificationError.invalidCodeDirectory(
                "Invalid CodeDirectory bounds: \(name)"
            )
        }
        let codeLimit = fields.codeLimit32 == 0
            ? fields.codeLimit64 ?? fields.codeLimit32
            : fields.codeLimit32
        guard codeLimit <= UInt64(executableSize) else {
            throw CoreSigningIntegrityVerifier.VerificationError.invalidCodeDirectory(
                "CodeDirectory exceeds executable bounds: \(name)"
            )
        }
        let pageSize = fields.pageExponent == 0 ? max(1, Int(codeLimit)) : 1 << fields.pageExponent
        let expectedSlots = Int((codeLimit + UInt64(pageSize) - 1) / UInt64(pageSize))
        guard expectedSlots == fields.codeSlots,
              fields.hashOffset >= fields.specialSlots * fields.hashSize,
              fields.hashOffset + fields.codeSlots * fields.hashSize <= fields.length else {
            throw CoreSigningIntegrityVerifier.VerificationError.invalidCodeDirectory(
                "Inconsistent CodeDirectory page table: \(name)"
            )
        }
        guard fields.hashType == 2 || fields.hashType == 3 else {
            throw CoreSigningIntegrityVerifier.VerificationError.invalidCodeDirectory(
                "Unsupported CodeDirectory hash type \(fields.hashType): \(name)"
            )
        }
        return CodeDirectoryLayout(
            offset: offset,
            hashOffset: fields.hashOffset,
            specialSlots: fields.specialSlots,
            codeSlots: fields.codeSlots,
            codeLimit: codeLimit,
            hashSize: fields.hashSize,
            pageSize: pageSize
        )
    }

    private static func verifyCodePageHashes(
        _ blob: Data,
        executable: Data,
        layout: CodeDirectoryLayout,
        name: String
    ) throws {
        let bytes = Array(blob)
        for slot in 0..<layout.codeSlots {
            let start = slot * layout.pageSize
            let end = min(Int(layout.codeLimit), start + layout.pageSize)
            guard start < end else {
                throw CoreSigningIntegrityVerifier.VerificationError.invalidCodeDirectory(
                    "Empty CodeDirectory page: \(name)"
                )
            }
            let page = executable.subdata(in: start..<end)
            let digest = Data(SHA256.hash(data: page))
            let hashStart = layout.offset + layout.hashOffset + slot * layout.hashSize
            let expected = Data(bytes[hashStart..<(hashStart + layout.hashSize)])
            guard digest.prefix(layout.hashSize) == expected else {
                throw CoreSigningIntegrityVerifier.VerificationError.codeDirectoryHashMismatch(name)
            }
        }
    }

    private static func verifySpecialFileHashes(
        _ blob: Data,
        specialFiles: [Int: Data],
        layout: CodeDirectoryLayout,
        name: String
    ) throws {
        let bytes = Array(blob)
        for (specialSlot, specialData) in specialFiles {
            let hashSlot = -specialSlot
            guard hashSlot <= layout.specialSlots else {
                throw CoreSigningIntegrityVerifier.VerificationError.invalidCodeDirectory(
                    "CodeDirectory omits required special slot \(specialSlot): \(name)"
                )
            }
            let digest = Data(SHA256.hash(data: specialData))
            let hashStart = layout.offset + layout.hashOffset - hashSlot * layout.hashSize
            let expected = Data(bytes[hashStart..<(hashStart + layout.hashSize)])
            guard digest.prefix(layout.hashSize) == expected else {
                throw CoreSigningIntegrityVerifier.VerificationError.codeDirectoryHashMismatch(
                    "special slot \(specialSlot) for \(name)"
                )
            }
        }
    }

    private static func read32(_ data: Data, at offset: Int, bigEndian: Bool) throws -> UInt32 {
        guard offset >= 0, offset + 4 <= data.count else {
            throw CoreSigningIntegrityVerifier.VerificationError.invalidCodeDirectory(
                "Truncated Mach-O integer"
            )
        }
        let bytes = [UInt8](data[offset..<(offset + 4)])
        return bigEndian
            ? UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3])
            : UInt32(bytes[3]) << 24 | UInt32(bytes[2]) << 16 | UInt32(bytes[1]) << 8 | UInt32(bytes[0])
    }

    private static func read64(_ data: Data, at offset: Int, bigEndian: Bool) throws -> UInt64 {
        let high = UInt64(try read32(data, at: offset + (bigEndian ? 0 : 4), bigEndian: bigEndian))
        let low = UInt64(try read32(data, at: offset + (bigEndian ? 4 : 0), bigEndian: bigEndian))
        return high << 32 | low
    }

    private static func readBigEndian32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        guard offset >= 0, offset + 4 <= bytes.count else { return 0 }
        return UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16
            | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3])
    }

    private static func readBigEndian64(_ bytes: [UInt8], at offset: Int) -> UInt64 {
        UInt64(readBigEndian32(bytes, at: offset)) << 32 | UInt64(readBigEndian32(bytes, at: offset + 4))
    }
}

extension MachOCodeDirectoryVerifier {
    static func verifyEmbeddedEntitlements(
        in data: Data,
        expectedXML: Data,
        expectedDER: Data,
        name: String
    ) throws {
        let signatureRange = try embeddedSignatureRange(in: data, name: name)
        let superBlob = data.subdata(in: signatureRange)
        let bytes = Array(superBlob)
        let declaredLength = Int(readBigEndian32(bytes, at: 4))
        let count = Int(readBigEndian32(bytes, at: 8))
        guard readBigEndian32(bytes, at: 0) == 0xFADE0CC0,
              declaredLength >= 12,
              declaredLength <= bytes.count,
              count > 0,
              count <= 256,
              12 + count * 8 <= declaredLength else {
            throw CoreSigningIntegrityVerifier.VerificationError.invalidCodeDirectory(
                "Malformed embedded signature while reading entitlements: \(name)"
            )
        }

        var foundEntitlements = false
        var seenEntitlementSlots = Set<UInt32>()
        for index in 0..<count {
            let entry = 12 + index * 8
            let slot = readBigEndian32(bytes, at: entry)
            guard slot == 5 || slot == 7 else { continue }
            guard seenEntitlementSlots.insert(slot).inserted else {
                throw CoreSigningIntegrityVerifier.VerificationError.invalidCodeDirectory(
                    "Duplicate entitlement blob slot: \(name)"
                )
            }
            let offset = Int(readBigEndian32(bytes, at: entry + 4))
            guard offset >= 12 + count * 8, offset + 8 <= declaredLength else {
                throw CoreSigningIntegrityVerifier.VerificationError.invalidCodeDirectory(
                    "Invalid entitlement blob offset: \(name)"
                )
            }
            let magic = readBigEndian32(bytes, at: offset)
            let blobLength = Int(readBigEndian32(bytes, at: offset + 4))
            guard blobLength >= 8, blobLength <= declaredLength - offset else {
                throw CoreSigningIntegrityVerifier.VerificationError.invalidCodeDirectory(
                    "Invalid entitlement blob length: \(name)"
                )
            }
            let payload = superBlob.subdata(in: (offset + 8)..<(offset + blobLength))
            if slot == 5 {
                guard magic == 0xFADE7171,
                      propertyList(payload, equals: expectedXML) else {
                    throw CoreSigningIntegrityVerifier.VerificationError.invalidCodeDirectory(
                        "Embedded XML entitlements are not authorized for \(name)"
                    )
                }
            } else {
                guard magic == 0xFADE7172, payload == expectedDER else {
                    throw CoreSigningIntegrityVerifier.VerificationError.invalidCodeDirectory(
                        "Embedded DER entitlements are not authorized for \(name)"
                    )
                }
            }
            foundEntitlements = true
        }
        guard foundEntitlements else {
            throw CoreSigningIntegrityVerifier.VerificationError.invalidCodeDirectory(
                "Missing embedded entitlements: \(name)"
            )
        }
    }

    private static func propertyList(_ data: Data, equals expectedData: Data) -> Bool {
        guard let actualValue = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let expectedValue = try? PropertyListSerialization.propertyList(
                from: expectedData,
                options: [],
                format: nil
              ),
              let actual = actualValue as? NSObject,
              let expected = expectedValue as? NSObject else { return false }
        return actual.isEqual(expected)
    }

    static func verifyCodeDirectory(in data: Data, name: String, specialFiles: [Int: URL]) throws {
        let signatureRange = try embeddedSignatureRange(in: data, name: name)
        let blob = data.subdata(in: signatureRange)
        let codeDirectoryOffset = try codeDirectoryOffset(in: blob, name: name)
        var specialFileData = try specialFiles.mapValues { try Data(contentsOf: $0) }
        for (slot, entitlementBlob) in try embeddedEntitlementBlobs(in: data, name: name) {
            specialFileData[slot] = entitlementBlob
        }
        try verifyCodeDirectoryBlob(
            blob,
            offset: codeDirectoryOffset,
            executable: data,
            specialFiles: specialFileData,
            name: name
        )
    }

    private static func embeddedEntitlementBlobs(in data: Data, name: String) throws -> [Int: Data] {
        let signatureRange = try embeddedSignatureRange(in: data, name: name)
        let signature = data.subdata(in: signatureRange)
        let bytes = Array(signature)
        let declaredLength = Int(readBigEndian32(bytes, at: 4))
        let count = Int(readBigEndian32(bytes, at: 8))
        guard readBigEndian32(bytes, at: 0) == 0xFADE0CC0,
              declaredLength >= 12,
              declaredLength <= bytes.count,
              count > 0,
              count <= 256,
              12 + count * 8 <= declaredLength else {
            throw CoreSigningIntegrityVerifier.VerificationError.invalidCodeDirectory(
                "Malformed signature while verifying entitlement hashes: \(name)"
            )
        }
        var blobs: [Int: Data] = [:]
        for index in 0..<count {
            let entry = 12 + index * 8
            let slot = readBigEndian32(bytes, at: entry)
            guard slot == 5 || slot == 7 else { continue }
            let offset = Int(readBigEndian32(bytes, at: entry + 4))
            guard offset >= 12 + count * 8, offset + 8 <= declaredLength else {
                throw CoreSigningIntegrityVerifier.VerificationError.invalidCodeDirectory(
                    "Invalid entitlement blob offset: \(name)"
                )
            }
            let magic = readBigEndian32(bytes, at: offset)
            let length = Int(readBigEndian32(bytes, at: offset + 4))
            guard length >= 8, length <= declaredLength - offset,
                  (slot == 5 && magic == 0xFADE7171) || (slot == 7 && magic == 0xFADE7172) else {
                throw CoreSigningIntegrityVerifier.VerificationError.invalidCodeDirectory(
                    "Invalid entitlement blob: \(name)"
                )
            }
            let hashSlot = slot == 5 ? -5 : -7
            guard blobs[hashSlot] == nil else {
                throw CoreSigningIntegrityVerifier.VerificationError.invalidCodeDirectory(
                    "Duplicate entitlement blob slot: \(name)"
                )
            }
            blobs[hashSlot] = signature.subdata(in: offset..<(offset + length))
        }
        return blobs
    }

}
