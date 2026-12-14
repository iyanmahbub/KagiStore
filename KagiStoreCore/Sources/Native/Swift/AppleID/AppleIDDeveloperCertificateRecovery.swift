// Copyright (c) KagiStore. All rights reserved.

import Foundation

public enum AppleIDDeveloperPortalError: Error, LocalizedError, Equatable, Sendable {
    case certificateLimitReached
    case appIDLimitReached

    static func from(resultCode: Int) -> Self? {
        switch resultCode {
        case 7460: .certificateLimitReached
        case 37: .appIDLimitReached
        default: nil
        }
    }

    public var errorDescription: String? {
        switch self {
        case .certificateLimitReached:
            "Apple reports that this team already has a current iOS Development certificate (7460)."
        case .appIDLimitReached:
            "Apple reports that this team reached its new App ID limit. Re-sign an existing App ID or retry "
                + "when Apple's rolling weekly quota resets."
        }
    }
}

struct AppleIDPortalDevelopmentCertificate: Equatable, Sendable {
    let serialNumber: String
}

enum AppleIDDeveloperCertificateRecovery {
    struct Operations {
        let listCertificates: @Sendable () async throws -> [AppleIDPortalDevelopmentCertificate]
        let revokeCertificate: @Sendable (String) async throws -> Void
        let submitCSR: @Sendable () async throws -> Data
        let willReplaceCertificate: AppleIDSignInProgressHandler?
    }

    static func obtainCertificate(
        locallyHeldSerialNumbers: Set<String>,
        automaticallyReplace: Bool,
        operations: Operations
    ) async throws -> Data {
        let locallyHeld = Set(locallyHeldSerialNumbers.map(normalize))
        do {
            return try await operations.submitCSR()
        } catch AppleIDDeveloperPortalError.certificateLimitReached {
            guard automaticallyReplace else { throw AppleIDDeveloperPortalError.certificateLimitReached }
            let remote = try await operations.listCertificates()
            let replaceable = remote.filter { !locallyHeld.contains(normalize($0.serialNumber)) }
            guard !replaceable.isEmpty else { throw AppleIDDeveloperPortalError.certificateLimitReached }
            try await revoke(replaceable, using: operations)
            return try await operations.submitCSR()
        }
    }

    private static func revoke(
        _ certificates: [AppleIDPortalDevelopmentCertificate],
        using operations: Operations
    ) async throws {
        guard !certificates.isEmpty else { return }
        await operations.willReplaceCertificate?(.replacingDevelopmentCertificate)
        for certificate in certificates {
            try await operations.revokeCertificate(certificate.serialNumber)
        }
        await operations.willReplaceCertificate?(.developmentCertificateReplaced)
    }

    private static func normalize(_ serialNumber: String) -> String {
        let hexadecimal = serialNumber.filter(\.isHexDigit).uppercased()
        let withoutLeadingZeros = hexadecimal.drop(while: { $0 == "0" })
        return withoutLeadingZeros.isEmpty ? "0" : String(withoutLeadingZeros)
    }
}
