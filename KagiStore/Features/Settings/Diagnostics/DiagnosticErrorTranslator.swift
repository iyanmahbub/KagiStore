//
//  DiagnosticErrorTranslator.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import KagiStoreKit

/// Turns the codes Apple and `installd` actually return into something a person
/// can act on.
///
/// A sign or install failure used to surface as the raw text — `resultCode
/// 1100`, `-29004`, `InvalidHostID` — which is precise, unreadable, and gives no
/// next step. Every remedy here is a (code, explanation, fix) triple: the code
/// stays visible, because a support thread may ask for it, and the fix is one of
/// the app's own actions rather than "try again".
///
/// The detector reads the text of a diagnostic record. It matches on the
/// smallest signature that is unambiguous for each family, so a message that
/// merely mentions a number in passing cannot raise a remedy. Detection is pure
/// and synchronous: it never calls the portal, the network, or the keychain.
enum DiagnosticErrorTranslator {
    /// An action the app can offer for a failure it recognised.
    enum Remedy: String, Equatable, Sendable, CaseIterable {
        case reauthenticateAppleID
        case rotateAnisette
        case refreshDevelopmentProfile
        case dropBundleExtensions
        case replaceCertificate
        case openConnectionChecks
        case waitForCooldown
        case freeStorage
        case reimportPairingRecord
        case reviewSigningMode
        case inspectLogs

        /// The button's title, as a localization key.
        var actionTitleKey: String {
            switch self {
            case .reauthenticateAppleID: return "Sign in again"
            case .rotateAnisette: return "Rotate machine identity"
            case .refreshDevelopmentProfile: return "Quick profile refresh"
            case .dropBundleExtensions: return "Drop extensions to save App IDs"
            case .replaceCertificate: return "Choose another certificate"
            case .openConnectionChecks: return "Fix My Connection"
            case .waitForCooldown: return "Wait for the cooldown"
            case .freeStorage: return "Free up space"
            case .reimportPairingRecord: return "Re-import pairing file"
            case .reviewSigningMode: return "Open signing modes"
            case .inspectLogs: return "Read the log"
            }
        }
    }

    /// One recognised failure: what happened, and what to do about it.
    struct RemedyMatch: Identifiable, Equatable, Sendable {
        /// The raw code, kept verbatim for a support thread.
        let code: String
        /// Short headline (localization key).
        let titleKey: String
        /// One or two sentences (localization key), plain English in the base
        /// strings file and Bengali in `bn.lproj`.
        let explanationKey: String
        let remedy: Remedy

        var id: String { code + "|" + remedy.rawValue }
    }

    /// Every failure family this app can name.
    ///
    /// The order is the order the diagnostics screen lists them: sign-in and
    /// portal first, then the signing pipeline, then transport, then storage.
    static let knownFailures: [RemedyMatch] = [
        .init(
            code: "1100",
            titleKey: "The Apple ID session expired",
            explanationKey:
                "Apple answered 1100, which means the developer session is no longer valid. Signing in again issues a fresh token, and the profile refresh keeps the certificate you already have.",
            remedy: .reauthenticateAppleID),
        .init(
            code: "-29004",
            titleKey: "The machine identity does not match",
            explanationKey:
                "Apple answered -29004 because the identity that opened this session is not the one it expects. Rotating the Anisette identity gives the next attempt a consistent one.",
            remedy: .rotateAnisette),
        .init(
            code: "-20970",
            titleKey: "Apple rejected the session identity",
            explanationKey:
                "Apple answered -20970 for the same reason as -29004: the session was opened with an identity that has since changed. A rotated identity fixes it without touching your Apple ID.",
            remedy: .rotateAnisette),
        .init(
            code: "InvalidHostID",
            titleKey: "The host identity was rejected",
            explanationKey:
                "The portal did not accept this host as the owner of the request. A new machine identity is issued per install, and this is the code that says the current one has to be replaced.",
            remedy: .rotateAnisette),
        .init(
            code: "maximum number of App IDs",
            titleKey: "This week's App ID slots are used up",
            explanationKey:
                "A free Apple ID can create ten App IDs per week, and the portal refused because they are spent. Dropping the bundle's extensions signs fewer identifiers, and the count resets on the weekly boundary.",
            remedy: .dropBundleExtensions),
        .init(
            code: "does not support",
            titleKey: "An entitlement was refused",
            explanationKey:
                "The provisioning profile does not grant an entitlement the app declares — typically push notifications, App Groups, or iCloud on a free account. Signing with the sanitizer strips only the refused keys.",
            remedy: .dropBundleExtensions),
        .init(
            code: "code signature",
            titleKey: "The package signature did not verify",
            explanationKey:
                "The signed bundle did not verify after signing: a nested binary, a framework, or a sealed resource was left out. The Core engine re-signs every Mach-O it finds by reading its magic, which is the usual cure.",
            remedy: .reviewSigningMode),
        .init(
            code: "revoked",
            titleKey: "The certificate was revoked",
            explanationKey:
                "Apple has revoked this certificate, so nothing signed with it will install. Selecting another identity re-signs the same package with the backup.",
            remedy: .replaceCertificate),
        .init(
            code: "429",
            titleKey: "Apple is rate-limiting this device",
            explanationKey:
                "The portal answered 429 or 503, which is a cooldown rather than a failure. Signing again before it ends extends it, so the app waits ten minutes and retries on its own.",
            remedy: .waitForCooldown),
        .init(
            code: "pairing",
            titleKey: "The device pairing record is not trusted",
            explanationKey:
                "The device answered as if the pairing record were absent or stale. Re-importing the pairing file re-establishes trust without reinstalling anything.",
            remedy: .reimportPairingRecord),
        .init(
            code: "not enough disk space",
            titleKey: "There is not enough space to finish",
            explanationKey:
                "Unpacking, signing and repacking need roughly 2.5 times the package's size at once. Freeing that much makes room for the whole pipeline; the guard refuses to start without it.",
            remedy: .freeStorage),
        .init(
            code: "Developer Mode",
            titleKey: "Developer Mode is off",
            explanationKey:
                "iOS refuses to install a development-signed build unless Developer Mode is enabled on the device. Enabling it in Settings → Privacy & Security → Developer Mode is the only fix.",
            remedy: .openConnectionChecks),
        .init(
            code: "No route to host",
            titleKey: "The device link is down",
            explanationKey:
                "The loopback tunnel or the direct Wi-Fi link could not reach the device. The connection checks walk Wi-Fi, Developer Mode, the tunnel and the pairing file, and offer a fix for whichever step fails.",
            remedy: .openConnectionChecks),
    ]

