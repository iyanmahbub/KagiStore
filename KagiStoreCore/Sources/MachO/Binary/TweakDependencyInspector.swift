// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation

// / Parses and patches 64-bit and fat Mach-O binaries (`LC_LOAD_DYLIB`, `LC_LOAD_WEAK_DYLIB`, `LC_RPATH`,
// `LC_ID_DYLIB`, `LC_ENCRYPTION_INFO_64`, and `LC_BUILD_VERSION`).
public struct TweakDependencyInspector: Sendable {
    public init() {}

    static let mhMagic64: UInt32 = 0xFEEDFACF
    static let mhCigam64: UInt32 = 0xCFFAEDFE
    static let mhMagic32: UInt32 = 0xFEEDFACE
    static let mhCigam32: UInt32 = 0xCEFAEDFE
    static let fatMagic: UInt32 = 0xCAFEBABE
    static let fatCigam: UInt32 = 0xBEBAFECA

    static let lcLoadDylib: UInt32 = 0x0000000C
    static let lcIdDylib: UInt32 = 0x0000000D
    static let lcLoadWeakDylib: UInt32 = 0x80000018
    static let lcReexportDylib: UInt32 = 0x8000001F
    static let lcLazyLoadDylib: UInt32 = 0x00000020
    static let lcLoadUpwardDylib: UInt32 = 0x80000023
    static let lcRpath: UInt32 = 0x8000001C
    static let lcEncryptionInfo: UInt32 = 0x00000021
    static let lcEncryptionInfo64: UInt32 = 0x0000002C
    static let lcVersionMinMacOSX: UInt32 = 0x00000024
    static let lcVersionMinIPhoneOS: UInt32 = 0x00000025
    static let lcVersionMinTVOS: UInt32 = 0x0000002F
    static let lcVersionMinWatchOS: UInt32 = 0x00000030
    static let lcBuildVersion: UInt32 = 0x00000032
    static let lcSegment64: UInt32 = 0x00000019

    private static let substrateIndicators = [
        "cydiasubstrate",
        "libsubstrate",
        "libhooker",
        "libsubstitute",
        "libellekit"
    ]

    /// Inspects a Mach-O binary on disk and returns its linked libraries, runtime paths, and loader requirement.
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

    /// Returns platform and minimum-OS metadata from every supported Mach-O slice.
    public func inspectBuildMetadata(machOData data: Data) throws -> [MachOBuildMetadata] {
        try Self.sliceRanges(in: data).compactMap { range in
            let slice = try Self.parseSlice(in: data, range: range)
            guard let minimumOSVersion = slice.minimumOSVersion else { return nil }
            return MachOBuildMetadata(
                architecture: slice.architecture,
                platform: slice.platformName,
                minimumOSVersion: minimumOSVersion,
                sdkVersion: slice.sdkVersion
            )
        }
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
}
