// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage

public enum DownloadIntegrity {
    public static func normalizedSHA256(_ value: String?) -> String? {
        guard var value else { return nil }
        value = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for prefix in ["sha256:", "sha256="] where value.hasPrefix(prefix) {
            value = String(value.dropFirst(prefix.count))
            break
        }
        guard value.count == 64, value.allSatisfy(\.isHexDigit) else { return nil }
        return value
    }

    static func verify(expected: String?, fileURL: URL) async throws {
        guard let expected = normalizedSHA256(expected) else { return }
        let actual = try await Task.detached(priority: .utility) {
            try FileDigestService.digest(at: fileURL).sha256
        }.value
        guard actual == expected else { throw DownloadIntegrityError.checksumMismatch }
    }
}

enum DownloadIntegrityError: LocalizedError {
    case checksumMismatch

    var errorDescription: String? {
        "The downloaded archive failed its SHA-256 integrity check."
    }
}
