// Copyright (c) KagiStore. All rights reserved.

import Foundation

extension LocalHTTPSCertificateAuthority {
    /// Writes the public root certificate as DER. No private-key material is included.
    public static func exportRootCertificate(to directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent("KagiStore-Local-HTTPS-Root.cer")
        try rootCertificateData().write(to: destination, options: [.atomic, .completeFileProtection])
        return destination
    }
}
