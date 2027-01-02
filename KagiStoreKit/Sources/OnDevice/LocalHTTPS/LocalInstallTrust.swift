//
//  LocalInstallTrust.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import Security

/// Whether this device will accept the loopback install server's certificate.
///
/// The OTA handoff needs HTTPS: iOS refuses `itms-services` manifests served over
/// plain HTTP. KagiStore therefore issues its own local CA and offers a trust
/// profile — and until that profile is installed *and* full trust is switched on
/// for it, Safari rejects the connection. Without this check the app offered a
/// handoff that could only fail in a way iOS reports as a generic network error.
///
/// The evaluation uses the same server leaf certificate and SSL policy the
/// connection will use, against the system's anchors: it asks the device the
/// question the device will answer for Safari.
public enum LocalInstallTrust {
    /// The host the install server binds to and the certificate names.
    public static let serverHost = "127.0.0.1"

    public enum Status: Equatable, Sendable {
        /// The system trusts the served certificate for the install host.
        case trusted
        /// The certificate is not trusted; the detail says what the system said.
        case untrusted(String)
        /// Trust could not be determined, so the handoff is not attempted.
        case unavailable(String)

        public var isTrusted: Bool {
            if case .trusted = self { return true }
            return false
        }

        /// Text for a status row or an installation failure.
        public var message: String {
            switch self {
            case .trusted:
                return "This device trusts the local install certificate."
            case .untrusted(let detail):
                return
                    "This device does not trust the local install certificate yet (\(detail)). Export the trust profile in Settings, install it, then enable full trust for it in Settings › General › About › Certificate Trust Settings."
            case .unavailable(let detail):
                return "The local install certificate could not be checked: \(detail)"
            }
        }
    }

    /// Evaluates the served certificate against the system's trust anchors.
    public static func evaluate(host: String = serverHost) -> Status {
        let identity: LocalInstallCA.ServerIdentity
        do {
            identity = try LocalInstallCA.serverIdentity()
        } catch {
            return .unavailable("the certificate could not be prepared (\(error))")
        }
        guard
            let certificate = SecCertificateCreateWithData(
                nil, identity.certificateDER as CFData)
        else {
            return .unavailable("the served certificate is not a valid certificate")
        }

        let policy = SecPolicyCreateSSL(true, host as CFString)
        var trust: SecTrust?
        let creation = SecTrustCreateWithCertificates(
            certificate as CFTypeRef, policy, &trust)
        guard creation == errSecSuccess, let trust else {
            return .unavailable("the system could not build a trust object (OSStatus \(creation))")
        }
        var error: CFError?
        if SecTrustEvaluateWithError(trust, &error) {
            return .trusted
        }
        let detail = (error as Error?)?.localizedDescription ?? "not trusted"
        return .untrusted(detail)
    }
}
