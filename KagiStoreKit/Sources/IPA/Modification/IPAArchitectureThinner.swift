//
//  IPAArchitectureThinner.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
//  A first-party operation over KagiStore's own parsers: the bounded ZIP
//  reader and writer (`FileBackedZipArchiveReader`, `ZipArchiveWriter`), the
//  universal container decoder (`MachOFatImage`), the thin-image parser
//  (`MachOImage`), and the package inspector (`IPAInspector`). No third-party
//  signer, Mach-O library, or external binary is involved.
//
//  The invariants this file exists to hold, in order:
//    1. Nothing is written until the source package has been re-read and
//       compared by SHA-256, so an input that changes mid-run fails.
//    2. A slice is only kept when it is a parseable thin image whose CPU type
//       and subtype match the container descriptor that pointed at it, and
//       exactly one slice may carry the requested architecture.
//    3. Every other slice must be readable before it is dropped; a container
//       with an unparseable member is refused rather than silently truncated.
//    4. The produced archive is fully extracted again and re-inspected, so a
//       repack defect surfaces before publication.
//    5. A seal invalidated by rewriting a binary is removed rather than left
//       claiming bytes that changed, and the result is marked as requiring a
//       fresh signature.

import CryptoKit
import Foundation

/// Produces a new IPA whose Mach-O images contain only one architecture.
///
/// This operation does not sign or install the result. When at least one
/// universal image is changed, stale bundle `_CodeSignature` seals are removed
/// and `Report.requiresResigning` is true. Embedded provisioning profiles are
/// preserved as untrusted package content; they do not authorize a future sign.
public struct IPAArchitectureThinner: Sendable {
    public struct Report: Sendable, Equatable {
        public let outputURL: URL
        public let architecture: String
        public let inspectedMachOCount: Int
        public let changedBinaryCount: Int
        public let removedArchitectures: [String]
        public let sourceSHA256: String
        public let outputSHA256: String
        public let requiresResigning: Bool

        public init(
            outputURL: URL, architecture: String, inspectedMachOCount: Int,
            changedBinaryCount: Int, removedArchitectures: [String],
            sourceSHA256: String, outputSHA256: String, requiresResigning: Bool
        ) {
            self.outputURL = outputURL
            self.architecture = architecture
            self.inspectedMachOCount = inspectedMachOCount
            self.changedBinaryCount = changedBinaryCount
            self.removedArchitectures = removedArchitectures
            self.sourceSHA256 = sourceSHA256
            self.outputSHA256 = outputSHA256
            self.requiresResigning = requiresResigning
        }
    }

    public enum ThinningError: Error, LocalizedError, Equatable {
        case invalidInput
        case invalidOutput
        case sameInputAndOutput
        case invalidArchitecture
        case noMachOBinaries
        case malformedMachO(String)
        case architectureUnavailable(path: String, requested: String, found: [String])
        case unsupportedMachO(String)
        case outputAlreadyExists
        case outputVerificationFailed(String)

        public var errorDescription: String? {
            switch self {
            case .invalidInput:
                "Choose a readable IPA or TIPA regular file."
            case .invalidOutput:
                "Choose an IPA or TIPA output path on the local file system."
            case .sameInputAndOutput:
                "Thinning always writes a separate package and cannot replace its input."
            case .invalidArchitecture:
                "The requested architecture contains invalid characters or exceeds the supported length."
            case .noMachOBinaries:
                "The package contains no supported Mach-O images to thin."
            case .malformedMachO(let path):
                "A recognized Mach-O image is malformed: \(path)."
            case .architectureUnavailable(let path, let requested, let found):
                "\(path) does not contain exactly one \(requested) slice (found: \(found.joined(separator: ", ")))."
            case .unsupportedMachO(let path):
                "The Mach-O format is not supported for safe thinning: \(path)."
            case .outputAlreadyExists:
                "The output file already exists; choose a new destination so it is not overwritten."
            case .outputVerificationFailed(let detail):
                "The thinned package did not pass output verification: \(detail)"
            }
        }
    }

