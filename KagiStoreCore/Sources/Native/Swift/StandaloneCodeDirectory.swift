// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Deterministic SHA-256 CodeDirectory and embedded-signature helpers.
///
/// The generated CodeDirectory follows Apple's big-endian blob layout. The hash operation is
/// delegated to the existing CommonCrypto-backed native signer; no OpenSSL APIs are used here.
public struct StandaloneCodeDirectory: Sendable {
    public enum BuildError: Error, Equatable, Sendable {
        case invalidIdentifier
        case invalidPageSize
        case contentTooLarge
        case malformedSuperBlob
    }

    public struct Result: Sendable, Equatable {
        public let bytes: Data
        public let cdHash: Data
    }

    private let signer: NativeCodeSigner

    public init(signer: NativeCodeSigner = NativeCodeSigner()) {
        self.signer = signer
    }

    /// Special slot keys use Apple's slot numbers: Info.plist 1, requirements 2, entitlements 5.
    public func generate(
        executable: Data,
        identifier: String,
        specialSlotContents: [Int: Data] = [:],
        pageSize: Int = 4_096
    ) throws -> Result {
        guard !identifier.isEmpty, !identifier.utf8.contains(0) else { throw BuildError.invalidIdentifier }
        guard pageSize > 0, pageSize <= 1_048_576, pageSize.nonzeroBitCount == 1 else { throw BuildError.invalidPageSize }
        guard executable.count <= Int(UInt32.max) else { throw BuildError.contentTooLarge }
        let executableBytes = [UInt8](executable)
        let allowedSlots: Set<Int> = [1, 2, 3, 4, 5, 6, 7]
        guard specialSlotContents.keys.allSatisfy(allowedSlots.contains) else { throw BuildError.malformedSuperBlob }

        let specialCount = specialSlotContents.keys.max() ?? 0
        let codeCount = executableBytes.isEmpty ? 0 : (executableBytes.count + pageSize - 1) / pageSize
        var identifierBytes = Data(identifier.utf8)
        identifierBytes.append(0)
        let headerSize = 44
        let hashOffset = headerSize + identifierBytes.count + specialCount * 32
        let length = hashOffset + codeCount * 32
        guard length <= Int(UInt32.max), hashOffset <= Int(UInt32.max) else { throw BuildError.contentTooLarge }

        var blob = Data()
        blob.appendBE(UInt32(0xfade0c02))
        blob.appendBE(UInt32(length))
        blob.appendBE(UInt32(0x20000))
        blob.appendBE(UInt32(0))
        blob.appendBE(UInt32(hashOffset))
        blob.appendBE(UInt32(headerSize))
        blob.appendBE(UInt32(specialCount))
        blob.appendBE(UInt32(codeCount))
        blob.appendBE(UInt32(executable.count))
        blob.append(contentsOf: [32, 2, 0, UInt8(log2(Double(pageSize)))])
        blob.appendBE(UInt32(0))
        blob.append(identifierBytes)

        var specialHashes = [Data](repeating: Data(repeating: 0, count: 32), count: specialCount)
        for (slot, contents) in specialSlotContents {
            specialHashes[specialCount - slot] = try signer.sha256(contents)
        }
        for hash in specialHashes { blob.append(hash) }
        for page in 0..<codeCount {
            let start = page * pageSize
            let end = min(start + pageSize, executableBytes.count)
            blob.append(try signer.sha256(Data(executableBytes[start..<end])))
        }
        let cdHash = Data(try signer.sha256(blob).prefix(20))
        return Result(bytes: blob, cdHash: cdHash)
    }

    /// Builds an embedded-signature SuperBlob using deterministic slot ordering and validated lengths.
    public func assembleSuperBlob(codeDirectory: Data, requirements: Data? = nil,
                                  entitlements: Data? = nil, cms: Data? = nil) throws -> Data {
        var entries: [(UInt32, Data)] = [(0, codeDirectory)]
        if let requirements { entries.append((2, requirements)) }
        if let entitlements { entries.append((5, entitlements)) }
        if let cms { entries.append((0x10000, cms)) }
        entries.sort { $0.0 < $1.0 }
        let headerSize = 12 + entries.count * 8
        var total = headerSize
        for (_, data) in entries {
            guard data.count >= 8, data.count <= Int(UInt32.max) else { throw BuildError.malformedSuperBlob }
            total += data.count
        }
        guard total <= Int(UInt32.max) else { throw BuildError.contentTooLarge }
        var result = Data()
        result.appendBE(UInt32(0xfade0cc0))
        result.appendBE(UInt32(total))
        result.appendBE(UInt32(entries.count))
        var offset = headerSize
        for (slot, data) in entries {
            result.appendBE(slot)
            result.appendBE(UInt32(offset))
            offset += data.count
        }
        for (_, data) in entries { result.append(data) }
        try Self.validateSuperBlob(result)
        return result
    }

    /// Validates all index and blob bounds and optionally checks the CodeDirectory CDHash.
    public static func validateSuperBlob(_ data: Data, expectedCDHash: Data? = nil) throws {
        guard data.count >= 12, data.readBE32(at: 0) == 0xfade0cc0,
              Int(data.readBE32(at: 4)) == data.count else { throw BuildError.malformedSuperBlob }
        let count = Int(data.readBE32(at: 8))
        guard count > 0, count <= (data.count - 12) / 8 else { throw BuildError.malformedSuperBlob }
        var ranges: [Range<Int>] = []
        var codeDirectory: Data?
        for index in 0..<count {
            let entry = 12 + index * 8
            let slot = data.readBE32(at: entry)
            let offset = Int(data.readBE32(at: entry + 4))
            guard offset >= 12 + count * 8, offset <= data.count - 8 else { throw BuildError.malformedSuperBlob }
            let length = Int(data.readBE32(at: offset + 4))
            guard length >= 8, length <= data.count - offset else { throw BuildError.malformedSuperBlob }
            let range = offset..<(offset + length)
            guard ranges.allSatisfy({ !range.overlaps($0) }) else { throw BuildError.malformedSuperBlob }
            ranges.append(range)
            if slot == 0 {
                guard data.readBE32(at: offset) == 0xfade0c02 else { throw BuildError.malformedSuperBlob }
                codeDirectory = data.subdata(in: range)
            }
        }
        guard let codeDirectory else { throw BuildError.malformedSuperBlob }
        if let expectedCDHash {
            let actual = Data(try NativeCodeSigner().sha256(codeDirectory).prefix(20))
            guard actual == expectedCDHash else { throw BuildError.malformedSuperBlob }
        }
    }
}

private extension Data {
    mutating func appendBE(_ value: UInt32) {
        append(contentsOf: [
            UInt8(truncatingIfNeeded: value >> 24),
            UInt8(truncatingIfNeeded: value >> 16),
            UInt8(truncatingIfNeeded: value >> 8),
            UInt8(truncatingIfNeeded: value)
        ])
    }

    func readBE32(at offset: Int) -> UInt32 {
        (UInt32(self[offset]) << 24) | (UInt32(self[offset + 1]) << 16)
            | (UInt32(self[offset + 2]) << 8) | UInt32(self[offset + 3])
    }
}
