// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreArchives

extension DebianPackageUnpacker {
    private struct TarParsingState {
        var pendingLongName: String?
        var pendingPaxPath: String?
    }

    private struct TarEntry {
        let outputURL: URL
        let dataRange: Range<Int>
        let mode: Int
        let isDirectory: Bool
        let isRegularFile: Bool
    }

    private struct TarExtractionContext {
        let destinationDirectory: URL
        let rootPath: String
    }

    /// Extracts a POSIX, PAX, or GNU tar archive while rejecting path traversal.
    public static func extractTar(
        data: Data,
        to destinationDirectory: URL,
        fileManager: FileManager = .default
    ) throws {
        let bytes = [UInt8](data)
        try fileManager.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        let context = TarExtractionContext(
            destinationDirectory: destinationDirectory,
            rootPath: destinationDirectory.standardizedFileURL.path
        )
        var cursor = 0
        var state = TarParsingState(pendingLongName: nil, pendingPaxPath: nil)

        while cursor + 512 <= bytes.count {
            let headerEnd = cursor + 512
            let header = Array(bytes[cursor..<headerEnd])
            if header.allSatisfy({ $0 == 0 }) {
                break
            }
            if let entry = try readTarEntry(
                header: header,
                bytes: bytes,
                cursor: &cursor,
                state: &state,
                context: context
            ) {
                try extractTarEntry(entry, data: data, fileManager: fileManager)
            }
        }
    }

    private static func readTarEntry(
        header: [UInt8],
        bytes: [UInt8],
        cursor: inout Int,
        state: inout TarParsingState,
        context: TarExtractionContext
    ) throws -> TarEntry? {
        let name = readNullTerminatedString(header, offset: 0, length: 100)
        let prefix = readNullTerminatedString(header, offset: 345, length: 155)
        let size = parseTarSize(header, offset: 124, length: 12)
        let mode = parseTarOctal(header, offset: 100, length: 8)
        let typeFlag = header[156]
        let dataStart = cursor + 512
        let dataEnd = dataStart + size
        guard size >= 0, dataEnd <= bytes.count else {
            throw KagiError.invalidInput("Truncated tar entry inside Debian archive.")
        }

        let dataRange = dataStart..<dataEnd
        cursor = dataStart + ((size + 511) / 512) * 512
        if consumeSpecialTarEntry(typeFlag, bytes: bytes, dataRange: dataRange, state: &state) {
            return nil
        }

        let path = resolveTarPath(name: name, prefix: prefix, state: state)
        state.pendingLongName = nil
        state.pendingPaxPath = nil
        let components = path.split(separator: "/", omittingEmptySubsequences: true)
        if !components.isEmpty, components.allSatisfy({ $0 == "." }) {
            return nil
        }
        guard let safeRelativePath = ZipArchiveService.sanitizeRelativePath(path),
              !safeRelativePath.isEmpty else {
            throw KagiError.invalidInput("Tar entry contains an unsafe or empty path: \(path)")
        }

        let outputURL = context.destinationDirectory.appendingPathComponent(safeRelativePath).standardizedFileURL
        guard outputURL.path == context.rootPath || outputURL.path.hasPrefix(context.rootPath + "/") else {
            throw KagiError.invalidInput("Tar entry attempted path traversal: \(path)")
        }

        return TarEntry(
            outputURL: outputURL,
            dataRange: dataRange,
            mode: mode,
            isDirectory: typeFlag == 0x35 || path.hasSuffix("/"),
            isRegularFile: typeFlag == 0x30 || typeFlag == 0x00
        )
    }

    private static func consumeSpecialTarEntry(
        _ typeFlag: UInt8,
        bytes: [UInt8],
        dataRange: Range<Int>,
        state: inout TarParsingState
    ) -> Bool {
        switch typeFlag {
        case 0x4C: // GNU LongLink ('L')
            let rawName = bytes[dataRange].prefix { $0 != 0 }
            state.pendingLongName = String(bytes: rawName, encoding: .utf8)
        case 0x78: // PAX extended header ('x')
            if let text = String(bytes: bytes[dataRange], encoding: .utf8) {
                state.pendingPaxPath = parsePaxPath(text)
            }
        case 0x67: // Global PAX header ('g')
            break
        default:
            return false
        }
        return true
    }

    private static func resolveTarPath(name: String, prefix: String, state: TarParsingState) -> String {
        if let paxPath = state.pendingPaxPath {
            return paxPath
        }
        if let longName = state.pendingLongName {
            return longName
        }
        if !prefix.isEmpty {
            return "\(prefix)/\(name)"
        }
        return name
    }

    private static func extractTarEntry(
        _ entry: TarEntry,
        data: Data,
        fileManager: FileManager
    ) throws {
        if entry.isDirectory {
            try fileManager.createDirectory(at: entry.outputURL, withIntermediateDirectories: true)
            return
        }
        guard entry.isRegularFile else { return }
        try fileManager.createDirectory(
            at: entry.outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let startIndex = data.startIndex.advanced(by: entry.dataRange.lowerBound)
        let endIndex = data.startIndex.advanced(by: entry.dataRange.upperBound)
        let entryData = data.subdata(in: startIndex..<endIndex)
        try entryData.write(to: entry.outputURL, options: .atomic)
        let permissions = entry.mode == 0 ? 0o644 : entry.mode & 0o777
        try? fileManager.setAttributes([.posixPermissions: permissions], ofItemAtPath: entry.outputURL.path)
    }

    private static func readNullTerminatedString(_ bytes: [UInt8], offset: Int, length: Int) -> String {
        let slice = bytes[offset..<(offset + length)].prefix { $0 != 0 }
        return String(bytes: slice, encoding: .utf8) ?? ""
    }

    private static func parseTarOctal(_ bytes: [UInt8], offset: Int, length: Int) -> Int {
        let value = readNullTerminatedString(bytes, offset: offset, length: length)
            .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\0")))
        return Int(value, radix: 8) ?? 0
    }

    private static func parseTarSize(_ bytes: [UInt8], offset: Int, length: Int) -> Int {
        // GNU base-256 size encoding when the high bit is set.
        if (bytes[offset] & 0x80) != 0 {
            var value = 0
            for index in (offset + 1)..<(offset + length) {
                value = (value << 8) | Int(bytes[index])
            }
            return value
        }
        return parseTarOctal(bytes, offset: offset, length: length)
    }

    private static func parsePaxPath(_ paxContent: String) -> String? {
        for line in paxContent.split(separator: "\n") {
            guard let space = line.firstIndex(of: " ") else { continue }
            let keyValue = line[line.index(after: space)...]
            if keyValue.hasPrefix("path=") {
                return String(keyValue.dropFirst(5))
            }
        }
        return nil
    }
}
