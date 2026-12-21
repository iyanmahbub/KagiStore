//
//  ZipArchiveReader.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// A read-only ZIP archive reader tuned for package inspection.
///
/// KagiStore reads IPA and TIPA packages — both plain ZIP files — to inspect
/// metadata, extract provisioning profiles, and unpack app bundles. The
/// reader parses the end-of-central-directory record, the central directory,
/// and local headers, then decompresses entries through `DeflateDecoder`.
///
/// Streaming boundary: `init(contentsOf:)` currently materializes the archive
/// as `Data`, and `extract` materializes each expanded member as `Data` before
/// writing it. Use only within explicit size budgets; large package import
/// must move to a file-backed, chunked reader/decoder before claiming bounded
/// memory or production-safe streaming behavior.
/// It supports the stored and deflated methods, ZIP64 directory records, and
/// verifies each entry's CRC-32 after extraction.
public struct ZipArchiveReader {
    public enum ZipError: Error, Equatable {
        case notAnArchive
        case truncated
        case unsupportedMethod(UInt16)
        case unsupportedFeature(String)
        case entryNotFound(String)
        case crcMismatch(entry: String, expected: UInt32, actual: UInt32)
        case insufficientDiskSpace(needed: Int64, available: Int64)
        case extractionLimitExceeded(limit: String, maximum: Int64, actual: Int64)
        case invalidExtractionLimits
        case cancelled
    }

    /// One member of the archive as described by the central directory.
    public struct Entry: Sendable {
        public let name: String
        public let compressedSize: Int64
        public let uncompressedSize: Int64
        public let crc32: UInt32
        /// 0 = stored, 8 = deflate; other methods are rejected on extraction.
        public let method: UInt16
        public let localHeaderOffset: Int64
        public let isDirectory: Bool
        /// Creator-recorded attributes; the high 16 bits hold the unix
        /// mode (file type and permissions) when present.
        public let externalAttributes: UInt32

        var isStored: Bool { method == 0 }
        /// Unix mode in the high half of the external attributes.
        public var unixMode: UInt32 { externalAttributes >> 16 }
        /// True when the creator recorded a symbolic link.
        public var isSymlink: Bool { unixMode & 0o170_000 == 0o120_000 }
        /// True when the recorded mode carries any execute bit.
        public var isExecutable: Bool { unixMode & 0o111 != 0 }
    }

    private let data: Data
    /// All entries, in central-directory order.
    private let entries: [Entry]

    public init(data: Data) throws {
        // Rebase indices so every offset calculation in this type can use
        // absolute integers, even when the caller hands us a slice.
        let normalized = Data(data)
        self.data = normalized
        self.entries = try Self.readCentralDirectory(in: normalized)
    }

    /// Convenience for reading a package from disk.
    public init(contentsOf url: URL) throws {
        try self.init(data: Data(contentsOf: url))
    }

    /// All entries, in central-directory order.
    public var allEntries: [Entry] { entries }

    /// First entry with the exact given name.
    public func entry(named name: String) -> Entry? {
        entries.first { $0.name == name }
    }

    /// All entries under a directory prefix, skipping the directory itself.
    public func entries(withPrefix prefix: String) -> [Entry] {
        entries.filter {
            $0.name.hasPrefix(prefix) && $0.name.count > prefix.count
                && !$0.isDirectory
        }
    }

