//
//  ZipArchiveWriter.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Builds ZIP archives — the repackaging half of the signing pipeline.
///
/// After a package's contents have been signed, the writer puts them back
/// together: every file is added with a path, deflate-compressed when that
/// is smaller than storing it, and serialized with correct CRC-32 values,
/// local headers, and a central directory. The output is a plain ZIP that
/// any installer accepts.
public struct ZipArchiveWriter {
    public enum WriterError: Error {
        case duplicateEntry(String)
        case entryTooLarge(String)
    }

    private struct Item {
        let name: String
        let data: Data
        let crc32: UInt32
        let compressed: Data
        let usesDeflate: Bool
        let modificationDate: Date
        /// Unix mode including file-type bits, recorded in the high
        /// half of the external attributes.
        let unixMode: UInt32
    }

    private var items: [Item] = []
    private var names = Set<String>()

    public init() {}

    /// Adds a file. The path uses forward slashes and, for directories,
    /// ends with one.
    public mutating func addFile(
        path: String, data: Data,
        modificationDate: Date = Date(),
        executable: Bool = false
    ) throws {
        let normalized = path.hasPrefix("/") ? String(path.dropFirst()) : path
        guard !names.contains(normalized) else {
            throw WriterError.duplicateEntry(normalized)
        }
        names.insert(normalized)

        let crc = CRC32.checksum(data)
        let deflated = DeflateEncoder.compress(data)
        // Keep whichever encoding is smaller; stored never grows.
        let usesDeflate = deflated.count < data.count
        let mode: UInt32 = 0o100_000 | (executable ? 0o755 : 0o644)

        items.append(
            Item(
                name: normalized,
                data: data,
                crc32: crc,
                compressed: usesDeflate ? deflated : data,
                usesDeflate: usesDeflate,
                modificationDate: modificationDate,
                unixMode: mode
            ))
    }

    /// Adds a symbolic link: stored (never deflated), with the link
    /// target as the entry body and the symlink mode recorded.
    public mutating func addSymlink(
        path: String, target: String,
        modificationDate: Date = Date()
    ) throws {
        let normalized = path.hasPrefix("/") ? String(path.dropFirst()) : path
        guard !names.contains(normalized) else {
            throw WriterError.duplicateEntry(normalized)
        }
        names.insert(normalized)

        let body = Data(target.utf8)
        items.append(
            Item(
                name: normalized,
                data: body,
                crc32: CRC32.checksum(body),
                compressed: body,
                usesDeflate: false,
                modificationDate: modificationDate,
                unixMode: 0o120_777
            ))
    }

    /// Adds every file under `directory`, preserving relative paths.
    public mutating func addDirectory(_ directory: URL) throws {
        let manager = FileManager.default
        let root = directory.path
        guard
            let enumerator = manager.enumerator(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey])
        else {
            return
        }
        for case let url as URL in enumerator {
            let values = try url.resourceValues(
                forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            let relative = String(url.path.dropFirst(root.count))
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !relative.isEmpty else { continue }
            if values.isSymbolicLink == true,
                let linkTarget = try? manager.destinationOfSymbolicLink(atPath: url.path)
            {
                try addSymlink(
                    path: relative, target: linkTarget,
                    modificationDate: values.contentModificationDate ?? Date())
                continue
            }
            if values.isDirectory == true {
                // Directory entries are implicit in most readers; only file
                // members carry data worth writing.
                continue
            }
            let body = try Data(contentsOf: url)
            let attributes = try? manager.attributesOfItem(atPath: url.path)
            let permissions = (attributes?[.posixPermissions] as? Int) ?? 0o644
            try addFile(
                path: relative, data: body,
                modificationDate: values.contentModificationDate ?? Date(),
                executable: permissions & 0o111 != 0)
        }
    }

    /// Number of members currently staged.
    public var count: Int { items.count }

    /// Serializes the archive: local headers, payloads, central directory,
    /// and end-of-central-directory record.
    public func serialized() -> Data {
        var local = Data()
        var central = Data()
        var offsets: [Int] = []
        offsets.reserveCapacity(items.count)

        for item in items {
            let offset = local.count
            offsets.append(offset)

            let method: UInt16 = item.usesDeflate ? 8 : 0
            let (dosTime, dosDate) = Self.dosTimestamp(item.modificationDate)

            // Local file header.
            local.appendUInt32(0x0403_4b50)
            local.appendUInt16(20)  // version needed
            local.appendUInt16(0)  // flags
            local.appendUInt16(method)
            local.appendUInt16(dosTime)
            local.appendUInt16(dosDate)
            local.appendUInt32(item.crc32)
            local.appendUInt32(UInt32(item.compressed.count))
            local.appendUInt32(UInt32(item.data.count))
            local.appendUInt16(UInt16(item.name.utf8.count))
            local.appendUInt16(0)  // extra length
            local.append(Data(item.name.utf8))
            local.append(item.compressed)

            // Central directory header.
            central.appendUInt32(0x0201_4b50)
            central.appendUInt16(20)  // version made by
            central.appendUInt16(20)  // version needed
            central.appendUInt16(0)  // flags
            central.appendUInt16(method)
            central.appendUInt16(dosTime)
            central.appendUInt16(dosDate)
            central.appendUInt32(item.crc32)
            central.appendUInt32(UInt32(item.compressed.count))
            central.appendUInt32(UInt32(item.data.count))
            central.appendUInt16(UInt16(item.name.utf8.count))
            central.appendUInt16(0)  // extra length
            central.appendUInt16(0)  // comment length
            central.appendUInt16(0)  // disk number start
            central.appendUInt16(0)  // internal attributes
            central.appendUInt32(item.unixMode << 16)  // external attributes
            central.appendUInt32(UInt32(offset))
            central.append(Data(item.name.utf8))
        }

        var output = Data()
        output.append(local)
        let centralOffset = output.count
        output.append(central)
        let centralSize = output.count - centralOffset

        // End of central directory.
        output.appendUInt32(0x0605_4b50)
        output.appendUInt16(0)  // this disk
        output.appendUInt16(0)  // disk with central directory
        output.appendUInt16(UInt16(items.count))
        output.appendUInt16(UInt16(items.count))
        output.appendUInt32(UInt32(centralSize))
        output.appendUInt32(UInt32(centralOffset))
        output.appendUInt16(0)  // comment length
        return output
    }

    /// Writes the archive to a file.
    public func write(to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try serialized().write(to: url, options: .atomic)
    }

    /// MS-DOS date/time pair, which is what ZIP timestamps are.
    private static func dosTimestamp(_ date: Date) -> (time: UInt16, date: UInt16) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        let parts = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second],
            from: date)
        let year = max(1980, parts.year ?? 1980)
        let month = min(12, max(1, parts.month ?? 1))
        let day = min(31, max(1, parts.day ?? 1))
        let hour = min(23, max(0, parts.hour ?? 0))
        let minute = min(59, max(0, parts.minute ?? 0))
        let second = min(59, max(0, parts.second ?? 0))

        let dosTime = UInt16((hour << 11) | (minute << 5) | (second / 2))
        let dosDate = UInt16(((year - 1980) << 9) | (month << 5) | day)
        return (dosTime, dosDate)
    }
}

private extension Data {
    mutating func appendUInt16(_ value: UInt16) {
        append(UInt8(truncatingIfNeeded: value))
        append(UInt8(truncatingIfNeeded: value >> 8))
    }
}
