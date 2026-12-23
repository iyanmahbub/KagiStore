//
//  PasswordProtectedPKCS12Archive.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CPKCS12Fallback
import Foundation

/// Re-encrypts a PKCS#12 identity with PBES2/AES-256 and SHA-256 integrity.
/// This is the export half of the existing PBES2 reader; it does not parse or
/// persist a private key itself.
public enum PasswordProtectedPKCS12Archive {
    public enum ReprotectionError: Error, LocalizedError, Equatable {
        case emptyArchive
        case emptyNewPassword
        case passwordContainsNUL
        case reencryptFailed

        public var errorDescription: String? {
            switch self {
            case .emptyArchive:
                "A PKCS#12 archive is required."
            case .emptyNewPassword:
                "A non-empty export password is required."
            case .passwordContainsNUL:
                "PKCS#12 passwords cannot contain a NUL character."
            case .reencryptFailed:
                "The existing PKCS#12 archive could not be unlocked or re-encrypted."
            }
        }
    }

    public static func reencrypt(
        _ data: Data,
        oldPassword: String,
        newPassword: String
    ) throws -> Data {
        guard !data.isEmpty else { throw ReprotectionError.emptyArchive }
        guard !newPassword.isEmpty else { throw ReprotectionError.emptyNewPassword }
        guard !oldPassword.utf8.contains(0), !newPassword.utf8.contains(0) else {
            throw ReprotectionError.passwordContainsNUL
        }

        var output: UnsafeMutablePointer<UInt8>?
        var outputLength = 0
        let status = data.withUnsafeBytes { bytes in
            oldPassword.withCString { oldPass in
                newPassword.withCString { newPass in
                    kagi_p12_reprotect_openssl(
                        bytes.bindMemory(to: UInt8.self).baseAddress,
                        data.count,
                        oldPass,
                        newPass,
                        &output,
                        &outputLength
                    )
                }
            }
        }
        guard status == 0, let output, outputLength > 0 else {
            throw ReprotectionError.reencryptFailed
        }
        defer { kagi_p12_data_free(output) }
        return Data(bytes: output, count: outputLength)
    }
}