    private struct BinaryResult {
        let data: Data
        let architectures: [String]
        let removed: [String]
        let changed: Bool
    }

    private struct TreeResult {
        let machOCount: Int
        let changedCount: Int
        let removedArchitectures: Set<String>
    }

    private let maximumMachOBytes: Int64

    /// - Parameter maximumMachOBytes: Upper bound for one Mach-O image that
    ///   must be materialized to select a slice.
    public init(maximumMachOBytes: Int64 = 512 * 1_024 * 1_024) {
        self.maximumMachOBytes = maximumMachOBytes
    }

    /// Thins `inputURL`, verifies the completed archive, then atomically moves
    /// it to a previously unused `outputURL`. Existing output files are never
    /// replaced. ZIP extraction and repacking use KagiStore's bounded archive
    /// implementations and observe task cancellation.
    public func thin(
        inputURL: URL,
        retaining architecture: String,
        to outputURL: URL,
        limits: ArchiveExtractionLimits = .standard
    ) async throws -> Report {
        try Self.validateArchitecture(architecture)
        guard inputURL.isFileURL,
            ["ipa", "tipa"].contains(inputURL.pathExtension.lowercased()),
            let inputValues = try? inputURL.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
            inputValues.isRegularFile == true, inputValues.isSymbolicLink != true
        else { throw ThinningError.invalidInput }
        guard outputURL.isFileURL,
            ["ipa", "tipa"].contains(outputURL.pathExtension.lowercased())
        else { throw ThinningError.invalidOutput }
        let source = inputURL.standardizedFileURL
        let destination = outputURL.standardizedFileURL
        guard source != destination else { throw ThinningError.sameInputAndOutput }
        guard maximumMachOBytes > 0 else { throw ThinningError.unsupportedMachO("configured image limit") }

        let manager = FileManager.default
        let work = manager.temporaryDirectory
            .appendingPathComponent("KagiStore-thin-\(UUID().uuidString)", isDirectory: true)
        let tree = work.appendingPathComponent("input", isDirectory: true)
        let verifiedTree = work.appendingPathComponent("verified", isDirectory: true)
        let stagedOutput = destination.deletingLastPathComponent()
            .appendingPathComponent(".kagistore-thin-\(UUID().uuidString).ipa")
        try manager.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try manager.createDirectory(at: work, withIntermediateDirectories: false)
        defer {
            try? manager.removeItem(at: work)
            try? manager.removeItem(at: stagedOutput)
        }

        let sourceSHA256 = try Self.sha256(of: source)
        let archive = try FileBackedZipArchiveReader(contentsOf: source)
        guard Int64(archive.entries.count) <= limits.maximumEntryCount else {
            throw ThinningError.invalidInput
        }
        try archive.extract(
            to: tree, limits: limits, cancellationCheck: { try Task.checkCancellation() })
        let changed = try thinTree(at: tree, retaining: architecture, requireChanged: false)
        guard changed.machOCount > 0 else { throw ThinningError.noMachOBinaries }

        if changed.changedCount > 0 {
            try removeInvalidatedBundleSeals(in: tree)
        }
        try Task.checkCancellation()

        var writer = ZipArchiveWriter()
        try writer.addDirectory(tree)
        try writer.write(to: stagedOutput)
        try Task.checkCancellation()

        // Re-open and fully extract the produced archive. This re-checks member
        // paths, expanded-size limits and ZIP CRCs before publishing any output.
        let stagedArchive = try FileBackedZipArchiveReader(contentsOf: stagedOutput)
        try stagedArchive.extract(
            to: verifiedTree, limits: limits,
            cancellationCheck: { try Task.checkCancellation() })
        let verified = try thinTree(at: verifiedTree, retaining: architecture, requireChanged: true)
        guard verified.machOCount == changed.machOCount,
            verified.changedCount == 0,
            verified.removedArchitectures.isEmpty,
            (try? IPAInspector().inspect(contentsOf: stagedOutput)) != nil
        else {
            throw ThinningError.outputVerificationFailed("Mach-O inventory or IPA metadata changed unexpectedly.")
        }
        if changed.changedCount > 0,
            stagedArchive.entries.contains(where: { $0.name.contains("/_CodeSignature/") || $0.name.hasSuffix("/_CodeSignature") })
        {
            throw ThinningError.outputVerificationFailed("an invalidated bundle seal remains in the package")
        }
        guard (try Self.sha256(of: source)) == sourceSHA256 else {
            throw ThinningError.outputVerificationFailed("the input package changed during the operation")
        }
        let outputSHA256 = try Self.sha256(of: stagedOutput)
        try Task.checkCancellation()
        guard !manager.fileExists(atPath: destination.path) else {
            throw ThinningError.outputAlreadyExists
        }
        try manager.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        // A same-volume move publishes the verified result without replacing a
        // destination that another process may have created in the meantime.
        try manager.moveItem(at: stagedOutput, to: destination)
        return Report(
            outputURL: destination,
            architecture: architecture,
            inspectedMachOCount: changed.machOCount,
            changedBinaryCount: changed.changedCount,
            removedArchitectures: changed.removedArchitectures.sorted(),
            sourceSHA256: sourceSHA256,
            outputSHA256: outputSHA256,
            requiresResigning: changed.changedCount > 0)
    }

