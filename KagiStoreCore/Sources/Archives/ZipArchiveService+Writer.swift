// Copyright (c) KagiStore. All rights reserved.

import CCompression
import Foundation
import KagiFoundation

extension ZipArchiveService {
    public enum ArchiveFormat: Sendable {
        case standard
        case zip64
    }

    private struct EncodedEntry {
        let path: String
        let name: Data
        let dataLength: Int
        let permissions: UInt16
        let isDirectory: Bool
        let localHeaderOffset: UInt32
        let checksum: UInt32
        let method: UInt16
        let payload: Data
    }

    public static func writeEntries(
        _ entries: [Entry],
        format: ArchiveFormat = .standard
    ) throws -> Data {
        var archive = Data()
        var centralDirectory = Data()
        for entry in entries {
            guard archive.count <= Int(UInt32.max),
                  entry.path.utf8.count <= Int(UInt16.max),
                  entry.data.count <= Int(UInt32.max) else {
                throw KagiError.invalidInput("Archive entry exceeds the writer's supported size.")
            }
            let encoded = encode(entry, at: UInt32(archive.count))
            appendLocalHeader(encoded, to: &archive)
            switch format {
            case .standard:
                appendCentralHeader(encoded, to: &centralDirectory)
            case .zip64:
                appendZIP64CentralHeader(encoded, to: &centralDirectory)
            }
        }
        let directoryOffset = archive.count
        let directorySize = centralDirectory.count
        archive.append(centralDirectory)
        switch format {
        case .standard:
            guard entries.count <= Int(UInt16.max),
                  directoryOffset <= Int(UInt32.max),
                  directorySize <= Int(UInt32.max) else {
                throw KagiError.invalidInput("Archive exceeds the standard ZIP format limits.")
            }
            appendEndRecord(
                to: &archive,
                entryCount: entries.count,
                directorySize: UInt32(directorySize),
                directoryOffset: UInt32(directoryOffset)
            )
        case .zip64:
            appendZIP64EndRecords(
                to: &archive,
                entryCount: entries.count,
                directorySize: UInt64(directorySize),
                directoryOffset: UInt64(directoryOffset)
            )
        }
        return archive
    }

    private static func encode(_ entry: Entry, at offset: UInt32) -> EncodedEntry {
        let method: UInt16
        let payload: Data
        if entry.isDirectory || entry.data.isEmpty {
            method = 0
            payload = Data()
        } else if let deflated = rawDeflateCompress(entry.data), deflated.count < entry.data.count {
            method = 8
            payload = deflated
        } else {
            method = 0
            payload = entry.data
        }
        return EncodedEntry(
            path: entry.path,
            name: Data(entry.path.utf8),
            dataLength: entry.data.count,
            permissions: entry.posixPermissions,
            isDirectory: entry.isDirectory,
            localHeaderOffset: offset,
            checksum: crc32(entry.data),
            method: method,
            payload: payload
        )
    }

    private static func appendLocalHeader(_ entry: EncodedEntry, to archive: inout Data) {
        appendUInt32(&archive, 0x04034B50)
        appendUInt16(&archive, 20)
        appendUInt16(&archive, 0x0800)
        appendUInt16(&archive, entry.method)
        appendUInt16(&archive, 0)
        appendUInt16(&archive, 0)
        appendUInt32(&archive, entry.checksum)
        appendUInt32(&archive, UInt32(entry.payload.count))
        appendUInt32(&archive, UInt32(entry.dataLength))
        appendUInt16(&archive, UInt16(entry.name.count))
        appendUInt16(&archive, 0)
        archive.append(entry.name)
        archive.append(entry.payload)
    }

    private static func appendCentralHeader(_ entry: EncodedEntry, to directory: inout Data) {
        let modeType: UInt32 = entry.isDirectory ? 0o040000 : 0o100000
        let permissions = entry.permissions == 0
            ? (entry.isDirectory ? 0o755 : 0o644)
            : entry.permissions
        let externalAttributes = ((modeType | UInt32(permissions)) << 16)
            | (entry.isDirectory ? 0x10 : 0x00)
        appendUInt32(&directory, 0x02014B50)
        appendUInt16(&directory, 0x0314)
        appendUInt16(&directory, 20)
        appendUInt16(&directory, 0x0800)
        appendUInt16(&directory, entry.method)
        appendUInt16(&directory, 0)
        appendUInt16(&directory, 0)
        appendUInt32(&directory, entry.checksum)
        appendUInt32(&directory, UInt32(entry.payload.count))
        appendUInt32(&directory, UInt32(entry.dataLength))
        appendUInt16(&directory, UInt16(entry.name.count))
        appendUInt16(&directory, 0)
        appendUInt16(&directory, 0)
        appendUInt16(&directory, 0)
        appendUInt16(&directory, 0)
        appendUInt32(&directory, externalAttributes)
        appendUInt32(&directory, entry.localHeaderOffset)
        directory.append(entry.name)
    }

