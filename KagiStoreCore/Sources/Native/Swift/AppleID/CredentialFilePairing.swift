// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Classifies and pairs PKCS#12 identities with provisioning profiles from one document-picker result.
public enum CredentialFilePairing {
    public struct Pair: Sendable, Equatable {
        public let identity: URL
        public let profile: URL
    }

    public enum PairingError: Error, Equatable {
        case missingIdentity
        case missingProfile
        case ambiguousSelection
    }

    /// Returns one unambiguous pair, matching extensions case-insensitively.
    public static func pair(from urls: [URL]) throws -> Pair {
        let identities = urls.filter { ["p12", "pfx"].contains($0.pathExtension.lowercased()) }
        let profiles = urls.filter { ["mobileprovision", "provisionprofile"].contains($0.pathExtension.lowercased()) }
        guard identities.count <= 1, profiles.count <= 1 else { throw PairingError.ambiguousSelection }
        guard let identity = identities.first else { throw PairingError.missingIdentity }
        guard let profile = profiles.first else { throw PairingError.missingProfile }
        return Pair(identity: identity, profile: profile)
    }
}
