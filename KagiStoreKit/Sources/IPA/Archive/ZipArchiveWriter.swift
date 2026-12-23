//
//  ZipArchiveWriter.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CCompression
import Foundation

private let archiveWriterCancellationCallback: @convention(c) (UnsafeMutableRawPointer?) -> Int32 = {
    context in
    guard let context else { return 0 }
    let control = Unmanaged<ArchiveExtractionControl>.fromOpaque(context).takeUnretainedValue()
    do {
        try control.waitUntilResumed()
        return 0
    } catch {
        return 1
    }
}

/// Builds ZIP archives for signing and backup workflows. `addDirectory` keeps
/// regular-file contents on disk and `write(to:)` streams them to the output;
/// it does not retain or serialize a whole app bundle as one `Data` value.
public struct ZipArchiveWriter {
    public enum WriterError: Error {
        case duplicateEntry(String)
        case entryTooLarge(String)
        case unsafePath(String)
        case changedWhileWriting(String)
        case compressionFailed(String)
        case tooManyEntries
    }

    private struct Item {
        let name: String
        let data: Data?
        let sourceURL: URL?
        let crc32: UInt32
        let compressedData: Data?
        let compressedSize: UInt64
        let uncompressedSize: UInt64
        let usesDeflate: Bool
        let modificationDate: Date
        let unixMode: UInt32
    }

    private struct CompressedFile {
        let url: URL
        let size: UInt64
    }

    private struct CentralRecord {
        let item: Item
        let compressedSize: UInt64
        let usesDeflate: Bool
        let localOffset: UInt64
    }

    private var items: [Item] = []
    private var names = Set<String>()
    private var totalPathBytes = 0

    public init() {}

    /// Adds an in-memory member. Prefer `addFile(path:sourceURL:)` for package
    /// files so large payloads remain file-backed during archive creation.
    public mutating func addFile(
        path: String,
        data: Data,
        modificationDate: Date = Date(),
        executable: Bool = false
    ) throws {
        let normalized = try reservePath(path, allowDirectory: true)
        let deflated = DeflateEncoder.compress(data)
        let useDeflate = deflated.count < data.count
        let mode: UInt32 = 0o100_000 | (executable ? 0o755 : 0o644)
        items.append(
            Item(
                name: normalized,
                data: useDeflate ? nil : data,
                sourceURL: nil,
                crc32: CRC32.checksum(data),
                compressedData: useDeflate ? deflated : nil,
                compressedSize: UInt64(useDeflate ? deflated.count : data.count),
                uncompressedSize: UInt64(data.count),
                usesDeflate: useDeflate,
                modificationDate: modificationDate,
                unixMode: mode))
    }

