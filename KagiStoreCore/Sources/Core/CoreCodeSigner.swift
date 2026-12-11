// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import Signing

/// KagiStore's signing boundary, currently backed by the hardened Standard pipeline.
public actor CoreCodeSigner {
    /// Compact compatibility configuration for clients that only customize core bundle metadata.
    public struct Configuration: Sendable {
        public let bundleIdentifier: String
        public let displayName: String
        public let version: String
        public let entitlementsXML: String?

        public init(
            bundleIdentifier: String,
            displayName: String,
            version: String,
            entitlementsXML: String? = nil
        ) {
            self.bundleIdentifier = bundleIdentifier
            self.displayName = displayName
            self.version = version
            self.entitlementsXML = entitlementsXML
        }

        var signingConfiguration: SigningConfiguration {
            SigningConfiguration(
                customBundleIdentifier: bundleIdentifier,
                customDisplayName: displayName,
                customVersion: version,
                customEntitlementsXML: entitlementsXML
            )
        }
    }

    private let standardFallback: CertificateSigningService

    public init(standardFallback: CertificateSigningService = CertificateSigningService()) {
        self.standardFallback = standardFallback
    }

    // The legacy-style entry point returns the generated IPA location.
    // swiftlint:disable:next function_parameter_count
    public func signIPA(
        at ipaURL: URL,
        p12Data: Data,
        p12Password: String,
        mobileProvisionData: Data,
        configuration: Configuration,
        outputDirectory: URL
    ) async throws -> URL {
        let artifact = try await signIPA(
            at: ipaURL,
            p12Data: p12Data,
            p12Password: p12Password,
            mobileProvisionData: mobileProvisionData,
            configuration: configuration.signingConfiguration,
            outputDirectory: outputDirectory
        )
        return artifact.signedIPAURL
    }

    // swiftlint:disable:next function_parameter_count
    public func signIPA(
        at ipaURL: URL,
        p12Data: Data,
        p12Password: String,
        mobileProvisionData: Data,
        configuration: SigningConfiguration,
        hostOSVersion: String = "18.0",
        deviceUDID: String? = nil,
        revocationStatus: RevocationStatus? = nil,
        outputDirectory: URL? = nil
    ) async throws -> SignedArchiveArtifact {
        try await standardFallback.signIPA(
            archiveURL: ipaURL,
            p12Data: p12Data,
            p12Password: p12Password,
            mobileProvisionData: mobileProvisionData,
            configuration: configuration,
            hostOSVersion: hostOSVersion,
            deviceUDID: deviceUDID,
            revocationStatus: revocationStatus,
            outputDirectory: outputDirectory
        )
    }
}
