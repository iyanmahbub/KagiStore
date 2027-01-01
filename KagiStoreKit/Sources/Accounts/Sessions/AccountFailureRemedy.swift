//
//  AccountFailureRemedy.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The next step for an account, pairing or Anisette failure, when one can be named.
///
/// These failures arrive as sentences from three different places — the account
/// session layer, the pairing record reader and whichever Anisette endpoint the
/// user selected — and most of them describe a cause without naming a move. The
/// sheets showed the sentence and stopped there, which is worst precisely where
/// a user is stuck: halfway through a sign-in they cannot finish.
///
/// The table stays conservative. A message it does not recognise gets no advice,
/// and no entry suggests a workaround that would put an Apple Account password,
/// a session token or a pairing record anywhere other than where this app keeps
/// them: the device Keychain, or the endpoint the user chose.
public enum AccountFailureRemedy {
    private static let table: [(keywords: [String], remedy: String)] = [
        (
            ["-80045", "-80046", "-45061", "-27952"],
            "Apple rejected the Anisette machine identity, not necessarily your password. KagiStore will try the other saved healthy endpoints once each. If they all fail, add a trusted endpoint or wait for its cooldown; each endpoint keeps its own device identity."
        ),
        (
            ["-22410", "-22411", "-21668", "-20102"],
            "Apple is limiting authentication attempts. Stop retrying, wait for the stated cooldown, then try once. Switching endpoints does not bypass an account-level rate limit."
        ),
        (
            ["-20209", "-20751"],
            "Apple reports that this account is locked. Unlock it through Apple's account recovery before trying again; KagiStore will not keep retrying a locked account."
        ),
        (
            ["-22406"],
            "Apple rejected the account credentials. Check the Apple ID and password, then start a fresh sign-in. KagiStore will not try other Anisette endpoints for a credential error."
        ),
        (
            ["-21669", "-22421"],
            "Apple rejected the verification code. Request a fresh code and enter it before the challenge expires. If the challenge has expired, return to Account and sign in again."
        ),
        (
            ["app-specific password"],
            "An Apple Account with two-factor authentication needs the six-digit code, not an app-specific password."
        ),
        (
            ["two-factor", "two factor", "2fa", "verification code", "code expired"],
            "Enter the six-digit code shown on a device already signed in to this Apple Account. Codes expire quickly, so request a new one if it is rejected."
        ),
        (
            ["incorrect", "invalid credentials", "wrong password", "unauthorized"],
            "Check the Apple Account password. If it changed recently, sign in again on a trusted device first, then retry here."
        ),
        (
            ["session", "authenticate again", "reattach"],
            "The session has ended. Sign in again; certificates you already imported stay in the Keychain."
        ),
        (
            ["anisette"],
            "Sign-in cannot continue without a working Anisette server. Choose another endpoint from the list, or host your own and trust it deliberately."
        ),
        (
            ["pairing"],
            "This pairing record cannot open a device session. Import a fresh record made on a computer, or use the OTA handoff route instead."
        ),
        (
            ["keychain"],
            "Stored credentials could not be read from the device Keychain. Unlock the device and try again; if it persists, re-import the record."
        ),
        (
            ["storage limit", "pool is full", "list is full"],
            "The saved list is full. Remove an entry that is no longer used, then retry."
        ),
        (
            ["camera"],
            "Allow camera access in Settings to scan a code, or type the address instead."
        ),
        (
            ["offline", "network", "timed out", "timeout", "unreachable", "not reachable"],
            "The device could not reach the server. Check the connection and retry."
        ),
    ]

    /// Guidance for an account, pairing or Anisette failure, or `nil` when
    /// nothing specific is known.
    public static func guidance(for message: String) -> String? {
        let haystack = message.lowercased()
        for entry in table where entry.keywords.contains(where: haystack.contains) {
            return entry.remedy
        }
        return nil
    }
}