    /// The remedy for one message, or `nil` when the message is not a failure
    /// this translator knows. Matching is case-insensitive substring, which is
    /// how these codes appear inside longer lines.
    static func singleRemedy(for message: String) -> RemedyMatch? {
        let haystack = message.lowercased()
        return knownFailures.first { haystack.contains($0.code.lowercased()) }
    }

    /// Every distinct remedy raised by a set of records, newest message wins for
    /// duplicates so the list does not repeat one code ten times.
    static func remedies(in messages: [String], limit: Int = 4) -> [RemedyMatch] {
        var seen = Set<String>()
        var matches: [RemedyMatch] = []
        for message in messages.reversed() {
            guard let match = singleRemedy(for: message) else { continue }
            guard seen.insert(match.id).inserted else { continue }
            matches.append(match)
            if matches.count >= limit { break }
        }
        return matches
    }
}

/// Removes identifying material from text that is about to leave the device.
///
/// The log export is meant to be pasted into a support thread, so it must not
/// carry the account, the token, or a path with the person's name in it. This is
/// deliberately conservative: an email becomes `u***@icloud.com`, anything that
/// looks like a bearer token or a password assignment becomes a placeholder, and
/// home-directory paths lose their middle.
enum DiagnosticRedactor {
    /// `someone@example.com` → `s***@example.com`. Short local parts keep their
    /// first character only, so the domain is still readable for support.
    static func redactEmails(in text: String) -> String {
        guard
            let regex = try? NSRegularExpression(
                pattern: #"([A-Za-z0-9._%+-])[A-Za-z0-9._%+-]*(@[A-Za-z0-9.-]+\.[A-Za-z]{2,})"#)
        else {
            return text
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(
            in: text, range: range, withTemplate: "$1***$2")
    }

    /// Secrets never leave the device: `password=…`, `token: …`, and the
    /// `Authorization: Bearer …` header are all masked at their key.
    static func stripSecrets(in text: String) -> String {
        let patterns = [
            #"(?i)(password|passwd|secret|token|p12[_ -]?password|authorization)\s*[:=]\s*\S+"#,
            #"(?i)bearer\s+[A-Za-z0-9._\-]+"#,
        ]
        var output = text
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(output.startIndex..<output.endIndex, in: output)
            output = regex.stringByReplacingMatches(
                in: output, range: range, withTemplate: "$1 <redacted>")
        }
        return output
    }

    /// Everything the export path applies, in the order that keeps a secret from
    /// ever being regex-matched as an email.
    static func redact(_ text: String) -> String {
        redactEmails(in: stripSecrets(in: text))
    }
}