    private static func appendZIP64CentralHeader(_ entry: EncodedEntry, to directory: inout Data) {
        let modeType: UInt32 = entry.isDirectory ? 0o040000 : 0o100000
        let permissions = entry.permissions == 0
            ? (entry.isDirectory ? 0o755 : 0o644)
            : entry.permissions
        let externalAttributes = ((modeType | UInt32(permissions)) << 16)
            | (entry.isDirectory ? 0x10 : 0x00)
        appendUInt32(&directory, 0x02014B50)
        appendUInt16(&directory, 0x032D)
        appendUInt16(&directory, 45)
        appendUInt16(&directory, 0x0800)
        appendUInt16(&directory, entry.method)
        appendUInt16(&directory, 0)
        appendUInt16(&directory, 0)
        appendUInt32(&directory, entry.checksum)
        appendUInt32(&directory, UInt32.max)
        appendUInt32(&directory, UInt32.max)
        appendUInt16(&directory, UInt16(entry.name.count))
        appendUInt16(&directory, 28)
        appendUInt16(&directory, 0)
        appendUInt16(&directory, 0)
        appendUInt16(&directory, 0)
        appendUInt32(&directory, externalAttributes)
        appendUInt32(&directory, UInt32.max)
        directory.append(entry.name)
        appendUInt16(&directory, 0x0001)
        appendUInt16(&directory, 24)
        appendUInt64(&directory, UInt64(entry.dataLength))
        appendUInt64(&directory, UInt64(entry.payload.count))
        appendUInt64(&directory, UInt64(entry.localHeaderOffset))
    }

    private static func appendZIP64EndRecords(
        to archive: inout Data,
        entryCount: Int,
        directorySize: UInt64,
        directoryOffset: UInt64
    ) {
        let endRecordOffset = UInt64(archive.count)
        appendUInt32(&archive, 0x06064B50)
        appendUInt64(&archive, 44)
        appendUInt16(&archive, 45)
        appendUInt16(&archive, 45)
        appendUInt32(&archive, 0)
        appendUInt32(&archive, 0)
        appendUInt64(&archive, UInt64(entryCount))
        appendUInt64(&archive, UInt64(entryCount))
        appendUInt64(&archive, directorySize)
        appendUInt64(&archive, directoryOffset)
        appendUInt32(&archive, 0x07064B50)
        appendUInt32(&archive, 0)
        appendUInt64(&archive, endRecordOffset)
        appendUInt32(&archive, 1)
        appendUInt32(&archive, 0x06054B50)
        appendUInt16(&archive, 0)
        appendUInt16(&archive, 0)
        appendUInt16(&archive, UInt16.max)
        appendUInt16(&archive, UInt16.max)
        appendUInt32(&archive, UInt32.max)
        appendUInt32(&archive, UInt32.max)
        appendUInt16(&archive, 0)
    }

    private static func appendEndRecord(
        to archive: inout Data,
        entryCount: Int,
        directorySize: UInt32,
        directoryOffset: UInt32
    ) {
        appendUInt32(&archive, 0x06054B50)
        appendUInt16(&archive, 0)
        appendUInt16(&archive, 0)
        appendUInt16(&archive, UInt16(entryCount))
        appendUInt16(&archive, UInt16(entryCount))
        appendUInt32(&archive, directorySize)
        appendUInt32(&archive, directoryOffset)
        appendUInt16(&archive, 0)
    }

    private static func rawDeflateCompress(_ source: Data) -> Data? {
        guard !source.isEmpty else { return Data() }
        let capacity = source.count + max(512, source.count / 8)
        var destination = Data(count: capacity)
        let encodedCount: Int = destination.withUnsafeMutableBytes { dstBuf in
            source.withUnsafeBytes { srcBuf in
                guard let dstBase = dstBuf.bindMemory(to: UInt8.self).baseAddress,
                      let srcBase = srcBuf.bindMemory(to: UInt8.self).baseAddress else {
                    return 0
                }
                return kagi_compression_encode_buffer(
                    dstBase,
                    capacity,
                    srcBase,
                    source.count,
                    KAGI_COMPRESSION_ZLIB
                )
            }
        }
        guard encodedCount > 0 else { return nil }
        destination.count = encodedCount
        return destination
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            var entry = (crc ^ UInt32(byte)) & 0xFF
            for _ in 0..<8 {
                entry = (entry & 1) != 0 ? (0xEDB88320 ^ (entry >> 1)) : (entry >> 1)
            }
            crc = (crc >> 8) ^ entry
        }
        return ~crc
    }

    private static func appendUInt16(_ data: inout Data, _ value: UInt16) {
        let le = value.littleEndian
        withUnsafeBytes(of: le) { data.append(contentsOf: $0) }
    }

    private static func appendUInt32(_ data: inout Data, _ value: UInt32) {
        let le = value.littleEndian
        withUnsafeBytes(of: le) { data.append(contentsOf: $0) }
    }

    private static func appendUInt64(_ data: inout Data, _ value: UInt64) {
        let le = value.littleEndian
        withUnsafeBytes(of: le) { data.append(contentsOf: $0) }
    }
}
