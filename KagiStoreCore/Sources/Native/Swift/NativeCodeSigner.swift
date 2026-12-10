// Copyright (c) KagiStore. All rights reserved.

import CNativeSigner
import Foundation

/// Native primitives for hashing Mach-O content and producing detached CMS signatures.
///
/// The value is stateless and safe to share across tasks. PKCS#12 material is passed only
/// for the duration of a Security.framework import and is never written to disk.
public struct NativeCodeSigner: Sendable {
    public enum SignerError: Error, Equatable, Sendable, LocalizedError {
        case invalidInput
        case invalidIdentity
        case malformedData
        case unsupportedKey
        case cryptographicFailure
        case allocationFailure

        public var errorDescription: String? {
            switch self {
            case .invalidInput:
                "The native signing input is empty or malformed."
            case .invalidIdentity:
                "The PKCS#12 identity could not be imported with that passphrase."
            case .malformedData:
                "The native signer could not parse the supplied binary data."
            case .unsupportedKey:
                "The identity uses a key algorithm that is not supported by the native signer."
            case .cryptographicFailure:
                "The native signer could not create a valid CMS signature."
            case .allocationFailure:
                "The native signer could not allocate a required output buffer."
            }
        }
    }

    public init() {}

    /// Computes the SHA-256 digest using CommonCrypto, including inputs larger than one block.
    public func sha256(_ data: Data) throws -> Data {
        var digest = [UInt8](repeating: 0, count: 32)
        let status = data.withUnsafeBytes { rawBuffer in
            digest.withUnsafeMutableBufferPointer { outputBuffer in
                kagi_native_sha256(
                    rawBuffer.bindMemory(to: UInt8.self).baseAddress,
                    data.count,
                    outputBuffer.baseAddress
                )
            }
        }
        guard status == KAGI_NATIVE_STATUS_OK else {
            throw error(for: status)
        }
        return Data(digest)
    }

    /// Creates detached CMS SignedData with an identity imported in memory from PKCS#12.
    public func createDetachedCMSSignature(
        for content: Data,
        pkcs12: Data,
        passphrase: String
    ) throws -> Data {
        guard !pkcs12.isEmpty else { throw SignerError.invalidInput }
        var output = kagi_native_buffer_t()
        defer { kagi_native_buffer_release(&output) }

        let status = pkcs12.withUnsafeBytes { identityBuffer in
            passphrase.withCString { passphrasePointer in
                content.withUnsafeBytes { contentBuffer in
                    kagi_native_create_detached_cms(
                        identityBuffer.bindMemory(to: UInt8.self).baseAddress,
                        pkcs12.count,
                        passphrasePointer,
                        contentBuffer.bindMemory(to: UInt8.self).baseAddress,
                        content.count,
                        &output
                    )
                }
            }
        }
        guard status == KAGI_NATIVE_STATUS_OK else {
            throw error(for: status)
        }
        guard let bytes = output.bytes, output.length > 0 else {
            throw SignerError.cryptographicFailure
        }
        return Data(bytes: bytes, count: output.length)
    }

    /// Parses a thin or universal Mach-O header and reports its code-signature load command.
    public func inspectMachO(_ data: Data) throws -> MachOInspection {
        var nativeInfo = kagi_native_macho_info_t()
        let status = data.withUnsafeBytes { rawBuffer in
            kagi_native_macho_inspect(
                rawBuffer.bindMemory(to: UInt8.self).baseAddress,
                data.count,
                &nativeInfo
            )
        }
        guard status == KAGI_NATIVE_STATUS_OK else {
            throw error(for: status)
        }
        return MachOInspection(
            fileType: nativeInfo.file_type,
            loadCommandCount: nativeInfo.load_command_count,
            architectureCount: nativeInfo.architecture_count,
            is64Bit: nativeInfo.is_64_bit != 0,
            isUniversal: nativeInfo.is_fat != 0,
            hasCodeSignature: nativeInfo.has_code_signature != 0
        )
    }

    /// Validates the end records and central-directory bounds of a ZIP or ZIP64 archive.
    public func inspectArchive(_ data: Data) throws -> ArchiveInspection {
        var nativeInfo = kagi_native_zip_info_t()
        let status = data.withUnsafeBytes { rawBuffer in
            kagi_native_zip_inspect(
                rawBuffer.bindMemory(to: UInt8.self).baseAddress,
                data.count,
                &nativeInfo
            )
        }
        guard status == KAGI_NATIVE_STATUS_OK else {
            throw error(for: status)
        }
        return ArchiveInspection(
            entryCount: nativeInfo.entry_count,
            centralDirectoryOffset: nativeInfo.central_directory_offset,
            centralDirectorySize: nativeInfo.central_directory_size,
            isZIP64: nativeInfo.is_zip64 != 0
        )
    }

    private func error(for status: kagi_native_status_t) -> SignerError {
        switch status {
        case KAGI_NATIVE_STATUS_INVALID_ARGUMENT:
            .invalidInput
        case KAGI_NATIVE_STATUS_INVALID_IDENTITY:
            .invalidIdentity
        case KAGI_NATIVE_STATUS_MALFORMED_DATA:
            .malformedData
        case KAGI_NATIVE_STATUS_UNSUPPORTED_KEY:
            .unsupportedKey
        case KAGI_NATIVE_STATUS_ALLOCATION_FAILURE:
            .allocationFailure
        default:
            .cryptographicFailure
        }
    }
}

public struct MachOInspection: Equatable, Sendable {
    public let fileType: UInt32
    public let loadCommandCount: UInt32
    public let architectureCount: UInt32
    public let is64Bit: Bool
    public let isUniversal: Bool
    public let hasCodeSignature: Bool
}

public struct ArchiveInspection: Equatable, Sendable {
    public let entryCount: UInt64
    public let centralDirectoryOffset: UInt64
    public let centralDirectorySize: UInt64
    public let isZIP64: Bool
}