    // MARK: - Mach-O traversal and slice selection

    private func thinTree(
        at root: URL,
        retaining architecture: String,
        requireChanged: Bool
    ) throws -> TreeResult {
        guard
            let enumerator = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey],
                options: [])
        else { throw ThinningError.invalidInput }
        let rootPath = root.standardizedFileURL.path
        var machOCount = 0
        var changedCount = 0
        var removed = Set<String>()

        for case let url as URL in enumerator {
            try Task.checkCancellation()
            let path = url.standardizedFileURL.path
            guard path.hasPrefix(rootPath + "/") else {
                throw ThinningError.malformedMachO(url.lastPathComponent)
            }
            let values: URLResourceValues
            do {
                values = try url.resourceValues(
                    forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey])
            } catch {
                throw ThinningError.invalidInput
            }
            guard values.isSymbolicLink != true else {
                throw ThinningError.invalidInput
            }
            if values.isDirectory == true { continue }
            guard values.isRegularFile == true else {
                throw ThinningError.invalidInput
            }
            let prefix: Data
            do {
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                prefix = try handle.read(upToCount: 4) ?? Data()
            } catch {
                throw ThinningError.invalidInput
            }
            guard Self.isMachOMagic(prefix) else { continue }
            let imageSize = Int64(values.fileSize ?? -1)
            guard imageSize > 0, imageSize <= maximumMachOBytes else {
                throw ThinningError.unsupportedMachO(Self.relative(path, under: rootPath))
            }
            let data: Data
            do { data = try Data(contentsOf: url, options: [.mappedIfSafe]) } catch {
                throw ThinningError.invalidInput
            }
            let relativePath = Self.relative(path, under: rootPath)
            let result = try thinImage(data, retaining: architecture, path: relativePath)
            machOCount += 1
            if result.changed {
                try result.data.write(to: url, options: .atomic)
                changedCount += 1
                removed.formUnion(result.removed)
            }
            if requireChanged, result.changed {
                throw ThinningError.outputVerificationFailed("\(relativePath) is still universal")
            }
            guard result.architectures == [architecture] else {
                throw ThinningError.outputVerificationFailed("\(relativePath) does not contain only \(architecture)")
            }
        }
        return TreeResult(machOCount: machOCount, changedCount: changedCount, removedArchitectures: removed)
    }

    private func thinImage(_ data: Data, retaining architecture: String, path: String) throws -> BinaryResult {
        if MachOFatImage.isFatContainer(data) {
            let container: MachOFatImage.InspectionContainer
            do { container = try MachOFatImage.inspectionContainer(data, maximumSliceCount: 32) } catch {
                throw ThinningError.malformedMachO(path)
            }
            var slices: [(name: String, descriptor: MachOFatImage.InspectionSlice)] = []
            for descriptor in container.slices {
                let thinData = Data(data[descriptor.range])
                let image: MachOImage
                do { image = try MachOImage(data: thinData) } catch {
                    throw ThinningError.unsupportedMachO(path)
                }
                guard image.cpuType == descriptor.cputype, image.cpuSubtype == descriptor.cpusubtype else {
                    throw ThinningError.malformedMachO(path)
                }
                slices.append((image.architectureName, descriptor))
            }
            let matches = slices.filter { $0.name == architecture }
            let found = Array(Set(slices.map(\.name))).sorted()
            guard matches.count == 1, let selected = matches.first else {
                throw ThinningError.architectureUnavailable(path: path, requested: architecture, found: found)
            }
            let result = Data(data[selected.descriptor.range])
            // Verify the selected slice independently before using its bytes.
            let selectedImage: MachOImage
            do { selectedImage = try MachOImage(data: result) } catch {
                throw ThinningError.unsupportedMachO(path)
            }
            guard selectedImage.architectureName == architecture else {
                throw ThinningError.malformedMachO(path)
            }
            let removed = Array(Set(slices.map(\.name).filter { $0 != architecture })).sorted()
            return BinaryResult(data: result, architectures: [architecture], removed: removed, changed: true)
        }

        let image: MachOImage
        do { image = try MachOImage(data: data) } catch {
            // A recognized but unsupported byte order or 32-bit image is not
            // silently passed off as a binary with known architecture.
            throw ThinningError.unsupportedMachO(path)
        }
        guard image.architectureName == architecture else {
            throw ThinningError.architectureUnavailable(
                path: path, requested: architecture, found: [image.architectureName])
        }
        return BinaryResult(data: data, architectures: [image.architectureName], removed: [], changed: false)
    }

    // MARK: - Invalidated seals

    private func removeInvalidatedBundleSeals(in root: URL) throws {
        guard
            let enumerator = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [])
        else { throw ThinningError.invalidInput }
        var seals: [URL] = []
        for case let url as URL in enumerator {
            try Task.checkCancellation()
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isSymbolicLink != true else { throw ThinningError.invalidInput }
            if values.isDirectory == true, url.lastPathComponent == "_CodeSignature" {
                seals.append(url)
                enumerator.skipDescendants()
            }
        }
        for url in seals.sorted(by: { $0.path.count > $1.path.count }) {
            try Task.checkCancellation()
            try FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - Input helpers

    private static func validateArchitecture(_ architecture: String) throws {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        guard !architecture.isEmpty, architecture.utf8.count <= 64,
            architecture.unicodeScalars.allSatisfy({ allowed.contains($0) })
        else { throw ThinningError.invalidArchitecture }
    }

    private static func isMachOMagic(_ bytes: Data) -> Bool {
        guard bytes.count >= 4 else { return false }
        let prefix = Array(bytes.prefix(4))
        let thin: [[UInt8]] = [
            [0xCF, 0xFA, 0xED, 0xFE], [0xFE, 0xED, 0xFA, 0xCF],
            [0xCE, 0xFA, 0xED, 0xFE], [0xFE, 0xED, 0xFA, 0xCE],
        ]
        return thin.contains(prefix) || MachOFatImage.isFatContainer(bytes)
    }

    private static func relative(_ path: String, under root: String) -> String {
        String(path.dropFirst(root.count + 1))
    }

    private static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            try Task.checkCancellation()
            let chunk = try handle.read(upToCount: 1_048_576) ?? Data()
            if chunk.isEmpty { break }
            hasher.process(chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
