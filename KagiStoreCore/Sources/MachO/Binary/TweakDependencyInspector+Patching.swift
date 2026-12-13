// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation

// MARK: - Mach-O Load Command Patching

extension TweakDependencyInspector {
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

// / Rewrites matching `LC_LOAD_*DYLIB` paths in all 64-bit slices, resizing load commands safely within header
    // padding.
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

    static func mutate64BitSlices(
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

    static func minimumFirstSectionOffset(
        in bytes: [UInt8],
        headerSize: Int,
        ncmds: Int,
        sizeofcmds: Int
    ) -> Int {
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

    static func injectLoadDylibIntoThin64(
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
        let newCmd = buildDylibCommand(cmd: cmdType,
                                       path: installPath,
                                       timestamp: 2,
                                       currentVersion: 0x00010000,
                                       compatVersion: 0x00010000)
        let maxHeaderEnd = minimumFirstSectionOffset(in: bytes,
                                                     headerSize: headerSize,
                                                     ncmds: ncmds,
                                                     sizeofcmds: sizeofcmds)
        guard headerSize + sizeofcmds + newCmd.count <= maxHeaderEnd else {
            throw KagiError.invalidInput("Insufficient Mach-O header padding to inject \(installPath).")
        }

        let insertPos = headerSize + sizeofcmds
        bytes.replaceSubrange(insertPos..<(insertPos + newCmd.count), with: newCmd)
        writeUInt32LE(&bytes, 16, UInt32(ncmds + 1))
        writeUInt32LE(&bytes, 20, UInt32(sizeofcmds + newCmd.count))
    }

    static func ensureRpathInThin64(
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
        let maxHeaderEnd = minimumFirstSectionOffset(in: bytes,
                                                     headerSize: headerSize,
                                                     ncmds: ncmds,
                                                     sizeofcmds: sizeofcmds)
        guard headerSize + sizeofcmds + newCmd.count <= maxHeaderEnd else {
            throw KagiError.invalidInput("Insufficient Mach-O header padding to add LC_RPATH \(rpath).")
        }

        let insertPos = headerSize + sizeofcmds
        bytes.replaceSubrange(insertPos..<(insertPos + newCmd.count), with: newCmd)
        writeUInt32LE(&bytes, 16, UInt32(ncmds + 1))
        writeUInt32LE(&bytes, 20, UInt32(sizeofcmds + newCmd.count))
    }

    static func rewriteDylibsInThin64(
        _ bytes: inout [UInt8],
        transform: (String) -> String
    ) throws {
        let headerSize = 32
        let ncmds = Int(readUInt32LE(bytes, 16))
        let sizeofcmds = Int(readUInt32LE(bytes, 20))
        let maxHeaderEnd = minimumFirstSectionOffset(
            in: bytes,
            headerSize: headerSize,
            ncmds: ncmds,
            sizeofcmds: sizeofcmds
        )

        var rebuiltCommands: [UInt8] = []
        rebuiltCommands.reserveCapacity(sizeofcmds + 128)
        var cursor = headerSize
        let end = headerSize + sizeofcmds
        var changed = false

        for _ in 0..<ncmds {
            guard cursor + 8 <= end else { break }
            let command = readUInt32LE(bytes, cursor)
            let commandSize = Int(readUInt32LE(bytes, cursor + 4))
            guard commandSize >= 8, cursor + commandSize <= end else { break }

            if let replacement = transformedDylibCommand(
                from: bytes,
                command: command,
                offset: cursor,
                commandSize: commandSize,
                transform: transform
            ) {
                changed = true
                rebuiltCommands.append(contentsOf: replacement)
            } else {
                rebuiltCommands.append(contentsOf: bytes[cursor..<(cursor + commandSize)])
            }
            cursor += commandSize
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

    private static func transformedDylibCommand(
        from bytes: [UInt8],
        command: UInt32,
        offset: Int,
        commandSize: Int,
        transform: (String) -> String
    ) -> [UInt8]? {
        guard isDylibLoadCommand(command), commandSize >= 24,
              let currentPath = readCString(
                  bytes,
                  commandOffset: offset,
                  commandSize: commandSize,
                  stringOffset: Int(readUInt32LE(bytes, offset + 8))
              ) else {
            return nil
        }
        let updatedPath = transform(currentPath)
        guard updatedPath != currentPath else { return nil }
        return buildDylibCommand(
            cmd: command,
            path: updatedPath,
            timestamp: readUInt32LE(bytes, offset + 12),
            currentVersion: readUInt32LE(bytes, offset + 16),
            compatVersion: readUInt32LE(bytes, offset + 20)
        )
    }

    private static func isDylibLoadCommand(_ command: UInt32) -> Bool {
        switch command {
        case lcLoadDylib, lcLoadWeakDylib, lcReexportDylib, lcLazyLoadDylib, lcLoadUpwardDylib:
            true
        default:
            false
        }
    }

    static func rewriteInstallNameInThin64(
        _ bytes: inout [UInt8],
        newInstallName: String
    ) throws {
        let headerSize = 32
        let ncmds = Int(readUInt32LE(bytes, 16))
        let sizeofcmds = Int(readUInt32LE(bytes, 20))
        let maxHeaderEnd = minimumFirstSectionOffset(in: bytes,
                                                     headerSize: headerSize,
                                                     ncmds: ncmds,
                                                     sizeofcmds: sizeofcmds)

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

    static func patchBuildVersionSDKInThin64(_ bytes: inout [UInt8], sdkVersion: UInt32) {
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

    static func buildDylibCommand(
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

    static func buildRpathCommand(path: String) -> [UInt8] {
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

    static func describeArchitecture(cpuType: UInt32) -> String {
        switch cpuType {
        case 0x0100000C: "arm64"
        case 0x01000007: "x86_64"
        case 0x0000000C: "armv7"
        case 0x00000007: "i386"
        default: String(format: "cpu-0x%08X", cpuType)
        }
    }

    static func readCString(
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

    static func readUInt32LE(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    static func readUInt32BE(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
    }

    static func readUInt64LE(_ bytes: [UInt8], _ offset: Int) -> UInt64 {
        UInt64(readUInt32LE(bytes, offset)) | (UInt64(readUInt32LE(bytes, offset + 4)) << 32)
    }

    static func writeUInt32LE(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt32) {
        bytes[offset] = UInt8(value & 0xFF)
        bytes[offset + 1] = UInt8((value >> 8) & 0xFF)
        bytes[offset + 2] = UInt8((value >> 16) & 0xFF)
        bytes[offset + 3] = UInt8((value >> 24) & 0xFF)
    }
}
