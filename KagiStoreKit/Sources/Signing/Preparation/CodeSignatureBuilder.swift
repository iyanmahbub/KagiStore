//
//  CodeSignatureBuilder.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Assembles the blobs that make up a Mach-O code signature.
///
/// A signed image carries an embedded signature superblob holding four
/// members: the code directory (page hashes plus identity), the designated
/// requirement, the entitlements plist, and the CMS signature. This builder
/// produces each member from pure data — no platform crypto — so the layout
/// logic is testable everywhere; `CMSSigner` supplies the actual signature.
public enum CodeSignatureBuilder {
    // Blob magics (big-endian values as they appear in the file).
    public static let magicCodeDirectory: UInt32 = 0xFADE_0C02
    public static let magicRequirements: UInt32 = 0xFADE_0C01
    public static let magicRequirement: UInt32 = 0xFADE_0C00
    public static let magicEmbeddedSignature: UInt32 = 0xFADE_0CC0
    public static let magicBlobWrapper: UInt32 = 0xFADE_0B01
    public static let magicEntitlements: UInt32 = 0xFADE_7171
    public static let magicEntitlementsDER: UInt32 = 0xFADE_7172

    // Superblob slot indices.
    public static let slotCodeDirectory = 0
    public static let slotRequirements = 2
    public static let slotEntitlements = 5
    public static let slotDEREntitlements = 7
    public static let slotSignature = 0x10000

    // Code-directory special slot indices (hashes stored before the page
    // hashes, highest slot first).
    public static let specialSlotInfoPlist = 1
    public static let specialSlotRequirements = 2
    public static let specialSlotResources = 3
    public static let specialSlotEntitlements = 5
    public static let specialSlotDEREntitlements = 7

    // Executable-segment flags recorded in the code directory.
    public static let execSegmentMainBinary: UInt64 = 0x1
    public static let execSegmentTaskUnrestricted: UInt64 = 0x10

    public static let codeDirectoryVersion: UInt32 = 0x20400
    public static let hashSize = 32
    public static let hashTypeSHA256: UInt8 = 2
    public static let pageSizeLog2: UInt8 = 12
    public static let pageSize = 1 << Int(pageSizeLog2)

    // MARK: - Requirements

    /// Builds a requirements blob whose designated requirement is simply
    /// `identifier "<bundleID>"`.
    ///
    /// The designated requirement is what the kernel evaluates when the app
    /// launches; tying it to the bundle identifier keeps a re-signed package
    /// self-consistent without needing certificate-chain expressions the
    /// on-device installer would have to re-anchor.
    public static func requirementsBlob(identifier: String) -> Data {
        var expression = Data()
        // Opcode 2: identifier match.
        expression.appendCSUInt32(2)
        // Data item: length-prefixed string.
        let name = Data(identifier.utf8)
        expression.appendCSUInt32(UInt32(name.count))
        expression.append(name)

        var requirement = Data()
        requirement.appendCSUInt32(magicRequirement)
        requirement.appendCSUInt32(UInt32(8 + expression.count))
        requirement.append(expression)
        padTo4(&requirement)

        var blob = Data()
        blob.appendCSUInt32(magicRequirements)
        // placeholder length, filled below
        blob.appendCSUInt32(0)
        blob.appendCSUInt32(1)  // one requirement
        blob.appendCSUInt32(1)  // type: designated
        blob.appendCSUInt32(20)  // offset of first requirement
        blob.append(requirement)
        let length = UInt32(blob.count)
        blob.replaceSubrange(4..<8, with: withUInt32(length))
        return blob
    }

    // MARK: - Entitlements

    /// Wraps an entitlements plist in its blob container.
    public static func entitlementsBlob(_ plist: Data) -> Data {
        var blob = Data()
        blob.appendCSUInt32(magicEntitlements)
        blob.appendCSUInt32(UInt32(8 + plist.count))
        blob.append(plist)
        return blob
    }

    /// Wraps DER-encoded entitlements in their blob container.
    public static func derEntitlementsBlob(_ der: Data) -> Data {
        var blob = Data()
        blob.appendCSUInt32(magicEntitlementsDER)
        blob.appendCSUInt32(UInt32(8 + der.count))
        blob.append(der)
        return blob
    }

    /// Wraps detached CMS SignedData in Apple's `CSMAGIC_BLOBWRAPPER`
    /// member format used by the embedded-signature superblob.
    public static func signatureBlobWrapper(_ cms: Data) -> Data {
        var blob = Data()
        blob.appendCSUInt32(magicBlobWrapper)
        blob.appendCSUInt32(UInt32(8 + cms.count))
        blob.append(cms)
        return blob
    }

    // MARK: - Code directory

