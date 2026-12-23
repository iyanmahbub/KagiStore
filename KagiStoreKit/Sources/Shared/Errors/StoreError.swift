//
//  StoreError.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The unified error type for everything KagiStoreKit does.
///
/// Each case maps to a user-facing recovery hint through
/// `recoverySuggestion`, so the UI never has to guess what a failure means.
public enum StoreError: Error, Equatable, Sendable {
    /// The network could not be reached at all.
    case networkUnavailable(String)
    /// An HTTP response came back outside the 2xx range.
    case httpStatus(code: Int, url: String)
    /// A payload could not be decoded as the expected document.
    case decodingFailed(String)
    /// The response was not valid JSON where JSON was required.
    case invalidJSON(String)
    /// A package archive was malformed or unsupported.
    case archiveInvalid(String)
    /// A package did not match the checksum the feed published.
    case checksumMismatch(expected: String, actual: String)
    /// No signing identity was available for the request.
    case noSigningIdentity
    /// The provisioning profile is missing, expired, or does not cover the
    /// bundle identifier being signed.
    case profileUnavailable(String)
    /// The signing operation itself failed.
    case signingFailed(String)
    /// The device link is not connected.
    case deviceNotConnected
    /// The loopback VPN is not active; the user must enable it.
    case loopbackRequired
    /// No pairing record is available for this device.
    case pairingRequired
    /// A free account's profile expired and a full re-sign is needed.
    case profileExpired
    /// The request was cancelled by the user.
    case cancelled
    /// A precondition of the pipeline was not met.
    case preconditionFailed(String)
    /// The transfer grew past the configured package-download size guard.
    case downloadTooLarge(limit: Int64)
    /// A response exceeded a caller's resource-safety limit.
    case responseTooLarge(limit: Int64)
    /// No signing signer declares every capability the request needs.
    case noCompatibleSigner(String)

    public var errorDescription: String? {
        switch self {
        case .networkUnavailable(let detail):
            return "The network is unavailable (\(detail))."
        case .httpStatus(let code, let url):
            return "The server returned HTTP \(code) for \(url)."
        case .decodingFailed(let detail):
            return "The document could not be read (\(detail))."
        case .invalidJSON(let detail):
            return "The document is not valid JSON (\(detail))."
        case .archiveInvalid(let detail):
            return "The package is not a valid archive (\(detail))."
        case .checksumMismatch:
            return "The downloaded package does not match its published checksum."
        case .noSigningIdentity:
            return "No signing certificate is available."
        case .profileUnavailable(let detail):
            return "No usable provisioning profile (\(detail))."
        case .signingFailed(let detail):
            return "Signing failed (\(detail))."
        case .deviceNotConnected:
            return "The device link is not connected."
        case .loopbackRequired:
            return "The loopback VPN is not active."
        case .pairingRequired:
            return "This device is not paired yet."
        case .profileExpired:
            return "The provisioning profile has expired."
        case .cancelled:
            return "The operation was cancelled."
        case .preconditionFailed(let detail):
            return "A required step was not satisfied (\(detail))."
        case .downloadTooLarge(let limit):
            return "The download exceeds the \(ByteCountFormatter.string(fromByteCount: limit, countStyle: .file)) guard."
        case .responseTooLarge(let limit):
            return "The server response exceeds the \(ByteCountFormatter.string(fromByteCount: limit, countStyle: .file)) safety limit."
        case .noCompatibleSigner(let detail):
            return "No signing signer can run this request (\(detail))."
        }
    }

    public var recoverySuggestion: String? {
        switch self {
        case .networkUnavailable:
            return "Check your connection and try again."
        case .httpStatus(404, _), .httpStatus(410, _):
            return "The file may have moved. Refresh sources and retry."
        case .httpStatus(401, _), .httpStatus(403, _):
            return "The server refused the request. Sign in again or check the URL."
        case .httpStatus(500..., _):
            return "The server is having trouble. Try again in a moment."
        case .httpStatus:
            return "The request could not be completed. Try again."
        case .decodingFailed, .invalidJSON:
            return "The feed may be malformed. Disable it in Sources or report it."
        case .archiveInvalid:
            return "Pick a different IPA or TIPA file."
        case .checksumMismatch:
            return "Delete the download and fetch it again."
        case .noSigningIdentity:
            return "Import a certificate in Certificates, or sign in with your Apple ID."
        case .profileUnavailable:
            return "Import the provisioning profile that belongs to this certificate."
        case .signingFailed:
            return "Try another identity, or re-import the certificate."
        case .deviceNotConnected:
            return "Open Tools → Pairing and reconnect."
        case .loopbackRequired:
            return "Enable the loopback VPN in Settings → Loopback, then retry."
        case .pairingRequired:
            return "Import a pairing record in Tools → Pairing."
        case .profileExpired:
            return "Refresh the app from Library, or re-sign it with a new profile."
        case .cancelled:
            return nil
        case .preconditionFailed:
            return "Follow the prompt to satisfy the missing requirement, then retry."
        case .downloadTooLarge:
            return "Turn off the size guard in Settings → Downloads, or pick a smaller package."
        case .responseTooLarge:
            return "The source feed may be unusually large or malformed. Review it in Sources or contact its publisher."
        case .noCompatibleSigner:
            return "Drop the optional edits or injections, or pick another signer in Settings → Signing."
        }
    }
}

extension StoreError: LocalizedError {}