    /// Extracts one entry, verifying its CRC-32 and enforcing a hard
    /// uncompressed-size limit before allocating decoder output.
    public func extract(
        _ entry: Entry,
        maximumUncompressedBytes: Int64 = ArchiveExtractionLimits.standard.maximumEntryBytes
    ) throws -> Data {
        guard !entry.isDirectory else { return Data() }
        guard maximumUncompressedBytes >= 0,
            entry.uncompressedSize >= 0,
            entry.compressedSize >= 0
        else {
            throw ZipError.invalidExtractionLimits
        }
        guard entry.uncompressedSize <= maximumUncompressedBytes else {
            throw ZipError.extractionLimitExceeded(
                limit: "entry bytes", maximum: maximumUncompressedBytes,
                actual: entry.uncompressedSize)
        }
        guard entry.uncompressedSize <= Int64(Int.max) else {
            throw ZipError.extractionLimitExceeded(
                limit: "platform address space", maximum: Int64(Int.max),
                actual: entry.uncompressedSize)
        }
        guard entry.method == 0 || entry.method == 8 || entry.method == 93 else {
            throw ZipError.unsupportedMethod(entry.method)
        }
        if entry.method == 0, entry.compressedSize != entry.uncompressedSize {
            throw ZipError.unsupportedFeature(
                "stored entry has inconsistent sizes: \(entry.name)")
        }

        let payload = try payloadData(for: entry)
        let plain: Data
        if entry.isStored {
            plain = payload
        } else if entry.method == 8 {
            plain = try DeflateDecoder.inflate(
                payload, expectedSize: Int(entry.uncompressedSize),
                maximumOutputBytes: Int(entry.uncompressedSize))
        } else {
            // Method 93: zstd.
            plain = try ZstdDecoder.decode(
                payload, maximumOutputBytes: Int(entry.uncompressedSize))
        }

        guard Int64(plain.count) == entry.uncompressedSize else {
            throw ZipError.unsupportedFeature(
                "Size mismatch for \(entry.name): expected \(entry.uncompressedSize), got \(plain.count)")
        }
        let actual = CRC32.checksum(plain)
        guard actual == entry.crc32 else {
            throw ZipError.crcMismatch(
                entry: entry.name, expected: entry.crc32,
                actual: actual)
        }
        return plain
    }

    /// Extracts an entry by name.
    public func extract(name: String) throws -> Data {
        guard let entry = entry(named: name) else {
            throw ZipError.entryNotFound(name)
        }
        return try extract(entry)
    }

