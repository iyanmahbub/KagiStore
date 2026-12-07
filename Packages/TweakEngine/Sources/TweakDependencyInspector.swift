// Copyright (c) KagiStore. All rights reserved.

import CoreDomain
import Foundation

/// Parses and patches 64-bit and fat Mach-O binaries (`LC_LOAD_DYLIB`, `LC_LOAD_WEAK_DYLIB`, `LC_RPATH`, `LC_ID_DYLIB`, `LC_ENCRYPTION_INFO_64`, and `LC_BUILD_VERSION`).
public struct TweakDependencyInspector: Sendable {
    public init() {}

    private static let mhMagic64: UInt32 = 0xFEEDFACF
    private static let mhCigam64: UInt32 = 0xCFFAEDFE
    private static let mhMagic32: UInt32 = 0xFEEDFACE
    private static let mhCigam32: UInt32 = 0xCEFAEDFE
    private static let fatMagic: UInt32 = 0xCAFEBABE
    private static let fatCigam: UInt32 = 0xBEBAFECA

    private static let lcLoadDylib: UInt32 = 0x0000000C
    private static let lcIdDylib: UInt32 = 0x0000000D
    private static let lcLoadWeakDylib: UInt32 = 0x80000018
    private static let lcReexportDylib: UInt32 = 0x8000001F
    private static let lcLazyLoadDylib: UInt32 = 0x00000020
    private static let lcLoadUpwardDylib: UInt32 = 0x80000023
    private static let lcRpath: UInt32 = 0x8000001C
    private static let lcEncryptionInfo: UInt32 = 0x00000021
    private static let lcEncryptionInfo64: UInt32 = 0x0000002C
    private static let lcBuildVersion: UInt32 = 0x00000032
    private static let lcSegment64: UInt32 = 0x00000019

    private static let substrateIndicators = [
        "cydiasubstrate",
        "libsubstrate",
        "libhooker",
        "libsubstitute",
        "libellekit"
    ]

    /// Inspects a Mach-O binary on disk and returns its linked dylibs, rpaths, and Substrate requirement.
    public func inspect(binaryURL: URL) throws -> MachODependencyReport {
        let data = try Data(contentsOf: binaryURL)
        return try inspect(machOData: data)
    }

    /// Inspects raw Mach-O bytes (thin or universal fat archive) and aggregates load commands.
    public func inspect(machOData data: Data) throws -> MachODependencyReport {
        let slices = try Self.sliceRanges(in: data)
        guard !slices.isEmpty else {
            throw KagiError.invalidInput("File is not a valid Mach-O executable or dynamic library.")
        }

        var architectures: [String] = []
        var installName: String?
        var linked: [String] = []
        var rpaths: [String] = []

        for slice in slices {
            let parsed = try Self.parseSlice(in: data, range: slice)
            if !architectures.contains(parsed.architecture) {
                architectures.append(parsed.architecture)
            }
            if installName == nil, let idName = parsed.installName {
                installName = idName
            }
            for lib in parsed.linkedLibraries where !linked.contains(lib) {
                linked.append(lib)
            }
            for rpath in parsed.rpaths where !rpaths.contains(rpath) {
                rpaths.append(rpath)
            }
        }

        let requiresSubstrate = linked.contains { path in
            let lowered = path.lowercased()
            return Self.substrateIndicators.contains { lowered.contains($0) }
        }

        return MachODependencyReport(
            architectures: architectures,
            installName: installName,
            linkedLibraries: linked,
            rpaths: rpaths,
            requiresSubstrateLoader: requiresSubstrate
        )
    }

    /// Checks whether any slice of a Mach-O binary carries FairPlay encryption (`cryptid != 0`).
    public static func isFairPlayEncrypted(machOData data: Data) throws -> Bool {
        let slices = try sliceRanges(in: data)
        for slice in slices {
            let parsed = try parseSlice(in: data, range: slice)
            if parsed.isEncrypted {
                return true
            }
        }
        return false
    }

    // MARK: - Mach-O Load Command Patching