    /// Parameters for a code directory build.
    public struct CodeDirectorySpec: Sendable {
        public let identifier: String
        public let teamIdentifier: String?
        public let flags: UInt32
        /// End of signed content; page hashes cover `[0, codeLimit)`.
        public let codeLimit: Int
        public let pageHashes: [Data]
        /// Special slot hashes keyed by slot number (1 = Info.plist,
        /// 2 = requirements, 3 = resources, 5 = entitlements,
        /// 7 = DER entitlements).
        public let specialHashes: [Int: Data]
        /// Executable segment range for the main binary.
        public let execSegmentRange: Range<Int>?
        public let isMainBinary: Bool
        /// Adds the get-task-allow executable-segment flag on the main
        /// binary, matching the platform signer's layout.
        public let taskUnrestricted: Bool

        public init(
            identifier: String, teamIdentifier: String?, flags: UInt32,
            codeLimit: Int, pageHashes: [Data],
            specialHashes: [Int: Data],
            execSegmentRange: Range<Int>? = nil,
            isMainBinary: Bool = false,
            taskUnrestricted: Bool = false
        ) {
            self.identifier = identifier
            self.teamIdentifier = teamIdentifier
            self.flags = flags
            self.codeLimit = codeLimit
            self.pageHashes = pageHashes
            self.specialHashes = specialHashes
            self.execSegmentRange = execSegmentRange
            self.isMainBinary = isMainBinary
            self.taskUnrestricted = taskUnrestricted
        }
    }

    /// Serializes a code directory blob (version 2.4).
    public static func codeDirectory(_ spec: CodeDirectorySpec) -> Data {
        let identifierData = Data(spec.identifier.utf8)
        let teamData = spec.teamIdentifier.map { Data($0.utf8) }
        let specialCount = max(spec.specialHashes.keys.max() ?? 0, 2)
        let nCode = spec.pageHashes.count

        // Version 2.4 header: 88 bytes — magic, length, version, flags …
        // exec-segment flags — the layout every platform reader expects.
        let headerSize = 88
        let hashOffset = headerSize + specialCount * hashSize
        let identOffset = hashOffset + nCode * hashSize
        let teamOffset = identOffset + identifierData.count + 1

        var blob = Data()
        blob.reserveCapacity(teamOffset + (teamData?.count ?? 0) + 1)

        blob.appendCSUInt32(magicCodeDirectory)
        blob.appendCSUInt32(0)  // length, patched below
        blob.appendCSUInt32(codeDirectoryVersion)
        blob.appendCSUInt32(spec.flags)
        blob.appendCSUInt32(UInt32(hashOffset))
        blob.appendCSUInt32(UInt32(identOffset))
        blob.appendCSUInt32(UInt32(specialCount))
        blob.appendCSUInt32(UInt32(nCode))
        blob.appendCSUInt32(UInt32(spec.codeLimit))
        blob.append(UInt8(hashSize))
        blob.append(hashTypeSHA256)
        blob.append(0)  // platform
        blob.append(pageSizeLog2)
        blob.appendCSUInt32(0)  // spare2
        blob.appendCSUInt32(0)  // scatterOffset
        // teamOffset of 0 means "no team identifier" to every reader.
        blob.appendCSUInt32(teamData == nil ? 0 : UInt32(teamOffset))
        blob.appendCSUInt32(0)  // spare3
        blob.appendCSUInt32(0)  // codeLimit64 low
        blob.appendCSUInt32(0)  // codeLimit64 high
        let execBase = UInt64(spec.execSegmentRange?.lowerBound ?? 0)
        let execLimit = UInt64(spec.execSegmentRange?.upperBound ?? 0)
        blob.appendCSUInt64(execBase)
        blob.appendCSUInt64(execLimit)
        var execFlags: UInt64 = 0
        if spec.isMainBinary {
            execFlags |= execSegmentMainBinary
            if spec.taskUnrestricted {
                execFlags |= execSegmentTaskUnrestricted
            }
        }
        blob.appendCSUInt64(execFlags)

        // Special hashes, highest slot first: slot N sits at
        // hashOffset - N * hashSize, so slot 1 ends exactly at hashOffset.
        for slot in stride(from: specialCount, through: 1, by: -1) {
            if let hash = spec.specialHashes[slot], hash.count == hashSize {
                blob.append(hash)
            } else {
                blob.append(Data(repeating: 0, count: hashSize))
            }
        }

        for hash in spec.pageHashes {
            blob.append(hash.count == hashSize ? hash : Data(repeating: 0, count: hashSize))
        }

        blob.append(identifierData)
        blob.append(0)
        if let teamData {
            blob.append(teamData)
            blob.append(0)
        }
        let length = UInt32(blob.count)
        blob.replaceSubrange(4..<8, with: withUInt32(length))
        return blob
    }

