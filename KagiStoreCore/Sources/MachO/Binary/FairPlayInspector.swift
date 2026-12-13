// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation

/// Reads `LC_ENCRYPTION_INFO_64` before signing so App Store encrypted IPAs are rejected
/// with a precise reason instead of failing later inside the signer.
public struct FairPlayInspector: Sendable {
    /// Encryption state for one Mach-O slice.
    public struct SliceReport: Sendable, Equatable, Identifiable {
        public var id: String { "\(architecture)-\(cryptOffset)" }
        public let architecture: String
        public let cryptID: UInt32
        public let cryptOffset: UInt32
        public let cryptSize: UInt32

        public var isEncrypted: Bool { cryptID != 0 }
    }

    /// Aggregate verdict for a thin or universal binary.
    public struct Report: Sendable, Equatable {
        public let slices: [SliceReport]

        public var isFairPlayEncrypted: Bool { slices.contains { $0.isEncrypted } }
        public var encryptedCount: Int { slices.filter { $0.isEncrypted }.count }

        public var summary: String {
            guard !slices.isEmpty else { return "No Mach-O encryption load commands were found." }
            if isFairPlayEncrypted {
                return "\(encryptedCount) of \(slices.count) slice(s) are FairPlay encrypted "
                    + "and must be decrypted before signing."
            }
            return "Binary is not FairPlay encrypted; safe to sign."
        }

        public init(slices: [SliceReport] = []) {
            self.slices = slices
        }
    }

    /// Thrown by ``assertDecrypted(appBundleURL:)`` when encrypted content is present.
    public struct EncryptionDetected: LocalizedError, Equatable {
        public let binaryName: String
        public let report: Report

        public var errorDescription: String? {
            "\(binaryName) is encrypted with Apple FairPlay DRM. Provide a decrypted build before signing."
        }
    }

    private static let lcEncryptionInfo: UInt32 = 0x00000021
    private static let lcEncryptionInfo64: UInt32 = 0x0000002C
    private static let fatMagic: UInt32 = 0xCAFEBABE
    private static let fatCigam: UInt32 = 0xBEBAFECA

    public init() {}

    /// Inspects a binary on disk.
    public func inspect(binaryURL: URL) throws -> Report {
        try inspect(data: Data(contentsOf: binaryURL))
    }

    /// Inspects raw Mach-O bytes, walking every slice of a universal archive.
    public func inspect(data: Data) throws -> Report {
        let bytes = [UInt8](data)
        var slices: [SliceReport] = []
        for range in try Self.sliceRanges(bytes) {
            let parsed = try Self.parseSlice(Array(bytes[range]))
            slices.append(contentsOf: parsed)
        }
        return Report(slices: slices)
    }

    /// Convenience predicate used by pre-sign validation.
    public func isEncrypted(binaryURL: URL) -> Bool {
        (try? inspect(binaryURL: binaryURL))?.isFairPlayEncrypted ?? false
    }

    /// Inspects an unpacked `.app` bundle and returns every encrypted binary it contains.
    public func encryptedBinaries(inAppBundle appBundleURL: URL) -> [FairPlayIssue] {
        let fileManager = FileManager.default
        var issues: [FairPlayIssue] = []
        let executables = Self.candidateBinaries(in: appBundleURL, fileManager: fileManager)
        for binary in executables {
            guard let report = try? inspect(binaryURL: binary), report.isFairPlayEncrypted else { continue }
            issues.append(FairPlayIssue(binaryURL: binary, report: report))
        }
        return issues
    }

    /// Throws ``EncryptionDetected`` before a signing run if any slice is encrypted.
    public func assertDecrypted(appBundleURL: URL) throws {
        guard let issue = encryptedBinaries(inAppBundle: appBundleURL).first else { return }
        throw EncryptionDetected(binaryName: issue.binaryURL.lastPathComponent, report: issue.report)
    }

    /// One encrypted binary discovered inside an app bundle.
    public struct FairPlayIssue: Sendable, Equatable {
        public let binaryURL: URL
        public let report: Report

