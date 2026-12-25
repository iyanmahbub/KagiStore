//
//  FreeProfileAppLimit.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Recognizes the two Apple developer-account failures that most often block
/// sideloading on a free account: installd's per-device app limit and the
/// development-certificate slot limit.
///
/// Both arrive from the device as raw strings, so the pipeline can only act
/// on them by recognizing Apple's exact wording. Parsing stays strict: the
/// app-limit list is read only from installd's `{( ... )}` form, and an
/// application identifier is reduced to its bundle identifier only when its
/// prefix is a plausible ten-character team identifier.
///
/// The behavior mirrors the free-profile handling in Apparition's
/// `Probe/AppLimit.swift` and `Probe/DeveloperSlots.swift`
/// (https://github.com/illixion/Apparition, MIT). KagiStore's implementation
/// is independent and limited to classification and parsing; it never
/// revokes certificates, deletes App IDs, or infers that a slot is free.
public enum FreeProfileAppLimit {
    /// installd's wording when a fourth app signed with a free developer
    /// profile is installed. A free profile allows three at a time.
    public static let appLimitMarker =
        "maximum number of installed apps using a free developer profile"

    /// True when `text` is installd's free-profile app-limit error.
    public static func isAppLimitError(_ text: String) -> Bool {
        text.range(of: appLimitMarker, options: .caseInsensitive) != nil
    }

    /// True when `text` is Apple's development-certificate slot limit.
    public static func isCertificateSlotError(_ text: String) -> Bool {
        let lowered = text.lowercased()
        return lowered.contains("7460")
            || lowered.contains("maximum number of certificates")
    }

    /// The bundle identifiers installd lists as holding the device's free
    /// profile slots, in the order it printed them.
    ///
    /// Returns `nil` when `text` is not an app-limit error, an empty list
    /// when it is one but names no apps, and the parsed identifiers
    /// otherwise. Each application identifier has its team prefix removed.
    public static func blockingBundleIdentifiers(in text: String) -> [String]? {
        guard isAppLimitError(text) else { return nil }
        guard
            let marker = text.range(of: appLimitMarker, options: .caseInsensitive),
            let open = text.range(of: "{(", range: marker.upperBound..<text.endIndex),
            let close = text.range(of: ")}", range: open.upperBound..<text.endIndex)
        else { return [] }

        let junk = CharacterSet.whitespacesAndNewlines
            .union(CharacterSet(charactersIn: "\"\\"))
        return text[open.upperBound..<close.lowerBound]
            .split(separator: ",")
            .map { String($0).trimmingCharacters(in: junk) }
            .filter { !$0.isEmpty }
            .map(bundleIdentifier(fromApplicationIdentifier:))
    }

    /// Reduces an application identifier such as
    /// `V4H6J97B85.com.example.app` to `com.example.app`. A prefix is
    /// treated as a team identifier only when it is exactly ten ASCII
    /// uppercase letters or digits; anything else is left intact.
    public static func bundleIdentifier(fromApplicationIdentifier identifier: String) -> String {
        guard let dot = identifier.firstIndex(of: ".") else { return identifier }
        let prefix = identifier[..<dot]
        let isTeam = prefix.count == 10
            && prefix.allSatisfy { $0.isASCII && ($0.isUppercase || $0.isNumber) }
        return isTeam ? String(identifier[identifier.index(after: dot)...]) : identifier
    }
}