    /// Exact byte size a code directory for the given inputs will occupy —
    /// needed before page hashes exist.
    public static func codeDirectorySize(
        identifier: String, teamIdentifier: String?,
        specialSlots: Int, codeSlots: Int
    ) -> Int {
        let specialCount = max(specialSlots, 2)
        let headerSize = 88
        let identLength = identifier.utf8.count + 1
        let teamLength = teamIdentifier.map { $0.utf8.count + 1 } ?? 0
        return headerSize + specialCount * hashSize + codeSlots * hashSize
            + identLength + teamLength
    }

    /// Number of 4 KiB pages a content length spans.
    public static func codeSlotCount(for codeLimit: Int) -> Int {
        guard codeLimit > 0 else { return 0 }
        return (codeLimit + pageSize - 1) / pageSize
    }

    /// SHA-256 hash of each page of `content`.
    public static func pageHashes(content: [UInt8], codeLimit: Int) -> [Data] {
        var hashes: [Data] = []
        hashes.reserveCapacity(codeSlotCount(for: codeLimit))
        var offset = 0
        while offset < codeLimit {
            let end = min(offset + pageSize, codeLimit)
            let slice = content[offset..<end]
            hashes.append(SHA256.hash(slice))
            offset = end
        }
        return hashes
    }

    // MARK: - Embedded superblob

    /// The exact size of an embedded signature superblob with the given
    /// members, including 4-byte padding between members.
    public static func embeddedSize(
        codeDirectory: Int, requirements: Int,
        entitlements: Int?,
        derEntitlements: Int? = nil,
        cms: Int?
    ) -> Int {
        // Superblob header, then one (type, offset) pair per member.
        let members = memberCount(
            entitlements: entitlements,
            derEntitlements: derEntitlements,
            cms: cms)
        let indexBytes = 8 * members
        var size = 12 + indexBytes
        size += padded(codeDirectory)
        size += padded(requirements)
        if let entitlements { size += padded(entitlements) }
        if let derEntitlements { size += padded(derEntitlements) }
        if let cms { size += padded(cms + 8) }
        return size
    }

    /// Wraps the members into the embedded signature superblob.
    public static func embed(
        codeDirectory: Data, requirements: Data,
        entitlements: Data?,
        derEntitlements: Data? = nil,
        cms: Data?
    ) -> Data {
        var members: [(slot: Int, blob: Data)] = [
            (slotCodeDirectory, codeDirectory),
            (slotRequirements, requirements),
        ]
        if let entitlements {
            members.append((slotEntitlements, entitlements))
        }
        if let derEntitlements {
            members.append((slotDEREntitlements, derEntitlements))
        }
        if let cms {
            members.append((slotSignature, signatureBlobWrapper(cms)))
        }

        var blob = Data()
        blob.appendCSUInt32(magicEmbeddedSignature)
        blob.appendCSUInt32(0)  // length, filled below
        blob.appendCSUInt32(UInt32(members.count))

        var offsets: [Int] = []
        let headerLength = 12 + 8 * members.count
        var cursor = headerLength
        for member in members {
            offsets.append(cursor)
            cursor += padded(member.blob.count)
        }

        for (index, member) in members.enumerated() {
            blob.appendCSUInt32(UInt32(member.slot))
            blob.appendCSUInt32(UInt32(offsets[index]))
        }
        for member in members {
            blob.append(member.blob)
            padTo4(&blob)
        }

        let length = UInt32(blob.count)
        blob.replaceSubrange(4..<8, with: withUInt32(length))
        return blob
    }

    // MARK: - Helpers

    private static func memberCount(
        entitlements: Int?, derEntitlements: Int?,
        cms: Int?
    ) -> Int {
        2 + (entitlements == nil ? 0 : 1)
            + (derEntitlements == nil ? 0 : 1)
            + (cms == nil ? 0 : 1)
    }

    private static func padded(_ count: Int) -> Int {
        (count + 3) & ~3
    }

    private static func padTo4(_ data: inout Data) {
        while data.count % 4 != 0 {
            data.append(0)
        }
    }

    private static func withUInt32(_ value: UInt32) -> Data {
        var data = Data()
        data.appendCSUInt32(value)
        return data
    }
}

private extension Data {
    /// Code-signing blobs use network byte order; Mach-O fields have their
    /// own explicit little-endian writers in `MachOImage`.
    mutating func appendCSUInt32(_ value: UInt32) {
        append(UInt8(truncatingIfNeeded: value >> 24))
        append(UInt8(truncatingIfNeeded: value >> 16))
        append(UInt8(truncatingIfNeeded: value >> 8))
        append(UInt8(truncatingIfNeeded: value))
    }

    mutating func appendCSUInt64(_ value: UInt64) {
        for shift in stride(from: 56, through: 0, by: -8) {
            append(UInt8(truncatingIfNeeded: value >> UInt64(shift)))
        }
    }
}