    /// Injects a `LC_LOAD_DYLIB` or `LC_LOAD_WEAK_DYLIB` command into all 64-bit slices if not already present.
    public static func injectLoadDylib(
        into data: Data,
        installPath: String,
        weak: Bool = false
    ) throws -> Data {
        try mutate64BitSlices(in: data) { sliceBytes in
            try injectLoadDylibIntoThin64(&sliceBytes, installPath: installPath, weak: weak)
        }
    }

    /// Ensures an `LC_RPATH` entry (such as `@executable_path/Frameworks`) exists in all 64-bit slices.
    public static func ensureRpath(
        in data: Data,
        rpath: String
    ) throws -> Data {
        try mutate64BitSlices(in: data) { sliceBytes in
            try ensureRpathInThin64(&sliceBytes, rpath: rpath)
        }
    }

    /// Rewrites matching `LC_LOAD_*DYLIB` paths in all 64-bit slices, resizing load commands safely within header padding.
    public static func rewriteDylibPaths(
        in data: Data,
        transform: (String) -> String
    ) throws -> Data {
        try mutate64BitSlices(in: data) { sliceBytes in
            try rewriteDylibsInThin64(&sliceBytes, transform: transform)
        }
    }

    /// Updates `LC_ID_DYLIB` in a dynamic library or framework binary when present.
    public static func rewriteInstallName(
        in data: Data,
        newInstallName: String
    ) throws -> Data {
        try mutate64BitSlices(in: data) { sliceBytes in
            try rewriteInstallNameInThin64(&sliceBytes, newInstallName: newInstallName)
        }
    }

    /// Clamps `LC_BUILD_VERSION` `sdk` field when Liquid Glass compatibility mode is enabled.
    public static func patchBuildVersionSDK(
        in data: Data,
        sdkVersion: UInt32
    ) throws -> Data {
        try mutate64BitSlices(in: data) { sliceBytes in
            patchBuildVersionSDKInThin64(&sliceBytes, sdkVersion: sdkVersion)
        }
    }

    // MARK: - Internal Parsing & Rewriting

    private struct SliceSummary {
        var architecture: String
        var installName: String?
        var linkedLibraries: [String]
        var rpaths: [String]
        var isEncrypted: Bool
    }

