// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation

// MARK: - Mach-O Slice Parsing

extension TweakDependencyInspector {
    struct SliceSummary {
        var architecture: String
        var installName: String?
        var linkedLibraries: [String]
        var rpaths: [String]
        var isEncrypted: Bool
        var platform: UInt32?
        var minimumOSVersion: String?
        var sdkVersion: String?

        var platformName: String {
            switch platform ?? 2 {
            case 1: "macOS"
            case 2: "iOS"
            case 3: "tvOS"
            case 4: "watchOS"
            case 5: "bridgeOS"
            case 6: "Mac Catalyst"
            case 7: "iOS Simulator"
            case 8: "tvOS Simulator"
            case 9: "watchOS Simulator"
            case 10: "DriverKit"
            case 11: "visionOS"
            case 12: "visionOS Simulator"
            case 13: "Firmware"
            case 14: "SEPOS"
            case 15: "Rosetta"
            default: "Platform \(platform ?? 0)"
            }
        }
    }

    static func sliceRanges(in data: Data) throws -> [Range<Int>] {
        let bytes = [UInt8](data)
        guard bytes.count >= 28 else { return [] }
        let magicBE = readUInt32BE(bytes, 0)
        let magicLE = readUInt32LE(bytes, 0)

        if magicBE == fatMagic || magicLE == fatCigam {
            let bigEndian = (magicBE == fatMagic)
            let archCount = Int(bigEndian ? readUInt32BE(bytes, 4) : readUInt32LE(bytes, 4))
            guard archCount > 0, archCount <= 16, 8 + archCount * 20 <= bytes.count else {
                throw KagiError.invalidInput("Malformed universal Mach-O header.")
            }
            var ranges: [Range<Int>] = []
            for idx in 0..<archCount {
                let entryOffset = 8 + idx * 20
                let sliceOffset = Int(bigEndian ? readUInt32BE(bytes,
                                                               entryOffset + 8) : readUInt32LE(bytes,
                                                               entryOffset + 8))
                let sliceSize = Int(bigEndian ? readUInt32BE(bytes,
                                                             entryOffset + 12) : readUInt32LE(bytes,
                                                             entryOffset + 12))
                guard sliceOffset >= 0, sliceSize >= 28, sliceOffset + sliceSize <= bytes.count else {
                    throw KagiError.invalidInput("Universal Mach-O slice exceeds file bounds.")
                }
                ranges.append(sliceOffset..<(sliceOffset + sliceSize))
            }
            return ranges
        }

        if magicLE == mhMagic64 || magicLE == mhMagic32 || magicLE == mhCigam64 || magicLE == mhCigam32 {
            return [0..<bytes.count]
        }

        return []
    }

    static func parseSlice(in data: Data, range: Range<Int>) throws -> SliceSummary {
        let lower = data.startIndex.advanced(by: range.lowerBound)
        let upper = data.startIndex.advanced(by: range.upperBound)
        let bytes = Array(data[lower..<upper])
        let header = try MachOHeader(bytes: bytes)

        let commands = try loadCommandSummary(
            bytes: bytes,
            header: header,
            architecture: header.architectureName
        )
        return commands
    }

    /// Decoded 32/64-bit Mach-O header fields needed to walk the load commands.
    struct MachOHeader {
        let bytes: [UInt8]
        let is64: Bool
        let swap: Bool
        let headerSize: Int
        let cpuType: UInt32
        let commandCount: Int
        let commandBytes: Int

        init(bytes: [UInt8]) throws {
            guard bytes.count >= 28 else {
                throw KagiError.invalidInput("Truncated Mach-O header.")
            }
            self.bytes = bytes
            let magic = readUInt32LE(bytes, 0)
            switch magic {
            case mhMagic64: is64 = true; swap = false
            case mhCigam64: is64 = true; swap = true
            case mhMagic32: is64 = false; swap = false
            case mhCigam32: is64 = false; swap = true
            default:
                throw KagiError.invalidInput("Unsupported Mach-O slice magic.")
            }
            headerSize = is64 ? 32 : 28
            guard bytes.count >= headerSize else {
                throw KagiError.invalidInput("Truncated Mach-O header.")
            }
            cpuType = swap ? readUInt32BE(bytes, 4) : readUInt32LE(bytes, 4)
            commandCount = Int(swap ? readUInt32BE(bytes, 16) : readUInt32LE(bytes, 16))
            commandBytes = Int(swap ? readUInt32BE(bytes, 20) : readUInt32LE(bytes, 20))
            guard headerSize + commandBytes <= bytes.count else {
                throw KagiError.invalidInput("Mach-O load commands exceed slice bounds.")
            }
        }

        var architectureName: String {
            describeArchitecture(cpuType: cpuType)
        }

        func read(_ offset: Int) -> UInt32 {
            swap ? readUInt32BE(bytes, offset) : readUInt32LE(bytes, offset)
        }
    }

