//
//  SigningFailureRemedy.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The next step for a signing or certificate failure, when one can be named.
///
/// Signing errors arrive as sentences from four different places — the backend,
/// the security framework, the profile parser and this app's own preflight —
/// and the majority of them describe what went wrong without saying what to do
/// about it. A sheet that only repeats the backend's wording leaves the import
/// screen exactly as stuck as before it opened.
///
/// The table is deliberately phrase-based and conservative: a message that does
/// not match gets no invented advice, and a match names the concrete remedy
/// rather than a category. Several distinct failures share one cause (a profile
/// that does not cover the bundle) and one remedy, so the table is keyed on the
/// cause rather than on the error type.
public enum SigningFailureRemedy {
    private static let table: [(keywords: [String], remedy: String)] = [
        (
            ["revoked"],
            "That certificate has been revoked by Apple. Import a new certificate, or create one with your Apple Account."
        ),
        (
            ["expired"],
            "The credential has expired. Renew the profile or import a current certificate, then sign again."
        ),
        (
            ["incorrect password", "wrong password", "password was incorrect", "bad password"],
            "The archive did not open with that password. Enter the password the .p12 was exported with; it is not your Apple Account password."
        ),
        (
            ["no private key", "missing private key", "without its private key"],
            "This archive carries a certificate but no private key, so it cannot sign. Export the certificate again with its key included."
        ),
        (
            ["not a pkcs12", "not pkcs#12", "unsupported archive", "malformed pkcs12"],
            "That file is not a PKCS#12 archive. Export the certificate as a .p12 that includes the private key, and import that."
        ),
        (
            ["application-identifier", "bundle identifier does not match", "does not cover"],
            "The profile does not cover this bundle identifier. Choose a profile issued for it, or change the package's identifier in the options."
        ),
        (
            ["no capable", "capabilities", "capability"],
            "No available signing backend declares the capabilities this package needs. Enable the backend that does in Settings, or relax the package's entitlements."
        ),
        (
            ["team identifier", "different team"],
            "The certificate and the profile come from different teams. Use a certificate and a profile issued to the same team."
        ),
        (
            ["keychain"],
            "The private key could not be stored in the Keychain. Unlock the device and try again; if it persists, remove the stored identity and re-import."
        ),
    ]

    /// Guidance for a signing or certificate failure, or `nil` when nothing
    /// specific is known — in which case the caller should show only the reason.
    public static func guidance(for message: String) -> String? {
        let haystack = message.lowercased()
        for entry in table where entry.keywords.contains(where: haystack.contains) {
            return entry.remedy
        }
        return nil
    }
}