    /// Adds a regular file without loading its contents into memory. The
    /// source is CRC-checked both when registered and as it is copied, so a
    /// file changed during signing aborts rather than producing a bad IPA.
    public mutating func addFile(
        path: String,
        sourceURL: URL,
        modificationDate: Date? = nil,
        executable: Bool = false
    ) throws {
        let normalized = try reservePath(path)
        do {
            guard sourceURL.isFileURL else { throw WriterError.unsafePath(path) }
            let values = try sourceURL.resourceValues(forKeys: [
                .isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey,
            ])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw WriterError.unsafePath(sourceURL.lastPathComponent)
            }
            let (checksum, size) = try Self.checksumAndSize(of: sourceURL)
            let mode = Self.posixMode(at: sourceURL, executable: executable)
            items.append(
                Item(
                    name: normalized,
                    data: nil,
                    sourceURL: sourceURL,
                    crc32: checksum,
                    compressedData: nil,
                    compressedSize: size,
                    uncompressedSize: size,
                    usesDeflate: false,
                    modificationDate: modificationDate ?? values.contentModificationDate ?? Date(),
                    unixMode: mode))
        } catch {
            releasePath(normalized)
            throw error
        }
    }

    /// Adds a symbolic link as a ZIP Unix symlink. Absolute targets and
    /// targets that resolve outside the link's containing directory are refused.
    public mutating func addSymlink(
        path: String,
        target: String,
        modificationDate: Date = Date()
    ) throws {
        let normalized = try reservePath(path)
        guard Self.safeSymlinkTarget(target, relativePath: normalized) else {
            releasePath(normalized)
            throw WriterError.unsafePath(normalized)
        }
        let body = Data(target.utf8)
        items.append(
            Item(
                name: normalized,
                data: body,
                sourceURL: nil,
                crc32: CRC32.checksum(body),
                compressedData: nil,
                compressedSize: UInt64(body.count),
                uncompressedSize: UInt64(body.count),
                usesDeflate: false,
                modificationDate: modificationDate,
                unixMode: 0o120_777))
    }

    /// Adds all regular files and safe relative symlinks under `directory`.
    /// File payloads remain file-backed; directories are implicit.
    public mutating func addDirectory(_ directory: URL) throws {
        let manager = FileManager.default
        let rootURL = directory.standardizedFileURL
        let root = rootURL.path
        guard manager.fileExists(atPath: root) else { return }
        let rootValues = try rootURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard rootValues.isDirectory == true, rootValues.isSymbolicLink != true,
            let enumerator = manager.enumerator(
                at: directory,
                includingPropertiesForKeys: [
                    .isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey,
                ])
        else {
            return
        }
        for case let url as URL in enumerator {
            let fullPath = url.standardizedFileURL.path
            guard fullPath.hasPrefix(root + "/") else { throw WriterError.unsafePath(fullPath) }
            let relative = String(fullPath.dropFirst(root.count + 1))
            guard !relative.isEmpty else { continue }
            let linkValues = try url.resourceValues(forKeys: [.isSymbolicLinkKey])
            if linkValues.isSymbolicLink == true {
                let linkMetadata = try url.resourceValues(forKeys: [.contentModificationDateKey])
                let linkTarget = try manager.destinationOfSymbolicLink(atPath: url.path)
                try addSymlink(
                    path: relative,
                    target: linkTarget,
                    modificationDate: linkMetadata.contentModificationDate ?? Date())
            } else {
                let values = try url.resourceValues(forKeys: [
                    .isDirectoryKey, .contentModificationDateKey,
                ])
                if values.isDirectory != true {
                    let attributes = try? manager.attributesOfItem(atPath: url.path)
                    let permissions = (attributes?[.posixPermissions] as? Int) ?? 0o644
                    try addFile(
                        path: relative,
                        sourceURL: url,
                        modificationDate: values.contentModificationDate,
                        executable: permissions & 0o111 != 0)
                }
            }
        }
    }

    /// Number of members staged for output.
    public var count: Int { items.count }

    /// Compatibility convenience for small archives and tests. This API
    /// necessarily materializes the final ZIP in memory; production package
    /// signing uses `write(to:)` instead.
    public func serialized(control: ArchiveExtractionControl? = nil) throws -> Data {
        let temporaryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiStore-ZIP-\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: temporaryURL) }
        try write(to: temporaryURL, control: control)
        return try Data(contentsOf: temporaryURL)
    }

    /// Streams ZIP local records and file payloads to a temporary file, then
    /// atomically replaces the destination. Supports ZIP64 sizes, offsets,
    /// and entry counts.
    public func write(
        to url: URL,
        control: ArchiveExtractionControl? = nil
    ) throws {
        guard url.isFileURL else { throw WriterError.unsafePath(url.absoluteString) }
        guard items.count <= 250_000 else { throw WriterError.tooManyEntries }
        let nameBytes = items.map { Data($0.name.utf8) }
        guard nameBytes.allSatisfy({ $0.count <= Int(UInt16.max) }) else {
            throw WriterError.entryTooLarge("ZIP member path")
        }
        let manager = FileManager.default
        try manager.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        let temporaryURL = url.deletingLastPathComponent()
            .appendingPathComponent(".kagistore-zip-\(UUID().uuidString).tmp")
        guard manager.createFile(
            atPath: temporaryURL.path,
            contents: nil,
            attributes: [.posixPermissions: 0o600])
        else {
            throw CocoaError(.fileWriteUnknown)
        }
        var completed = false
        defer { if !completed { try? manager.removeItem(at: temporaryURL) } }
        let output = try FileHandle(forWritingTo: temporaryURL)
        defer { try? output.close() }

        var centralRecords: [CentralRecord] = []
        centralRecords.reserveCapacity(items.count)
        for (index, item) in items.enumerated() {
            try control?.waitUntilResumed()
            let compressedFile = try Self.compressSourceIfSmaller(item, control: control)
            defer {
                if let url = compressedFile?.url { try? manager.removeItem(at: url) }
            }
            try control?.waitUntilResumed()
            let compressedSize = compressedFile?.size ?? item.compressedSize
            let usesDeflate = item.usesDeflate || compressedFile != nil
            let offset = output.offsetInFile
            let zip64Sizes = compressedSize >= UInt64(UInt32.max)
                || item.uncompressedSize >= UInt64(UInt32.max)
            var localZIP64Values: [UInt64] = []
            if item.uncompressedSize >= UInt64(UInt32.max) {
                localZIP64Values.append(item.uncompressedSize)
            }
            if compressedSize >= UInt64(UInt32.max) {
                localZIP64Values.append(compressedSize)
            }
            let extra = zip64Sizes ? Self.zip64Extra(localZIP64Values) : Data()
            let (dosTime, dosDate) = Self.dosTimestamp(item.modificationDate)
            var header = Data()
            header.appendUInt32(0x0403_4b50)
            header.appendUInt16(zip64Sizes ? 45 : 20)
            header.appendUInt16(0x0800)  // UTF-8 member names and symlink targets
            header.appendUInt16(usesDeflate ? 8 : 0)
            header.appendUInt16(dosTime)
            header.appendUInt16(dosDate)
            header.appendUInt32(item.crc32)
            header.appendUInt32(zip64Sizes ? UInt32.max : UInt32(compressedSize))
            header.appendUInt32(zip64Sizes ? UInt32.max : UInt32(item.uncompressedSize))
            header.appendUInt16(UInt16(nameBytes[index].count))
            header.appendUInt16(UInt16(extra.count))
            header.append(nameBytes[index])
            header.append(extra)
            try output.write(contentsOf: header)
            try Self.writePayload(
                item,
                compressedFile: compressedFile,
                control: control,
                to: output)
            centralRecords.append(
                CentralRecord(
                    item: item,
                    compressedSize: compressedSize,
                    usesDeflate: usesDeflate,
                    localOffset: offset))
        }

        let centralOffset = output.offsetInFile
        for record in centralRecords {
            try control?.waitUntilResumed()
            let item = record.item
            let needsUncompressed64 = item.uncompressedSize >= UInt64(UInt32.max)
            let needsCompressed64 = record.compressedSize >= UInt64(UInt32.max)
            let needsOffset64 = record.localOffset >= UInt64(UInt32.max)
            var extraValues: [UInt64] = []
            if needsUncompressed64 { extraValues.append(item.uncompressedSize) }
            if needsCompressed64 { extraValues.append(record.compressedSize) }
            if needsOffset64 { extraValues.append(record.localOffset) }
            let extra = extraValues.isEmpty ? Data() : Self.zip64Extra(extraValues)
            let (dosTime, dosDate) = Self.dosTimestamp(item.modificationDate)
            var central = Data()
            central.appendUInt32(0x0201_4b50)
            central.appendUInt16(0x0314)  // Unix host, ZIP 2.0
            central.appendUInt16(extraValues.isEmpty ? 20 : 45)
            central.appendUInt16(0x0800)
            central.appendUInt16(record.usesDeflate ? 8 : 0)
            central.appendUInt16(dosTime)
            central.appendUInt16(dosDate)
            central.appendUInt32(item.crc32)
            central.appendUInt32(needsCompressed64 ? UInt32.max : UInt32(record.compressedSize))
            central.appendUInt32(needsUncompressed64 ? UInt32.max : UInt32(item.uncompressedSize))
            central.appendUInt16(UInt16(item.name.utf8.count))
            central.appendUInt16(UInt16(extra.count))
            central.appendUInt16(0)
            central.appendUInt16(0)
            central.appendUInt16(0)
            central.appendUInt32(item.unixMode << 16)
            central.appendUInt32(needsOffset64 ? UInt32.max : UInt32(record.localOffset))
            central.append(Data(item.name.utf8))
            central.append(extra)
            try output.write(contentsOf: central)
        }
        let centralSize = output.offsetInFile - centralOffset
        let needsZip64Directory =
            centralRecords.count >= Int(UInt16.max)
            || centralSize >= UInt64(UInt32.max)
            || centralOffset >= UInt64(UInt32.max)
            || centralRecords.contains {
                $0.compressedSize >= UInt64(UInt32.max)
                    || $0.item.uncompressedSize >= UInt64(UInt32.max)
                    || $0.localOffset >= UInt64(UInt32.max)
            }
        if needsZip64Directory {
            let zip64EndOffset = output.offsetInFile
            var end64 = Data()
            end64.appendUInt32(0x0606_4b50)
            end64.appendUInt64(44)
            end64.appendUInt16(45)
            end64.appendUInt16(45)
            end64.appendUInt32(0)
            end64.appendUInt32(0)
            end64.appendUInt64(UInt64(centralRecords.count))
            end64.appendUInt64(UInt64(centralRecords.count))
            end64.appendUInt64(centralSize)
            end64.appendUInt64(centralOffset)
            try output.write(contentsOf: end64)

            var locator = Data()
            locator.appendUInt32(0x0706_4b50)
            locator.appendUInt32(0)
            locator.appendUInt64(zip64EndOffset)
            locator.appendUInt32(1)
            try output.write(contentsOf: locator)
        }

        var end = Data()
        end.appendUInt32(0x0605_4b50)
        end.appendUInt16(0)
        end.appendUInt16(0)
        let count16 = needsZip64Directory ? UInt16.max : UInt16(centralRecords.count)
        end.appendUInt16(count16)
        end.appendUInt16(count16)
        end.appendUInt32(needsZip64Directory ? UInt32.max : UInt32(centralSize))
        end.appendUInt32(needsZip64Directory ? UInt32.max : UInt32(centralOffset))
        end.appendUInt16(0)
        try output.write(contentsOf: end)
        try control?.waitUntilResumed()
        try output.synchronize()
        try output.close()
        try control?.waitUntilResumed()

        if manager.fileExists(atPath: url.path) {
            _ = try manager.replaceItemAt(url, withItemAt: temporaryURL)
        } else {
            try manager.moveItem(at: temporaryURL, to: url)
        }
        completed = true
    }

    private mutating func reservePath(
        _ path: String,
        allowDirectory: Bool = false
    ) throws -> String {
        let normalized = path
        guard ArchivePathGuard.isSafe(normalized),
            (allowDirectory || !normalized.hasSuffix("/")), !normalized.contains("//")
        else { throw WriterError.unsafePath(path) }
        let key = Self.canonicalPathKey(normalized)
        guard names.insert(key).inserted else { throw WriterError.duplicateEntry(normalized) }
        let count = normalized.utf8.count
        guard count <= 64 * 1024 * 1024 - totalPathBytes else {
            names.remove(key)
            throw WriterError.tooManyEntries
        }
        totalPathBytes += count
        return normalized
    }

    private mutating func releasePath(_ path: String) {
        names.remove(Self.canonicalPathKey(path))
        totalPathBytes -= path.utf8.count
    }

    private static func compressSourceIfSmaller(
        _ item: Item,
        control: ArchiveExtractionControl?
    ) throws -> CompressedFile? {
        guard let sourceURL = item.sourceURL else { return nil }
        let manager = FileManager.default
        let compressedURL = manager.temporaryDirectory
            .appendingPathComponent("kagistore-deflate-\(UUID().uuidString).tmp")
        guard manager.createFile(
            atPath: compressedURL.path,
            contents: nil,
            attributes: [.posixPermissions: 0o600])
        else {
            throw WriterError.compressionFailed(item.name)
        }
        var keepCompressedFile = false
        defer {
            if !keepCompressedFile { try? manager.removeItem(at: compressedURL) }
        }

        let input = try FileHandle(forReadingFrom: sourceURL)
        defer { try? input.close() }
        let compressed = try FileHandle(forWritingTo: compressedURL)
        defer { try? compressed.close() }
        var compressedSize: UInt64 = 0
        var compressedCRC: UInt32 = 0
        let callback: (@convention(c) (UnsafeMutableRawPointer?) -> Int32)? =
            control == nil ? nil : archiveWriterCancellationCallback
        let context = control.map { Unmanaged.passUnretained($0).toOpaque() }
        let result = kagi_compression_encode_raw_fd_region(
            input.fileDescriptor,
            0,
            item.uncompressedSize,
            compressed.fileDescriptor,
            callback,
            context,
            &compressedSize,
            &compressedCRC)
        if result == -4 { throw CancellationError() }
        guard result == 0 else { throw WriterError.compressionFailed(item.name) }
        try compressed.synchronize()
        guard compressedCRC == item.crc32 else {
            throw WriterError.changedWhileWriting(item.name)
        }
        guard compressedSize < item.uncompressedSize else { return nil }
        keepCompressedFile = true
        return CompressedFile(url: compressedURL, size: compressedSize)
    }

    private static func writePayload(
        _ item: Item,
        compressedFile: CompressedFile?,
        control: ArchiveExtractionControl?,
        to output: FileHandle
    ) throws {
        if let compressedFile {
            let input = try FileHandle(forReadingFrom: compressedFile.url)
            defer { try? input.close() }
            var copied: UInt64 = 0
            while true {
                try control?.waitUntilResumed()
                guard let chunk = try input.read(upToCount: 64 * 1024), !chunk.isEmpty else { break }
                let (nextCopied, overflow) = copied.addingReportingOverflow(UInt64(chunk.count))
                guard !overflow else { throw WriterError.compressionFailed(item.name) }
                copied = nextCopied
                try output.write(contentsOf: chunk)
            }
            guard copied == compressedFile.size else {
                throw WriterError.compressionFailed(item.name)
            }
            return
        }
        if let compressedData = item.compressedData {
            try output.write(contentsOf: compressedData)
            return
        }
        if let data = item.data {
            try output.write(contentsOf: data)
            return
        }
        guard let sourceURL = item.sourceURL else { return }
        let input = try FileHandle(forReadingFrom: sourceURL)
        defer { try? input.close() }
        var checksum = CRC32.Accumulator()
        var copied: UInt64 = 0
        while true {
            try control?.waitUntilResumed()
            guard let chunk = try input.read(upToCount: 64 * 1024), !chunk.isEmpty else { break }
            checksum.update(chunk)
            copied += UInt64(chunk.count)
            try output.write(contentsOf: chunk)
        }
        guard copied == item.uncompressedSize, checksum.value == item.crc32 else {
            throw WriterError.changedWhileWriting(item.name)
        }
    }

    private static func checksumAndSize(of url: URL) throws -> (UInt32, UInt64) {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var checksum = CRC32.Accumulator()
        var size: UInt64 = 0
        while let chunk = try input.read(upToCount: 64 * 1024), !chunk.isEmpty {
            let (nextSize, overflow) = size.addingReportingOverflow(UInt64(chunk.count))
            guard !overflow else { throw WriterError.entryTooLarge(url.lastPathComponent) }
            size = nextSize
            checksum.update(chunk)
        }
        return (checksum.value, size)
    }

    private static func posixMode(at url: URL, executable: Bool) -> UInt32 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let permissions = (attributes?[.posixPermissions] as? Int) ?? (executable ? 0o755 : 0o644)
        let regularFile = UInt32(0o100_000)
        return regularFile | UInt32(permissions & 0o777)
    }

    private static func canonicalPathKey(_ path: String) -> String {
        path.split(separator: "/")
            .map { String($0).precomposedStringWithCanonicalMapping.lowercased() }
            .joined(separator: "/")
    }

    private static func safeSymlinkTarget(_ target: String, relativePath: String) -> Bool {
        guard !target.isEmpty, !target.hasPrefix("/"), !target.hasPrefix("~"),
            !target.contains("\\"),
            !target.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { return false }
        var depth = relativePath.split(separator: "/").count - 1
        for component in target.split(separator: "/") {
            if component == ".." {
                depth -= 1
                if depth < 0 { return false }
            } else if component != "." {
                depth += 1
            }
        }
        return true
    }

    private static func zip64Extra(_ values: [UInt64]) -> Data {
        var payload = Data()
        for value in values { payload.appendUInt64(value) }
        var extra = Data()
        extra.appendUInt16(0x0001)
        extra.appendUInt16(UInt16(payload.count))
        extra.append(payload)
        return extra
    }

    private static func dosTimestamp(_ date: Date) -> (time: UInt16, date: UInt16) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let parts = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second],
            from: date)
        let year = min(2107, max(1980, parts.year ?? 1980))
        let month = min(12, max(1, parts.month ?? 1))
        let day = min(31, max(1, parts.day ?? 1))
        let hour = min(23, max(0, parts.hour ?? 0))
        let minute = min(59, max(0, parts.minute ?? 0))
        let second = min(59, max(0, parts.second ?? 0))
        return (
            UInt16((hour << 11) | (minute << 5) | (second / 2)),
            UInt16(((year - 1980) << 9) | (month << 5) | day))
    }
}

private extension Data {
    mutating func appendUInt16(_ value: UInt16) {
        append(UInt8(truncatingIfNeeded: value))
        append(UInt8(truncatingIfNeeded: value >> 8))
    }

    mutating func appendUInt32(_ value: UInt32) {
        append(UInt8(truncatingIfNeeded: value))
        append(UInt8(truncatingIfNeeded: value >> 8))
        append(UInt8(truncatingIfNeeded: value >> 16))
        append(UInt8(truncatingIfNeeded: value >> 24))
    }

    mutating func appendUInt64(_ value: UInt64) {
        for shift in stride(from: 0, through: 56, by: 8) {
            append(UInt8(truncatingIfNeeded: value >> shift))
        }
    }
}
