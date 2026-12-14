// Copyright (c) KagiStore. All rights reserved.

import CPKCS12Fallback
import Foundation
import KagiFoundation

/// Repackages identity archives with current PBES2/AES-256 encryption and SHA-256 integrity.
public enum PasswordProtectedPKCS12Archive {
    public static func reencrypt(_ data: Data, oldPassword: String, newPassword: String) throws -> Data {
        guard !data.isEmpty, !newPassword.isEmpty else {
            throw KagiError.invalidInput("A PKCS#12 archive and a non-empty export password are required.")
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
            throw KagiError.invalidInput("The existing PKCS#12 archive could not be unlocked or re-encrypted.")
        }
        defer { kagi_p12_data_free(output) }
        return Data(bytes: output, count: outputLength)
    }
}