    /// Extracts every entry under `prefix` into `directory`, preserving the
    /// relative layout. Resource use is bounded before the destination is
    /// created; callers may provide a cancellation check between entries.
    public func extract(
        prefix: String,
        to directory: URL,
        limits: ArchiveExtractionLimits = .standard,
        control: ArchiveExtractionControl? = nil,
        onEntryProgress: ((Int, Int) -> Void)? = nil,
        cancellationCheck: () throws -> Void = {}
    ) throws {
        guard limits.maximumEntryCount >= 0,
            limits.maximumEntryBytes >= 0,
            limits.maximumTotalBytes >= 0,
            limits.minimumFreeBytes >= 0
        else {
            throw ZipError.invalidExtractionLimits
        }

        let candidates = entries(withPrefix: prefix).filter { entry in
            let relative = String(entry.name.dropFirst(prefix.count))
            return !relative.isEmpty
                && relative != "__MACOSX"
                && !relative.hasPrefix("__MACOSX/")
                && !relative.contains("/__MACOSX/")
        }
        guard Int64(candidates.count) <= limits.maximumEntryCount else {
            throw ZipError.extractionLimitExceeded(
                limit: "entry count", maximum: limits.maximumEntryCount,
                actual: Int64(candidates.count))
        }

        var payload: Int64 = 0
        for entry in candidates where !entry.isDirectory {
            guard entry.uncompressedSize >= 0, entry.compressedSize >= 0 else {
                throw ZipError.unsupportedFeature(
                    "negative archive size for \(entry.name)")
            }
            guard entry.uncompressedSize <= limits.maximumEntryBytes else {
                throw ZipError.extractionLimitExceeded(
                    limit: "entry bytes", maximum: limits.maximumEntryBytes,
                    actual: entry.uncompressedSize)
            }
            let (total, overflow) = payload.addingReportingOverflow(entry.uncompressedSize)
            guard !overflow, total <= limits.maximumTotalBytes else {
                throw ZipError.extractionLimitExceeded(
                    limit: "total expanded bytes", maximum: limits.maximumTotalBytes,
                    actual: overflow ? Int64.max : total)
            }
            payload = total
        }

        // Preflight every path before creating output or writing a first file.
        for entry in candidates {
            let relative = String(entry.name.dropFirst(prefix.count))
            guard ArchivePathGuard.isSafe(relative) else {
                throw ZipError.unsupportedFeature(
                    "unsafe path in archive: \(entry.name)")
            }
        }

        let (withMargin, marginOverflow) = payload.addingReportingOverflow(payload / 2)
        let (needed, floorOverflow) = withMargin.addingReportingOverflow(64 * 1_048_576)
        guard !marginOverflow, !floorOverflow else {
            throw ZipError.extractionLimitExceeded(
                limit: "disk-space estimate", maximum: Int64.max,
                actual: Int64.max)
        }
        let manager = FileManager.default
        var capacityURL = directory
        while !manager.fileExists(atPath: capacityURL.path),
            capacityURL.deletingLastPathComponent().path != capacityURL.path
        {
            capacityURL.deleteLastPathComponent()
        }
        let available =
            ((try? capacityURL.resourceValues(
                forKeys: [.volumeAvailableCapacityForImportantUsageKey]
            ).volumeAvailableCapacityForImportantUsage) ?? Int64.max)
        // Some hosts report 0 for the important-usage key when the value
        // is unknown; treat that as unknown rather than instantly full.
        if available > 0, available < max(needed, limits.minimumFreeBytes) {
            throw ZipError.insufficientDiskSpace(
                needed: max(needed, limits.minimumFreeBytes), available: available)
        }

        try checkCancellation(control: control, cancellationCheck: cancellationCheck)
        if control != nil, manager.fileExists(atPath: directory.path) {
            throw ZipError.unsupportedFeature(
                "Cancellable extraction requires a new staging directory")
        }
        let ownsDestination = !manager.fileExists(atPath: directory.path)
        var extractionCompleted = false
        defer {
            if ownsDestination, !extractionCompleted {
                try? manager.removeItem(at: directory)
            }
        }
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        onEntryProgress?(0, candidates.count)
        var completedEntries = 0
        for entry in candidates {
            try checkCancellation(control: control, cancellationCheck: cancellationCheck)
            let relative = String(entry.name.dropFirst(prefix.count))
            let target = directory.appendingPathComponent(relative)
            if entry.isDirectory {
                try manager.createDirectory(at: target, withIntermediateDirectories: true)
            } else if entry.isSymlink {
                let body = try extract(
                    entry,
                    maximumUncompressedBytes: limits.maximumEntryBytes)
                let linkTarget = String(decoding: body, as: UTF8.self)
                guard Self.symlinkTarget(linkTarget, escapes: relative) == false else {
                    throw ZipError.unsupportedFeature(
                        "unsafe symlink target in archive: \(entry.name)")
                }
                try manager.createDirectory(
                    at: target.deletingLastPathComponent(),
                    withIntermediateDirectories: true)
                try? manager.removeItem(at: target)
                try manager.createSymbolicLink(
                    atPath: target.path,
                    withDestinationPath: linkTarget)
            } else {
                let body = try extract(
                    entry,
                    maximumUncompressedBytes: limits.maximumEntryBytes)
                try manager.createDirectory(
                    at: target.deletingLastPathComponent(),
                    withIntermediateDirectories: true)
                try body.write(to: target)
                if entry.unixMode != 0 {
                    let permissions: Int = entry.isExecutable ? 0o755 : 0o644
                    try? manager.setAttributes(
                        [.posixPermissions: permissions],
                        ofItemAtPath: target.path)
                }
            }
            completedEntries += 1
            onEntryProgress?(completedEntries, candidates.count)
        }
        extractionCompleted = true
    }

    private func checkCancellation(
        control: ArchiveExtractionControl?,
        cancellationCheck: () throws -> Void
    ) throws {
        do {
            try control?.waitUntilResumed()
        } catch is CancellationError {
            // A user-initiated pause/cancel remains standard cooperative
            // cancellation so async callers can handle it consistently.
            throw CancellationError()
        }
        do {
            try cancellationCheck()
        } catch is CancellationError {
            throw ZipError.cancelled
        }
    }

    /// A symlink target escapes when it is absolute or climbs out of the
    /// entry's own directory.
    static func symlinkTarget(_ target: String, escapes relative: String) -> Bool {
        guard !target.isEmpty else { return true }
        if target.hasPrefix("/") || target.hasPrefix("~") { return true }
        var depth = relative.split(separator: "/").count - 1
        for component in target.split(separator: "/") {
            if component == ".." {
                depth -= 1
                if depth < 0 { return true }
            } else if component != "." {
                depth += 1
            }
        }
        return false
    }

    // MARK: - Parsing

