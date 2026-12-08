// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreDomain

extension TweakDependencyInspector {
    /// Rewrites iOS deployment-target load commands before the app is re-signed.
    public static func patchMinimumOSVersion(in data: Data, version: String) throws -> Data {
        let packedVersion = try packedMinimumOSVersion(version)
        return try mutate64BitSlices(in: data) { sliceBytes in
            try patchMinimumOSVersionInThin64(&sliceBytes, version: packedVersion)
        }
    }

    static func packedMinimumOSVersion(_ value: String) throws -> UInt32 {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count),
              parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }),
              let major = UInt32(parts[0]),
              major <= 0xFFFF else {
            throw KagiError.invalidInput("Minimum iOS version must be a dotted numeric value such as 15.0.")
        }
        let minor = parts.count > 1 ? UInt32(parts[1]) : 0
        let patch = parts.count > 2 ? UInt32(parts[2]) : 0
        guard let minor, let patch, minor <= 0xFF, patch <= 0xFF else {
            throw KagiError.invalidInput("Minimum iOS version components must fit the Mach-O version format.")
        }
        return (major << 16) | (minor << 8) | patch
    }

    static func patchMinimumOSVersionInThin64(_ bytes: inout [UInt8], version: UInt32) throws {
        let commandCount = Int(readUInt32LE(bytes, 16))
        let commandBytes = Int(readUInt32LE(bytes, 20))
        var cursor = 32
        let commandsEnd = cursor + commandBytes
        for _ in 0..<commandCount {
            guard cursor + 8 <= commandsEnd else {
                throw KagiError.invalidInput("Truncated Mach-O minimum-version load command.")
            }
            let command = readUInt32LE(bytes, cursor)
            let size = Int(readUInt32LE(bytes, cursor + 4))
            guard size >= 8, cursor + size <= commandsEnd else {
                throw KagiError.invalidInput("Invalid Mach-O minimum-version load command size.")
            }
            if command == lcVersionMinIPhoneOS, size >= 16 {
                writeUInt32LE(&bytes, cursor + 8, version)
            } else if command == lcBuildVersion, size >= 24 {
                patchBuildVersionMinimumOS(&bytes, commandOffset: cursor, commandSize: size, version: version)
            }
            cursor += size
        }
    }

    private static func patchBuildVersionMinimumOS(
        _ bytes: inout [UInt8],
        commandOffset: Int,
        commandSize: Int,
        version: UInt32
    ) {
        let platform = readUInt32LE(bytes, commandOffset + 8)
        guard (platform == 2 || platform == 7), commandSize >= 24 else { return }
        writeUInt32LE(&bytes, commandOffset + 12, version)
    }
}
