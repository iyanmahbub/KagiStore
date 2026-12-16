// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// CMS operation injected by the caller; the Core helper has no dependency on another engine.
public protocol CoreDetachedCMSSigning: Sendable {
    func createDetachedCMSSignature(for content: Data, pkcs12: Data, passphrase: String) throws -> Data
}

/// Builds an embedded-signature SuperBlob from KagiStore's CodeDirectory and CMS primitives.
///
/// This is a signing-material builder only: it does not insert the SuperBlob into a Mach-O file,
/// generate CodeResources, validate provisioning-profile trust, or establish device acceptance.
public struct CoreCodeSignatureBuilder: Sendable {
    public enum BuildError: Error, Equatable, Sendable {
        case malformedBlob(UInt32)
        case codeDirectorySlotMismatch(Int)
        case cmsSigningFailed
    }

    public struct Request: Sendable {
        public let identifier: String
        public let specialSlotContents: [Int: Data]
        public let requirementsBlob: Data?
        public let entitlementsBlob: Data?
        public let pkcs12: Data
        public let passphrase: String
        public let pageSize: Int

        public init(
            identifier: String,
            specialSlotContents: [Int: Data],
            requirementsBlob: Data? = nil,
            entitlementsBlob: Data? = nil,
            pkcs12: Data,
            passphrase: String,
            pageSize: Int = 4_096
        ) {
            self.identifier = identifier
            self.specialSlotContents = specialSlotContents
            self.requirementsBlob = requirementsBlob
            self.entitlementsBlob = entitlementsBlob
            self.pkcs12 = pkcs12
            self.passphrase = passphrase
            self.pageSize = pageSize
        }
    }

    private let directoryBuilder: CoreStandaloneCodeDirectory
    private let cmsSigner: any CoreDetachedCMSSigning

    public init(
        directoryBuilder: CoreStandaloneCodeDirectory = CoreStandaloneCodeDirectory(),
        cmsSigner: any CoreDetachedCMSSigning
    ) {
        self.directoryBuilder = directoryBuilder
        self.cmsSigner = cmsSigner
    }

    /// Signs thin or universal Mach-O slices that each already have an LC_CODE_SIGNATURE
    /// command and enough reserved capacity. Every slice receives a CodeDirectory calculated
    /// from its own executable bytes. Load-command insertion and slice relocation are not guessed.
    public func signingExistingMachO(_ macho: Data, request: Request) throws -> Data {
        try MachOCodeSignatureRewriter.rebuildingSignatures(in: macho) { slice, slot in
            let codeLimitBytes = Data(slice.prefix(slot.offset))
            return try build(
                executable: codeLimitBytes,
                identifier: request.identifier,
                specialSlotContents: request.specialSlotContents,
                requirementsBlob: request.requirementsBlob,
                entitlementsBlob: request.entitlementsBlob,
                pkcs12: request.pkcs12,
                passphrase: request.passphrase,
                pageSize: request.pageSize
            )
        }
    }

    /// Builds a signed SuperBlob. `specialSlotContents` are the exact bytes to hash for each
    /// CodeDirectory special slot; supplied requirements and entitlement blobs must match slots
    /// 2 and 5 respectively. The optional CMS is generated over the complete CodeDirectory.
    public func build(
        executable: Data,
        identifier: String,
        specialSlotContents: [Int: Data],
        requirementsBlob: Data? = nil,
        entitlementsBlob: Data? = nil,
        pkcs12: Data,
        passphrase: String,
        pageSize: Int = 4_096
    ) throws -> Data {
        try validate(blob: requirementsBlob, expectedMagic: 0xfade0c01, slot: 2)
        try validate(blob: entitlementsBlob, expectedMagic: 0xfade7171, slot: 5)
        try validateSlot(2, blob: requirementsBlob, contents: specialSlotContents)
        try validateSlot(5, blob: entitlementsBlob, contents: specialSlotContents)

        let codeDirectory = try directoryBuilder.generate(
            executable: executable,
            identifier: identifier,
            specialSlotContents: specialSlotContents,
            pageSize: pageSize
        )
        let cmsDER = try cmsSigner.createDetachedCMSSignature(
            for: codeDirectory.bytes,
            pkcs12: pkcs12,
            passphrase: passphrase
        )
        let cmsBlob = try Self.makeBlob(magic: 0xfade0b01, payload: cmsDER)
        let superBlob = try directoryBuilder.assembleSuperBlob(
            codeDirectory: codeDirectory.bytes,
            requirements: requirementsBlob,
            entitlements: entitlementsBlob,
            cms: cmsBlob
        )
        try CoreStandaloneCodeDirectory.validateSuperBlob(superBlob, expectedCDHash: codeDirectory.cdHash)
        return superBlob
    }

    private func validateSlot(_ slot: Int, blob: Data?, contents: [Int: Data]) throws {
        guard let blob else {
            guard contents[slot] == nil else { throw BuildError.codeDirectorySlotMismatch(slot) }
            return
        }
        guard contents[slot] == blob else { throw BuildError.codeDirectorySlotMismatch(slot) }
    }

    private func validate(blob: Data?, expectedMagic: UInt32, slot: Int) throws {
        guard let blob else { return }
        guard blob.count >= 8,
              blob.readBigEndianUInt32(at: 0) == expectedMagic,
              blob.readBigEndianUInt32(at: 4) == UInt32(blob.count) else {
            throw BuildError.malformedBlob(UInt32(slot))
        }
    }

    private static func makeBlob(magic: UInt32, payload: Data) throws -> Data {
        let (length, overflow) = payload.count.addingReportingOverflow(8)
        guard !overflow, length <= Int(UInt32.max) else { throw BuildError.malformedBlob(magic) }
        var result = Data()
        result.appendBigEndian(magic)
        result.appendBigEndian(UInt32(length))
        result.append(payload)
        return result
    }
}

private extension Data {
    func readBigEndianUInt32(at offset: Int) -> UInt32? {
        guard offset >= 0, offset <= count - 4 else { return nil }
        return (UInt32(self[index(startIndex, offsetBy: offset)]) << 24)
            | (UInt32(self[index(startIndex, offsetBy: offset + 1)]) << 16)
            | (UInt32(self[index(startIndex, offsetBy: offset + 2)]) << 8)
            | UInt32(self[index(startIndex, offsetBy: offset + 3)])
    }

    mutating func appendBigEndian(_ value: UInt32) {
        append(contentsOf: [
            UInt8(truncatingIfNeeded: value >> 24),
            UInt8(truncatingIfNeeded: value >> 16),
            UInt8(truncatingIfNeeded: value >> 8),
            UInt8(truncatingIfNeeded: value)
        ])
    }
}