    private func payloadData(for entry: Entry) throws -> Data {
        let offset = Int(entry.localHeaderOffset)
        guard offset >= 0, offset + 30 <= data.count else { throw ZipError.truncated }

        let view = data
        func u16(_ at: Int) -> Int {
            Int(view[at]) | (Int(view[at + 1]) << 8)
        }
        func u32(_ at: Int) -> UInt32 {
            UInt32(view[at])
                | (UInt32(view[at + 1]) << 8)
                | (UInt32(view[at + 2]) << 16)
                | (UInt32(view[at + 3]) << 24)
        }

        guard u32(offset) == 0x0403_4b50 else { throw ZipError.notAnArchive }
        let nameLength = u16(offset + 26)
        let extraLength = u16(offset + 28)
        let payloadStart = offset + 30 + nameLength + extraLength
        let payloadEnd = payloadStart + Int(entry.compressedSize)
        guard payloadStart >= 0, payloadEnd <= data.count, payloadEnd >= payloadStart else {
            throw ZipError.truncated
        }
        return data.subdata(in: payloadStart..<payloadEnd)
    }

    private static func readCentralDirectory(in data: Data) throws -> [Entry] {
        guard data.count >= 22 else { throw ZipError.truncated }

        let eocdOffset = try findEndOfCentralDirectory(in: data)
        let u16: (Int) -> Int = { at in
            Int(data[at]) | (Int(data[at + 1]) << 8)
        }
        let u32: (Int) -> UInt32 = { at in
            UInt32(data[at])
                | (UInt32(data[at + 1]) << 8)
                | (UInt32(data[at + 2]) << 16)
                | (UInt32(data[at + 3]) << 24)
        }
        let u64: (Int) -> UInt64 = { at in
            var value: UInt64 = 0
            for shift in 0..<8 {
                value |= UInt64(data[at + shift]) << (8 * shift)
            }
            return value
        }

        var entryCount = Int(u16(eocdOffset + 10))
        var directorySize = UInt64(u32(eocdOffset + 12))
        var directoryOffset = UInt64(u32(eocdOffset + 16))

        // ZIP64: when any field saturates, read the real values from the
        // ZIP64 end-of-central-directory record referenced by its locator.
        if directoryOffset == 0xFFFF_FFFF || directorySize == 0xFFFF_FFFF
            || entryCount == 0xFFFF
        {
            guard let locatorOffset = findZip64Locator(in: data, before: eocdOffset),
                u32(locatorOffset) == 0x0706_4b50
            else {
                throw ZipError.unsupportedFeature("ZIP64 record missing")
            }
            let recordOffset = Int(u64(locatorOffset + 8))
            guard recordOffset >= 0, recordOffset + 56 <= data.count,
                u32(recordOffset) == 0x0606_4b50
            else {
                throw ZipError.truncated
            }
            entryCount = Int(u64(recordOffset + 32))
            directorySize = u64(recordOffset + 40)
            directoryOffset = u64(recordOffset + 48)
        }

        guard directoryOffset <= UInt64(Int.max),
            directoryOffset + directorySize <= UInt64(data.count)
        else {
            throw ZipError.truncated
        }

        var entries: [Entry] = []
        entries.reserveCapacity(entryCount)
        var cursor = Int(directoryOffset)
        let directoryEnd = cursor + Int(directorySize)

        while cursor + 46 <= directoryEnd {
            guard u32(cursor) == 0x0201_4b50 else { break }
            let flags = u16(cursor + 8)
            let method = UInt16(u16(cursor + 10))
            let crc = u32(cursor + 16)
            let compressedSize = UInt64(u32(cursor + 20))
            let uncompressedSize = UInt64(u32(cursor + 24))
            let nameLength = u16(cursor + 28)
            let extraLength = u16(cursor + 30)
            let commentLength = u16(cursor + 32)
            let localOffset = UInt64(u32(cursor + 42))
            let externalAttributes = u32(cursor + 38)

            let nameStart = cursor + 46
            guard nameStart + nameLength <= data.count else { throw ZipError.truncated }
            let nameData = data.subdata(in: nameStart..<(nameStart + nameLength))
            let name =
                String(data: nameData, encoding: .utf8)
                ?? String(decoding: nameData, as: UTF8.self)

            // Encrypted members are out of scope for on-device packages.
            if flags & 0x1 != 0 {
                throw ZipError.unsupportedFeature("Encrypted entry: \(name)")
            }

            // ZIP64 extended information replaces saturated 32-bit fields.
            var finalCompressed = Int64(bitPattern: compressedSize)
            var finalUncompressed = Int64(bitPattern: uncompressedSize)
            var finalLocalOffset = Int64(bitPattern: localOffset)
            if compressedSize == 0xFFFF_FFFF || uncompressedSize == 0xFFFF_FFFF
                || localOffset == 0xFFFF_FFFF
            {
                let extraStart = nameStart + nameLength
                if let (id, payload) = findExtraField(
                    in: data,
                    start: extraStart,
                    length: extraLength,
                    id: 0x0001)
                {
                    _ = id
                    var index = payload.startIndex
                    func readLE(_ count: Int) -> UInt64 {
                        var value: UInt64 = 0
                        for shift in 0..<count {
                            value |= UInt64(payload[index]) << (8 * shift)
                            index = payload.index(after: index)
                        }
                        return value
                    }
                    if uncompressedSize == 0xFFFF_FFFF {
                        finalUncompressed = Int64(bitPattern: readLE(8))
                    }
                    if compressedSize == 0xFFFF_FFFF {
                        finalCompressed = Int64(bitPattern: readLE(8))
                    }
                    if localOffset == 0xFFFF_FFFF {
                        finalLocalOffset = Int64(bitPattern: readLE(8))
                    }
                }
            }

            entries.append(
                Entry(
                    name: name,
                    compressedSize: finalCompressed,
                    uncompressedSize: finalUncompressed,
                    crc32: crc,
                    method: method,
                    localHeaderOffset: finalLocalOffset,
                    isDirectory: name.hasSuffix("/"),
                    externalAttributes: externalAttributes
                ))

            cursor = nameStart + nameLength + extraLength + commentLength
        }

        guard !entries.isEmpty else { throw ZipError.notAnArchive }
        return entries
    }

