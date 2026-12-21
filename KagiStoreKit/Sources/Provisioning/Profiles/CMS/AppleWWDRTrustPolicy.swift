//
//  AppleWWDRTrustPolicy.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
#if canImport(CryptoKit)
    import CryptoKit
#endif

/// Cryptographic pins for Apple Worldwide Developer Relations intermediates.
/// Digests were calculated from the DER certificates shipped by Feather at
/// Odysseus `6ec6d6062ed6ccc3460fdb6b16323c03dbcc4cbd`, under
/// `Feather/Resources/WWDR/AppleWWDRCA*.cer`. This stores only SHA-256 pins,
/// not the upstream certificate files.
enum AppleWWDRTrustPolicy {
    /// Apple trust anchors allowed to terminate signing/revocation chains.
    /// SHA-256 pins are published by Apple Support in its Root Store table:
    /// https://support.apple.com/en-us/121728
    private static let pinnedRootSHA256: Set<String> = [
        "b0b1730ecbc7ff4505142c49f1295e6eda6bcaed7e2c68c5be91b5a11001f024",  // Apple Root CA
        "63343abfb89a6a03ebb57e9b3f5fa7be7c4f5c756f3017b3a8c488c3653e9179",  // Apple Root CA - G3
    ]

    private static let pinnedSHA256: Set<String> = [
        "ce057691d730f89ca25e916f7335f4c8a15713dcd273a658c024023f8eb809c2",
        "9ed4b3b88c6a339cf1387895bda9ca6ea31a6b5ce9edf7511845923b0c8ac94c",
        "dcf21878c77f4198e4b4614f03d696d89c66c66008d4244e1b99161aac91601f",
        "ea4757885538dd8cb59ff4556f676087d83c85e70902c122e42c0808b5bce14c",
        "53fd008278e5a595fe1e908ae9c5e5675f26243264a5a6438c023e3ce2870760",
        "bdd4ed6e74691f0c2bfd01be0296197af1379e0418e2d300efa9c3bef642ca30",
    ]

    static func isPinnedSHA256(_ value: String) -> Bool {
        pinnedSHA256.contains(value.lowercased())
    }

    static func isPinnedAppleRootSHA256(_ value: String) -> Bool {
        pinnedRootSHA256.contains(value.lowercased())
    }

    static func containsPinnedIntermediate(in certificates: [Data]) -> Bool {
        containsAny(certificateDERs: certificates, fingerprints: pinnedSHA256)
    }

    static func containsPinnedAppleRoot(in certificates: [Data]) -> Bool {
        containsAny(certificateDERs: certificates, fingerprints: pinnedRootSHA256)
    }

    private static func containsAny(
        certificateDERs: [Data],
        fingerprints: Set<String>
    ) -> Bool {
        #if canImport(CryptoKit)
            return certificateDERs.contains { der in
                let digest = CryptoKit.SHA256.hash(data: der)
                let value = digest.map { String(format: "%02x", $0) }.joined()
                return fingerprints.contains(value)
            }
        #else
            return false
        #endif
    }
}
