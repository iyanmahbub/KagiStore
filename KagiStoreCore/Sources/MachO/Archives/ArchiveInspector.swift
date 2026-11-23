// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Lists archive member names without extracting untrusted files.
public enum ArchiveInspector {
    public enum InspectionError: Error, Equatable {
        case malformedArchive
        case unsupportedArchive
    }

    public static func entries(in data: Data) throws -> [String] {
        let bytes = [UInt8](data)
        if bytes.starts(with: Array("!<arch>\n".utf8)) {
            return try debEntries(bytes)
        }
        return try zipEntries(bytes)
    }

    private static func zipEntries(_ bytes: [UInt8]) throws -> [String] {
        guard bytes.count >= 22 else { throw InspectionError.unsupportedArchive }
        let minimum = max(0, bytes.count - 65_557)
        var end: Int?
        for index in stride(from: bytes.count - 22, through: minimum, by: -1) {
            if Array(bytes[index..<(index + 4)]) == [0x50, 0x4b, 0x05, 0x06],
               index + 22 + Int(read16(bytes, index + 20)) == bytes.count {
                end = index
                break
            }
        }
        guard let end else { throw InspectionError.unsupportedArchive }
        let count = Int(read16(bytes, end + 10))
        let directorySize = Int(read32(bytes, end + 12))
        let directoryStart = Int(read32(bytes, end + 16))
        guard read16(bytes, end + 4) == 0, read16(bytes, end + 6) == 0,
              read16(bytes, end + 8) == read16(bytes, end + 10),
              count != 0xffff, directoryStart <= end, directorySize <= end - directoryStart else {
            throw InspectionError.unsupportedArchive
        }
        let directoryEnd = directoryStart + directorySize
        var offset = directoryStart
        var names: [String] = []
        for _ in 0..<count {
            guard offset <= directoryEnd, directoryEnd - offset >= 46,
                  Array(bytes[offset..<(offset + 4)]) == [0x50, 0x4b, 0x01, 0x02] else {
                throw InspectionError.malformedArchive
            }
            let nameLength = Int(read16(bytes, offset + 28))
            let extraLength = Int(read16(bytes, offset + 30))
            let commentLength = Int(read16(bytes, offset + 32))
            let length = 46 + nameLength + extraLength + commentLength
            guard length <= directoryEnd - offset,
                  let name = String(bytes: bytes[(offset + 46)..<(offset + 46 + nameLength)], encoding: .utf8) else {
                throw InspectionError.malformedArchive
            }
            names.append(name)
            offset += length
        }
        guard offset == directoryEnd else { throw InspectionError.malformedArchive }
        return names
    }

    private static func debEntries(_ bytes: [UInt8]) throws -> [String] {
        var offset = 8
        var names: [String] = []
        while offset < bytes.count {
            guard bytes.count - offset >= 60, bytes[offset + 58] == 0x60, bytes[offset + 59] == 0x0a,
                  let name = String(bytes: bytes[offset..<(offset + 16)], encoding: .ascii),
                  let sizeText = String(bytes: bytes[(offset + 48)..<(offset + 58)], encoding: .ascii),
                  let size = Int(sizeText.trimmingCharacters(in: .whitespaces)), size >= 0,
                  size <= bytes.count - offset - 60 else { throw InspectionError.malformedArchive }
            names.append(name.trimmingCharacters(in: .whitespaces))
            offset += 60 + size
            if size % 2 != 0 {
                guard offset < bytes.count else { throw InspectionError.malformedArchive }
                offset += 1
            }
        }
        return names
    }

    private static func read16(_ bytes: [UInt8], _ index: Int) -> UInt16 {
        UInt16(bytes[index]) | UInt16(bytes[index + 1]) << 8
    }

    private static func read32(_ bytes: [UInt8], _ index: Int) -> UInt32 {
        UInt32(read16(bytes, index)) | UInt32(read16(bytes, index + 2)) << 16
    }
}