        public init(binaryURL: URL, report: Report) {
            self.binaryURL = binaryURL
            self.report = report
        }
    }

    private static func candidateBinaries(in appBundleURL: URL, fileManager: FileManager) -> [URL] {
        var binaries: [URL] = []
        for folder in ["Frameworks", "PlugIns", "Extensions", "Watch"] {
            let directory = appBundleURL.appendingPathComponent(folder, isDirectory: true)
            guard let enumerator = fileManager.enumerator(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey]
            ) else { continue }
            for case let url as URL in enumerator {
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
                if values?.isDirectory != true, url.pathExtension.lowercased() == "dylib" {
                    binaries.append(url)
                }
                if url.pathExtension.lowercased() == "app" || url.pathExtension.lowercased() == "framework",
                   let executable = frameworkOrBundleExecutable(at: url) {
                    binaries.append(executable)
                    enumerator.skipDescendants()
                }
            }
        }
        if let executable = frameworkOrBundleExecutable(at: appBundleURL) {
            binaries.insert(executable, at: 0)
        }
        return binaries
    }

    private static func frameworkOrBundleExecutable(at bundleURL: URL) -> URL? {
        let infoURL = bundleURL.appendingPathComponent("Info.plist")
        if let data = try? Data(contentsOf: infoURL),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
           let executable = plist["CFBundleExecutable"] as? String,
           !executable.isEmpty {
            let url = bundleURL.appendingPathComponent(executable)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
        if bundleURL.pathExtension.lowercased() == "framework" {
            let candidate = bundleURL.appendingPathComponent(bundleURL.deletingPathExtension().lastPathComponent)
            return FileManager.default.fileExists(atPath: candidate.path) ? candidate : nil
        }
        return nil
    }

    private static func sliceRanges(_ bytes: [UInt8]) throws -> [Range<Int>] {
        guard bytes.count >= 28 else { throw KagiError.invalidInput("Truncated Mach-O header.") }
        let magicBE = readUInt32BE(bytes, 0)
        let magicLE = readUInt32LE(bytes, 0)
        if magicBE == fatMagic || magicLE == fatCigam {
            let bigEndian = magicBE == fatMagic
            let count = Int(bigEndian ? readUInt32BE(bytes, 4) : readUInt32LE(bytes, 4))
            guard count > 0, count <= 16, 8 + count * 20 <= bytes.count else {
                throw KagiError.invalidInput("Malformed universal Mach-O header.")
            }
            var ranges: [Range<Int>] = []
            for index in 0..<count {
                let entry = 8 + index * 20
                let offset = Int(bigEndian ? readUInt32BE(bytes, entry + 8) : readUInt32LE(bytes, entry + 8))
                let size = Int(bigEndian ? readUInt32BE(bytes, entry + 12) : readUInt32LE(bytes, entry + 12))
                guard offset >= 0, size >= 28, offset + size <= bytes.count else {
                    throw KagiError.invalidInput("Universal Mach-O slice exceeds file bounds.")
                }
                ranges.append(offset..<(offset + size))
            }
            return ranges
        }
        return [0..<bytes.count]
    }

    private struct MachOHeader {
        let headerSize: Int
        let swap: Bool
        let cpuType: UInt32
        let commandCount: Int
        let commandBytes: Int
    }

    private static func parseSlice(_ bytes: [UInt8]) throws -> [SliceReport] {
        let header = try parseMachOHeader(bytes)
        let architecture = architectureName(cpuType: header.cpuType)
        var cursor = header.headerSize
        let end = header.headerSize + header.commandBytes
        var reports: [SliceReport] = []

        for _ in 0..<header.commandCount {
            guard cursor + 8 <= end else {
                throw KagiError.invalidInput("Truncated Mach-O load command.")
            }
            let command = header.swap ? readUInt32BE(bytes, cursor) : readUInt32LE(bytes, cursor)
            let size = Int(header.swap ? readUInt32BE(bytes, cursor + 4) : readUInt32LE(bytes, cursor + 4))
            guard size >= 8, cursor + size <= end else {
                throw KagiError.invalidInput("Invalid Mach-O load command size.")
            }
            if command == lcEncryptionInfo || command == lcEncryptionInfo64 {
                reports.append(
                    parseEncryptionCommand(
                        in: bytes,
                        offset: cursor,
                        swap: header.swap,
                        architecture: architecture
                    )
                )
            }
            cursor += size
        }

        guard !reports.isEmpty else {
            return [SliceReport(architecture: architecture, cryptID: 0, cryptOffset: 0, cryptSize: 0)]
        }
        return reports
    }

    private static func parseMachOHeader(_ bytes: [UInt8]) throws -> MachOHeader {
        guard bytes.count >= 28 else { throw KagiError.invalidInput("Truncated Mach-O header.") }
        let magic = readUInt32LE(bytes, 0)
        let headerSize: Int
        let swap: Bool
        switch magic {
        case 0xFEEDFACF:
            headerSize = 32
            swap = false
        case 0xCFFAEDFE:
            headerSize = 32
            swap = true
        case 0xFEEDFACE:
            headerSize = 28
            swap = false
        case 0xCEFAEDFE:
            headerSize = 28
            swap = true
        default:
            throw KagiError.invalidInput("Unsupported Mach-O slice magic.")
        }
        guard bytes.count >= headerSize else { throw KagiError.invalidInput("Truncated Mach-O header.") }
        let cpuType = swap ? readUInt32BE(bytes, 4) : readUInt32LE(bytes, 4)
        let commandCount = Int(swap ? readUInt32BE(bytes, 16) : readUInt32LE(bytes, 16))
        let commandBytes = Int(swap ? readUInt32BE(bytes, 20) : readUInt32LE(bytes, 20))
        guard headerSize + commandBytes <= bytes.count else {
            throw KagiError.invalidInput("Mach-O load commands exceed slice bounds.")
        }
        return MachOHeader(
            headerSize: headerSize,
            swap: swap,
            cpuType: cpuType,
            commandCount: commandCount,
            commandBytes: commandBytes
        )
    }

    private static func parseEncryptionCommand(
        in bytes: [UInt8],
        offset: Int,
        swap: Bool,
        architecture: String
    ) -> SliceReport {
        let cryptOffset = swap ? readUInt32BE(bytes, offset + 8) : readUInt32LE(bytes, offset + 8)
        let cryptSize = swap ? readUInt32BE(bytes, offset + 12) : readUInt32LE(bytes, offset + 12)
        let cryptID = swap ? readUInt32BE(bytes, offset + 16) : readUInt32LE(bytes, offset + 16)
        return SliceReport(
            architecture: architecture,
            cryptID: cryptID,
            cryptOffset: cryptOffset,
            cryptSize: cryptSize
        )
    }

    private static func architectureName(cpuType: UInt32) -> String {
        switch cpuType & 0x00FF_FFFF {
        case 0x0000_000C: "arm64"
        case 0x0000_0007: "i386"
        case 0x0100_0007: "x86_64"
        case 0x0000_0009: "armv7"
        case 0x0000_000A: "armv7s"
        case 0x0000_000B: "armv7k"
        case 0x0200_000C: "arm64e"
        default: "cpu_\(cpuType)"
        }
    }

    private static func readUInt16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
    }

    private static func readUInt32LE(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(readUInt16(bytes, offset)) | UInt32(readUInt16(bytes, offset + 2)) << 16
    }

    private static func readUInt32BE(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        let firstByte = UInt32(bytes[offset]) << 24
        let secondByte = UInt32(bytes[offset + 1]) << 16
        let thirdByte = UInt32(bytes[offset + 2]) << 8
        let fourthByte = UInt32(bytes[offset + 3])
        return firstByte | secondByte | thirdByte | fourthByte
    }
}
