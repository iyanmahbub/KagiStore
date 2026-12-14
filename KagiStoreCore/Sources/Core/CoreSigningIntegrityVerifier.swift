// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation
import KagiStoreArchives

/// Verifies the signed bundle's CodeResources SHA-256 entries and Mach-O CodeDirectory page hashes.
public enum CoreSigningIntegrityVerifier {
    public enum VerificationError: Error, Equatable {
        case missingSignedBundle
        case missingCodeResources(String)
        case invalidCodeResources(String)
        case resourceHashMismatch(String)
        case missingCodeDirectory(String)
        case invalidCodeDirectory(String)
        case codeDirectoryHashMismatch(String)
    }

    public static func verifyIPA(at archiveURL: URL) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CoreVerify-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try ZipArchiveService.extractArchive(at: archiveURL, to: root)
        let fileManager = FileManager.default
        let bundleURLs = collectBundleURLs(in: root)
        guard !bundleURLs.isEmpty else { throw VerificationError.missingSignedBundle }
        var verifiedCodeDirectory = false
        for bundleURL in bundleURLs {
            let codeResourcesURL = bundleURL.appendingPathComponent("_CodeSignature/CodeResources")
            guard fileManager.fileExists(atPath: codeResourcesURL.path) else {
                throw VerificationError.missingCodeResources(bundleURL.lastPathComponent)
            }
            try await verifyCodeResources(at: codeResourcesURL, bundleURL: bundleURL)
            if let executable = try executableURL(in: bundleURL) {
                try verifyCodeDirectories(
                    at: executable,
                    bundleURL: bundleURL,
                    codeResourcesURL: codeResourcesURL
                )
                if bundleURL.pathExtension.lowercased() == "app" { verifiedCodeDirectory = true }
            }
        }
        guard verifiedCodeDirectory else {
            throw VerificationError.missingCodeDirectory("Main application executable was not found.")
        }
    }

    private static func collectBundleURLs(in rootURL: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var bundleURLs: [URL] = []
        for case let url as URL in enumerator {
            guard ["app", "appex", "framework"].contains(url.pathExtension.lowercased()) else { continue }
            bundleURLs.append(url)
        }
        return bundleURLs
    }

    private static func verifyCodeResources(at url: URL, bundleURL: URL) async throws {
        let plistData = try Data(contentsOf: url)
        guard let plist = try PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
              let files2 = plist["files2"] as? [String: Any] else {
            throw VerificationError.invalidCodeResources(url.path)
        }
        var digests: [String: String] = [:]
        for (path, value) in files2 {
            guard let dictionary = value as? [String: Any] else {
                throw VerificationError.invalidCodeResources(url.path)
            }
            if let hash = dictionary["hash2"] as? String, hash.hasPrefix("data:") {
                digests[path] = String(hash.dropFirst("data:".count))
            } else if let hash = dictionary["hash2"] as? Data {
                digests[path] = hash.base64EncodedString()
            } else if dictionary["cdhash"] == nil {
                throw VerificationError.invalidCodeResources(url.path)
            }
        }
        let paths = digests.keys.sorted()
        let calculated = try await CodeResourcesHasher.hashFiles(under: bundleURL, relativePaths: paths)
        for digest in calculated {
            guard let expected = digests[digest.relativePath], expected == digest.base64 else {
                throw VerificationError.resourceHashMismatch(digest.relativePath)
            }
        }
    }

    private static func executableURL(in bundleURL: URL) throws -> URL? {
        let infoURL = bundleURL.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let name = plist["CFBundleExecutable"] as? String,
              !name.isEmpty,
              !name.contains("/") else { return nil }
        return bundleURL.appendingPathComponent(name)
    }

    private static func verifyCodeDirectories(
        at executableURL: URL,
        bundleURL: URL,
        codeResourcesURL: URL
    ) throws {
        let data = try Data(contentsOf: executableURL, options: [.mappedIfSafe])
        let slices = try MachOSignatureSlices.slices(in: data)
        let specialFiles = [
            -1: bundleURL.appendingPathComponent("Info.plist"),
            -3: codeResourcesURL
        ]
        for slice in slices {
            try MachOSignatureSlices.verifyCodeDirectory(
                in: slice,
                name: executableURL.lastPathComponent,
                specialFiles: specialFiles
            )
        }
    }
}

private enum MachOSignatureSlices {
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

private enum MachOCodeDirectoryVerifier {
    static func verifyCodeDirectory(in data: Data, name: String, specialFiles: [Int: URL]) throws {
        let signatureRange = try embeddedSignatureRange(in: data, name: name)
        let blob = data.subdata(in: signatureRange)
        let codeDirectoryOffset = try codeDirectoryOffset(in: blob, name: name)
        try verifyCodeDirectoryBlob(
            blob,
            offset: codeDirectoryOffset,
            executable: data,
            specialFiles: specialFiles,
            name: name
        )
    }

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
        specialFiles: [Int: URL],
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
        specialFiles: [Int: URL],
        layout: CodeDirectoryLayout,
        name: String
    ) throws {
        let bytes = Array(blob)
        for (specialSlot, fileURL) in specialFiles {
            let hashSlot = -specialSlot
            guard hashSlot <= layout.specialSlots else {
                throw CoreSigningIntegrityVerifier.VerificationError.invalidCodeDirectory(
                    "CodeDirectory omits required special slot \(specialSlot): \(name)"
                )
            }
            let specialData = try Data(contentsOf: fileURL)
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