    /// Walks every load command, collecting install name, dependencies, rpaths, and encryption.
    static func loadCommandSummary(
        bytes: [UInt8],
        header: MachOHeader,
        architecture: String
    ) throws -> SliceSummary {
        var summary = SliceSummary(
            architecture: architecture,
            installName: nil,
            linkedLibraries: [],
            rpaths: [],
            isEncrypted: false,
            platform: nil,
            minimumOSVersion: nil,
            sdkVersion: nil
        )
        var cursor = header.headerSize
        let commandsEnd = header.headerSize + header.commandBytes
        for _ in 0..<header.commandCount {
            guard cursor + 8 <= commandsEnd else {
                throw KagiError.invalidInput("Truncated Mach-O load command.")
            }
            let command = header.read(cursor)
            let commandSize = Int(header.read(cursor + 4))
            guard commandSize >= 8, cursor + commandSize <= commandsEnd else {
                throw KagiError.invalidInput("Invalid Mach-O load command size.")
            }
            let loadCommand = LoadCommandContext(
                command: command,
                header: header,
                offset: cursor,
                commandSize: commandSize
            )
            processLoadCommand(loadCommand, summary: &summary)
            cursor += commandSize
        }
        return summary
    }

    private struct LoadCommandContext {
        let command: UInt32
        let header: MachOHeader
        let offset: Int
        let commandSize: Int
    }

    private static func processLoadCommand(
        _ loadCommand: LoadCommandContext,
        summary: inout SliceSummary
    ) {
        let bytes = loadCommand.header.bytes
        let header = loadCommand.header
        let offset = loadCommand.offset
        let commandSize = loadCommand.commandSize
        if updateLegacyPlatform(loadCommand, summary: &summary) {
            return
        }
        if loadCommand.command == lcBuildVersion, commandSize >= 24 {
            summary.platform = header.read(offset + 8)
            summary.minimumOSVersion = readableVersion(header.read(offset + 12))
            summary.sdkVersion = readableVersion(header.read(offset + 16))
            return
        }
        switch loadCommand.command {
        case lcLoadDylib, lcLoadWeakDylib, lcReexportDylib, lcLazyLoadDylib, lcLoadUpwardDylib:
            appendLinkedLibrary(
                bytes: bytes,
                header: header,
                offset: offset,
                commandSize: commandSize,
                summary: &summary
            )
        case lcIdDylib:
            updateInstallName(
                bytes: bytes,
                header: header,
                offset: offset,
                commandSize: commandSize,
                summary: &summary
            )
        case lcRpath:
            appendRpath(
                bytes: bytes,
                header: header,
                offset: offset,
                commandSize: commandSize,
                summary: &summary
            )
        case lcEncryptionInfo, lcEncryptionInfo64:
            updateEncryptionFlag(header: header, offset: offset, commandSize: commandSize, summary: &summary)
        default:
            break
        }
    }

    private static func updateLegacyPlatform(
        _ loadCommand: LoadCommandContext,
        summary: inout SliceSummary
    ) -> Bool {
        guard loadCommand.commandSize >= 16 else { return false }
        let platform: UInt32
        switch loadCommand.command {
        case lcVersionMinMacOSX: platform = 1
        case lcVersionMinIPhoneOS: platform = 2
        case lcVersionMinTVOS: platform = 3
        case lcVersionMinWatchOS: platform = 4
        default: return false
        }
        summary.platform = platform
        summary.minimumOSVersion = readableVersion(loadCommand.header.read(loadCommand.offset + 8))
        summary.sdkVersion = readableVersion(loadCommand.header.read(loadCommand.offset + 12))
        return true
    }

    private static func readableVersion(_ packedVersion: UInt32) -> String {
        let major = (packedVersion >> 16) & 0xFFFF
        let minor = (packedVersion >> 8) & 0xFF
        let patch = packedVersion & 0xFF
        return patch == 0 ? "\(major).\(minor)" : "\(major).\(minor).\(patch)"
    }

    private static func appendLinkedLibrary(
        bytes: [UInt8],
        header: MachOHeader,
        offset: Int,
        commandSize: Int,
        summary: inout SliceSummary
    ) {
        guard let path = loadCommandString(
            bytes: bytes,
            header: header,
            offset: offset,
            commandSize: commandSize,
            minimumSize: 24
        ) else { return }
        summary.linkedLibraries.append(path)
    }

    private static func updateInstallName(
        bytes: [UInt8],
        header: MachOHeader,
        offset: Int,
        commandSize: Int,
        summary: inout SliceSummary
    ) {
        guard commandSize >= 24 else { return }
        summary.installName = loadCommandString(
            bytes: bytes,
            header: header,
            offset: offset,
            commandSize: commandSize,
            minimumSize: 24
        )
    }

    private static func appendRpath(
        bytes: [UInt8],
        header: MachOHeader,
        offset: Int,
        commandSize: Int,
        summary: inout SliceSummary
    ) {
        guard let path = loadCommandString(
            bytes: bytes,
            header: header,
            offset: offset,
            commandSize: commandSize,
            minimumSize: 12
        ) else { return }
        summary.rpaths.append(path)
    }

    private static func updateEncryptionFlag(
        header: MachOHeader,
        offset: Int,
        commandSize: Int,
        summary: inout SliceSummary
    ) {
        guard commandSize >= 20, header.read(offset + 16) != 0 else { return }
        summary.isEncrypted = true
    }

    private static func loadCommandString(
        bytes: [UInt8],
        header: MachOHeader,
        offset: Int,
        commandSize: Int,
        minimumSize: Int
    ) -> String? {
        guard commandSize >= minimumSize else { return nil }
        return readCString(
            bytes,
            commandOffset: offset,
            commandSize: commandSize,
            stringOffset: Int(header.read(offset + 8))
        )
    }

}