    /// Scans backwards for the end-of-central-directory signature.
    private static func findEndOfCentralDirectory(in data: Data) throws -> Int {
        let minimum = max(0, data.count - (22 + 0xFFFF))
        var index = data.count - 22
        while index >= minimum {
            if data[index] == 0x50 && data[index + 1] == 0x4b
                && data[index + 2] == 0x05 && data[index + 3] == 0x06
            {
                return index
            }
            index -= 1
        }
        throw ZipError.notAnArchive
    }

    /// Scans for the ZIP64 locator immediately before the EOCD record.
    private static func findZip64Locator(in data: Data, before eocdOffset: Int) -> Int? {
        let locatorSize = 20
        let candidate = eocdOffset - locatorSize
        guard candidate >= 0 else { return nil }
        if data[candidate] == 0x50 && data[candidate + 1] == 0x4b
            && data[candidate + 2] == 0x06 && data[candidate + 3] == 0x07
        {
            return candidate
        }
        return nil
    }

    /// Finds a field in a ZIP extra-field block by header id.
    private static func findExtraField(
        in data: Data, start: Int, length: Int,
        id: UInt16
    ) -> (UInt16, DataSlice)? {
        var cursor = start
        let end = start + length
        guard end <= data.count else { return nil }
        while cursor + 4 <= end {
            let fieldID = UInt16(data[cursor]) | (UInt16(data[cursor + 1]) << 8)
            let size = Int(data[cursor + 2]) | (Int(data[cursor + 3]) << 8)
            let payloadStart = cursor + 4
            let payloadEnd = payloadStart + size
            guard payloadEnd <= end else { return nil }
            if fieldID == id {
                return (fieldID, data[payloadStart..<payloadEnd])
            }
            cursor = payloadEnd
        }
        return nil
    }
}

/// A slice of the archive's backing store without copying.
typealias DataSlice = Data

extension ZipArchiveReader.ZipError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .insufficientDiskSpace(let needed, let available):
            let needMB = needed / 1_048_576
            let freeMB = available / 1_048_576
            return "Not enough free storage to unpack this package. "
                + "About \(needMB) MB is needed but only \(freeMB) MB "
                + "is free. Free up space and try again."
        default:
            return nil
        }
    }
}