    private static func sliceRanges(in data: Data) throws -> [Range<Int>] {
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
                let sliceOffset = Int(bigEndian ? readUInt32BE(bytes, entryOffset + 8) : readUInt32LE(bytes, entryOffset + 8))
                let sliceSize = Int(bigEndian ? readUInt32BE(bytes, entryOffset + 12) : readUInt32LE(bytes, entryOffset + 12))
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

    private static func parseSlice(in data: Data, range: Range<Int>) throws -> SliceSummary {
        let bytes = Array(data[data.startIndex.advanced(by: range.lowerBound)..<data.startIndex.advanced(by: range.upperBound)])
        guard bytes.count >= 28 else {
            throw KagiError.invalidInput("Truncated Mach-O header.")
        }
        let magic = readUInt32LE(bytes, 0)
        let is64: Bool
        let swap: Bool
        switch magic {
        case mhMagic64: is64 = true; swap = false
        case mhCigam64: is64 = true; swap = true
        case mhMagic32: is64 = false; swap = false
        case mhCigam32: is64 = false; swap = true
        default:
            throw KagiError.invalidInput("Unsupported Mach-O slice magic.")
        }

        let headerSize = is64 ? 32 : 28
        guard bytes.count >= headerSize else {
            throw KagiError.invalidInput("Truncated Mach-O header.")
        }

        let cpuType = swap ? readUInt32BE(bytes, 4) : readUInt32LE(bytes, 4)
        let ncmds = Int(swap ? readUInt32BE(bytes, 16) : readUInt32LE(bytes, 16))
        let sizeofcmds = Int(swap ? readUInt32BE(bytes, 20) : readUInt32LE(bytes, 20))
        guard headerSize + sizeofcmds <= bytes.count else {
            throw KagiError.invalidInput("Mach-O load commands exceed slice bounds.")
        }

        let archName = describeArchitecture(cpuType: cpuType)
        var installName: String?
        var linked: [String] = []
        var rpaths: [String] = []
        var encrypted = false

        var cursor = headerSize
        let commandsEnd = headerSize + sizeofcmds
        for _ in 0..<ncmds {
            guard cursor + 8 <= commandsEnd else {
                throw KagiError.invalidInput("Truncated Mach-O load command.")
            }
            let cmd = swap ? readUInt32BE(bytes, cursor) : readUInt32LE(bytes, cursor)
            let cmdsize = Int(swap ? readUInt32BE(bytes, cursor + 4) : readUInt32LE(bytes, cursor + 4))
            guard cmdsize >= 8, cursor + cmdsize <= commandsEnd else {
                throw KagiError.invalidInput("Invalid Mach-O load command size.")
            }

            switch cmd {
            case lcLoadDylib, lcLoadWeakDylib, lcReexportDylib, lcLazyLoadDylib, lcLoadUpwardDylib:
                if cmdsize >= 24 {
                    let strOffset = Int(swap ? readUInt32BE(bytes, cursor + 8) : readUInt32LE(bytes, cursor + 8))
                    if let str = readCString(bytes, commandOffset: cursor, commandSize: cmdsize, stringOffset: strOffset) {
                        linked.append(str)
                    }
                }
            case lcIdDylib:
                if cmdsize >= 24 {
                    let strOffset = Int(swap ? readUInt32BE(bytes, cursor + 8) : readUInt32LE(bytes, cursor + 8))
                    installName = readCString(bytes, commandOffset: cursor, commandSize: cmdsize, stringOffset: strOffset)
                }
            case lcRpath:
                if cmdsize >= 12 {
                    let strOffset = Int(swap ? readUInt32BE(bytes, cursor + 8) : readUInt32LE(bytes, cursor + 8))
                    if let str = readCString(bytes, commandOffset: cursor, commandSize: cmdsize, stringOffset: strOffset) {
                        rpaths.append(str)
                    }
                }
            case lcEncryptionInfo, lcEncryptionInfo64:
                if cmdsize >= 20 {
                    let cryptID = swap ? readUInt32BE(bytes, cursor + 16) : readUInt32LE(bytes, cursor + 16)
                    if cryptID != 0 {
                        encrypted = true
                    }
                }
            default:
                break
            }

            cursor += cmdsize
        }

        return SliceSummary(
            architecture: archName,
            installName: installName,
            linkedLibraries: linked,
            rpaths: rpaths,
            isEncrypted: encrypted
        )
    }

    private static func mutate64BitSlices(
        in data: Data,
        mutator: (inout [UInt8]) throws -> Void
    ) throws -> Data {
        var fullBytes = [UInt8](data)
        let ranges = try sliceRanges(in: data)
        guard !ranges.isEmpty else {
            throw KagiError.invalidInput("Not a Mach-O binary.")
        }

        for range in ranges {
            var slice = Array(fullBytes[range])
            if slice.count >= 32 && readUInt32LE(slice, 0) == mhMagic64 {
                try mutator(&slice)
                guard slice.count == range.count else {
                    throw KagiError.invalidInput("Mach-O slice size changed unexpectedly.")
                }
                fullBytes.replaceSubrange(range, with: slice)
            }
        }

        return Data(fullBytes)
    }

    private static func minimumFirstSectionOffset(in bytes: [UInt8], headerSize: Int, ncmds: Int, sizeofcmds: Int) -> Int {
        var minOffset = bytes.count
        var cursor = headerSize
        let end = headerSize + sizeofcmds
        for _ in 0..<ncmds {
            guard cursor + 8 <= end else { break }
            let cmd = readUInt32LE(bytes, cursor)
            let cmdsize = Int(readUInt32LE(bytes, cursor + 4))
            guard cmdsize >= 8, cursor + cmdsize <= end else { break }

            if cmd == lcSegment64 && cmdsize >= 72 {
                let nsects = Int(readUInt32LE(bytes, cursor + 64))
                for sIdx in 0..<nsects {
                    let sectBase = cursor + 72 + sIdx * 80
                    guard sectBase + 80 <= cursor + cmdsize else { break }
                    let sectOffset = Int(readUInt32LE(bytes, sectBase + 48))
                    let sectSize = readUInt64LE(bytes, sectBase + 40)
                    if sectOffset > 0 && sectSize > 0 && sectOffset < minOffset {
                        minOffset = sectOffset
                    }
                }
            }
            cursor += cmdsize
        }
        return minOffset
    }

    private static func injectLoadDylibIntoThin64(
        _ bytes: inout [UInt8],
        installPath: String,
        weak: Bool
    ) throws {
        let headerSize = 32
        let ncmds = Int(readUInt32LE(bytes, 16))
        let sizeofcmds = Int(readUInt32LE(bytes, 20))
        let existing = try parseSlice(in: Data(bytes), range: 0..<bytes.count)
        if existing.linkedLibraries.contains(installPath) {
            return
        }

        let cmdType = weak ? lcLoadWeakDylib : lcLoadDylib
        let newCmd = buildDylibCommand(cmd: cmdType, path: installPath, timestamp: 2, currentVersion: 0x00010000, compatVersion: 0x00010000)
        let maxHeaderEnd = minimumFirstSectionOffset(in: bytes, headerSize: headerSize, ncmds: ncmds, sizeofcmds: sizeofcmds)
        guard headerSize + sizeofcmds + newCmd.count <= maxHeaderEnd else {
            throw KagiError.invalidInput("Insufficient Mach-O header padding to inject \(installPath).")
        }

        let insertPos = headerSize + sizeofcmds
        bytes.replaceSubrange(insertPos..<(insertPos + newCmd.count), with: newCmd)
        writeUInt32LE(&bytes, 16, UInt32(ncmds + 1))
        writeUInt32LE(&bytes, 20, UInt32(sizeofcmds + newCmd.count))
    }

    private static func ensureRpathInThin64(
        _ bytes: inout [UInt8],
        rpath: String
    ) throws {
        let headerSize = 32
        let ncmds = Int(readUInt32LE(bytes, 16))
        let sizeofcmds = Int(readUInt32LE(bytes, 20))
        let existing = try parseSlice(in: Data(bytes), range: 0..<bytes.count)
        if existing.rpaths.contains(rpath) {
            return
        }

        let newCmd = buildRpathCommand(path: rpath)
        let maxHeaderEnd = minimumFirstSectionOffset(in: bytes, headerSize: headerSize, ncmds: ncmds, sizeofcmds: sizeofcmds)
        guard headerSize + sizeofcmds + newCmd.count <= maxHeaderEnd else {
            throw KagiError.invalidInput("Insufficient Mach-O header padding to add LC_RPATH \(rpath).")
        }

        let insertPos = headerSize + sizeofcmds
        bytes.replaceSubrange(insertPos..<(insertPos + newCmd.count), with: newCmd)
        writeUInt32LE(&bytes, 16, UInt32(ncmds + 1))
        writeUInt32LE(&bytes, 20, UInt32(sizeofcmds + newCmd.count))
    }

    private static func rewriteDylibsInThin64(
        _ bytes: inout [UInt8],
        transform: (String) -> String
    ) throws {
        let headerSize = 32
        let ncmds = Int(readUInt32LE(bytes, 16))
        let sizeofcmds = Int(readUInt32LE(bytes, 20))
        let maxHeaderEnd = minimumFirstSectionOffset(in: bytes, headerSize: headerSize, ncmds: ncmds, sizeofcmds: sizeofcmds)

        var rebuiltCommands: [UInt8] = []
        rebuiltCommands.reserveCapacity(sizeofcmds + 128)
        var cursor = headerSize
        let end = headerSize + sizeofcmds
        var changed = false

        for _ in 0..<ncmds {
            guard cursor + 8 <= end else { break }
            let cmd = readUInt32LE(bytes, cursor)
            let cmdsize = Int(readUInt32LE(bytes, cursor + 4))
            guard cmdsize >= 8, cursor + cmdsize <= end else { break }

            if [lcLoadDylib, lcLoadWeakDylib, lcReexportDylib, lcLazyLoadDylib, lcLoadUpwardDylib].contains(cmd), cmdsize >= 24 {
                let strOffset = Int(readUInt32LE(bytes, cursor + 8))
                let timestamp = readUInt32LE(bytes, cursor + 12)
                let currentVer = readUInt32LE(bytes, cursor + 16)
                let compatVer = readUInt32LE(bytes, cursor + 20)
                if let currentPath = readCString(bytes, commandOffset: cursor, commandSize: cmdsize, stringOffset: strOffset) {
                    let updatedPath = transform(currentPath)
                    if updatedPath != currentPath {
                        changed = true
                        let replacement = buildDylibCommand(
                            cmd: cmd,
                            path: updatedPath,
                            timestamp: timestamp,
                            currentVersion: currentVer,
                            compatVersion: compatVer
                        )
                        rebuiltCommands.append(contentsOf: replacement)
                        cursor += cmdsize
                        continue
                    }
                }
            }

            rebuiltCommands.append(contentsOf: bytes[cursor..<(cursor + cmdsize)])
            cursor += cmdsize
        }

        guard changed else { return }
        guard headerSize + rebuiltCommands.count <= maxHeaderEnd else {
            throw KagiError.invalidInput("Rewritten dylib load commands exceed Mach-O header padding.")
        }

        let clearEnd = max(headerSize + sizeofcmds, headerSize + rebuiltCommands.count)
        for idx in headerSize..<clearEnd {
            bytes[idx] = 0
        }
        bytes.replaceSubrange(headerSize..<(headerSize + rebuiltCommands.count), with: rebuiltCommands)
        writeUInt32LE(&bytes, 20, UInt32(rebuiltCommands.count))
    }

    private static func rewriteInstallNameInThin64(
        _ bytes: inout [UInt8],
        newInstallName: String
    ) throws {
        let headerSize = 32
        let ncmds = Int(readUInt32LE(bytes, 16))
        let sizeofcmds = Int(readUInt32LE(bytes, 20))
        let maxHeaderEnd = minimumFirstSectionOffset(in: bytes, headerSize: headerSize, ncmds: ncmds, sizeofcmds: sizeofcmds)

        var rebuiltCommands: [UInt8] = []
        var cursor = headerSize
        let end = headerSize + sizeofcmds
        var changed = false

        for _ in 0..<ncmds {
            guard cursor + 8 <= end else { break }
            let cmd = readUInt32LE(bytes, cursor)
            let cmdsize = Int(readUInt32LE(bytes, cursor + 4))
            guard cmdsize >= 8, cursor + cmdsize <= end else { break }

            if cmd == lcIdDylib && cmdsize >= 24 {
                let timestamp = readUInt32LE(bytes, cursor + 12)
                let currentVer = readUInt32LE(bytes, cursor + 16)
                let compatVer = readUInt32LE(bytes, cursor + 20)
                let replacement = buildDylibCommand(
                    cmd: lcIdDylib,
                    path: newInstallName,
                    timestamp: timestamp,
                    currentVersion: currentVer,
                    compatVersion: compatVer
                )
                rebuiltCommands.append(contentsOf: replacement)
                changed = true
            } else {
                rebuiltCommands.append(contentsOf: bytes[cursor..<(cursor + cmdsize)])
            }
            cursor += cmdsize
        }

        guard changed else { return }
        guard headerSize + rebuiltCommands.count <= maxHeaderEnd else {
            throw KagiError.invalidInput("Rewritten LC_ID_DYLIB exceeds Mach-O header padding.")
        }
        let clearEnd = max(headerSize + sizeofcmds, headerSize + rebuiltCommands.count)
        for idx in headerSize..<clearEnd {
            bytes[idx] = 0
        }
        bytes.replaceSubrange(headerSize..<(headerSize + rebuiltCommands.count), with: rebuiltCommands)
        writeUInt32LE(&bytes, 20, UInt32(rebuiltCommands.count))
    }

    private static func patchBuildVersionSDKInThin64(_ bytes: inout [UInt8], sdkVersion: UInt32) {
        let headerSize = 32
        let ncmds = Int(readUInt32LE(bytes, 16))
        let sizeofcmds = Int(readUInt32LE(bytes, 20))
        var cursor = headerSize
        let end = headerSize + sizeofcmds
        for _ in 0..<ncmds {
            guard cursor + 8 <= end else { break }
            let cmd = readUInt32LE(bytes, cursor)
            let cmdsize = Int(readUInt32LE(bytes, cursor + 4))
            guard cmdsize >= 8, cursor + cmdsize <= end else { break }
            if cmd == lcBuildVersion && cmdsize >= 24 {
                writeUInt32LE(&bytes, cursor + 16, sdkVersion)
            }
            cursor += cmdsize
        }
    }

    private static func buildDylibCommand(
        cmd: UInt32,
        path: String,
        timestamp: UInt32,
        currentVersion: UInt32,
        compatVersion: UInt32
    ) -> [UInt8] {
        let pathUTF8 = Array(path.utf8) + [0]
        let unalignedSize = 24 + pathUTF8.count
        let alignedSize = (unalignedSize + 7) & ~7
        var buf = [UInt8](repeating: 0, count: alignedSize)
        writeUInt32LE(&buf, 0, cmd)
        writeUInt32LE(&buf, 4, UInt32(alignedSize))
        writeUInt32LE(&buf, 8, 24)
        writeUInt32LE(&buf, 12, timestamp)
        writeUInt32LE(&buf, 16, currentVersion)
        writeUInt32LE(&buf, 20, compatVersion)
        buf.replaceSubrange(24..<(24 + pathUTF8.count), with: pathUTF8)
        return buf
    }

    private static func buildRpathCommand(path: String) -> [UInt8] {
        let pathUTF8 = Array(path.utf8) + [0]
        let unalignedSize = 12 + pathUTF8.count
        let alignedSize = (unalignedSize + 7) & ~7
        var buf = [UInt8](repeating: 0, count: alignedSize)
        writeUInt32LE(&buf, 0, lcRpath)
        writeUInt32LE(&buf, 4, UInt32(alignedSize))
        writeUInt32LE(&buf, 8, 12)
        buf.replaceSubrange(12..<(12 + pathUTF8.count), with: pathUTF8)
        return buf
    }

    private static func describeArchitecture(cpuType: UInt32) -> String {
        switch cpuType {
        case 0x0100000C: "arm64"
        case 0x01000007: "x86_64"
        case 0x0000000C: "armv7"
        case 0x00000007: "i386"
        default: String(format: "cpu-0x%08X", cpuType)
        }
    }

    private static func readCString(
        _ bytes: [UInt8],
        commandOffset: Int,
        commandSize: Int,
        stringOffset: Int
    ) -> String? {
        guard stringOffset >= 8, stringOffset < commandSize else { return nil }
        let start = commandOffset + stringOffset
        let end = commandOffset + commandSize
        var raw: [UInt8] = []
        for idx in start..<end {
            let byte = bytes[idx]
            if byte == 0 { break }
            raw.append(byte)
        }
        return String(bytes: raw, encoding: .utf8)
    }

    private static func readUInt32LE(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    private static func readUInt32BE(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
    }

    private static func readUInt64LE(_ bytes: [UInt8], _ offset: Int) -> UInt64 {
        UInt64(readUInt32LE(bytes, offset)) | (UInt64(readUInt32LE(bytes, offset + 4)) << 32)
    }

    private static func writeUInt32LE(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt32) {
        bytes[offset] = UInt8(value & 0xFF)
        bytes[offset + 1] = UInt8((value >> 8) & 0xFF)
        bytes[offset + 2] = UInt8((value >> 16) & 0xFF)
        bytes[offset + 3] = UInt8((value >> 24) & 0xFF)
    }
}
