// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Network
import Security

/// Imports an explicitly supplied PKCS#12 identity for the local TLS listener.
public enum TLSIdentityImporter {
    public enum ImportError: Error, Equatable {
        case invalidPKCS12
        case identityUnavailable
    }

    public static func identity(fromPKCS12 data: Data, password: String) throws -> sec_identity_t {
        let options = [kSecImportExportPassphrase as String: password]
        var importedItems: CFArray?
        let status = SecPKCS12Import(data as CFData, options as CFDictionary, &importedItems)
        guard status == errSecSuccess,
              let items = importedItems as? [[String: Any]],
              let first = items.first else {
            throw ImportError.invalidPKCS12
        }
        guard let identity = first[kSecImportItemIdentity as String] as? SecIdentity,
              let tlsIdentity = sec_identity_create(identity) else {
            throw ImportError.identityUnavailable
        }
        return tlsIdentity
    }
}
