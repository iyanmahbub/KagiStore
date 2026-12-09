// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation
import KagiFoundation
import Security

/// Reserved interface for KagiStore's in-house signing engine.
public actor CoreCodeSigner {
    /// Signing inputs shared with app-layer orchestration.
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
    }

    public init() {}

    // swiftlint:disable function_parameter_count
    /// Reserved entry point; signing support will be implemented in a future release.
    public func signIPA(
        at ipaURL: URL,
        p12Data: Data,
        p12Password: String,
        mobileProvisionData: Data,
        configuration: Configuration,
        outputDirectory: URL
    ) async throws -> URL {
        _ = (ipaURL, p12Data, p12Password, mobileProvisionData, configuration, outputDirectory)
        throw KagiError.unavailable("CoreCodeSigner is reserved for a future release.")
    }
    // swiftlint:enable function_parameter_count
}
