// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Security

/// Verifies that a saved PKCS#12 identity still contains the private key for its recorded certificate.
public enum AppleIDPrivateKeyValidation {
    public static func hasMatchingPrivateKey(
        p12Data: Data,
        password: String,
        certificateSerialNumber: String
    ) -> Bool {
        let options: [String: Any] = [kSecImportExportPassphrase as String: password]
        var importedItems: CFArray?
        guard SecPKCS12Import(p12Data as CFData, options as CFDictionary, &importedItems) == errSecSuccess,
              let items = importedItems as? [[String: Any]] else { return false }

        return items.contains { item in
            guard let identityReference = item[kSecImportItemIdentity as String] else { return false }
            let identity = unsafeBitCast(identityReference as AnyObject, to: SecIdentity.self)
            var certificate: SecCertificate?
            var privateKey: SecKey?
            guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess,
                  let certificate,
                  SecIdentityCopyPrivateKey(identity, &privateKey) == errSecSuccess,
                  privateKey != nil else { return false }
            let certificateData = SecCertificateCopyData(certificate) as Data
            guard let summary = try? OCSPRevocationChecker.parseCertificate(der: certificateData) else { return false }
            return normalize(summary.serialNumberHex) == normalize(certificateSerialNumber)
        }
    }

    private static func normalize(_ serialNumber: String) -> String {
        let hexadecimal = serialNumber.filter(\.isHexDigit).uppercased()
        let withoutLeadingZeros = hexadecimal.drop(while: { $0 == "0" })
        return withoutLeadingZeros.isEmpty ? "0" : String(withoutLeadingZeros)
    }
}
