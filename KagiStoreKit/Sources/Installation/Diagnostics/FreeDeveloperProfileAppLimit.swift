//
//  FreeDeveloperProfileAppLimit.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// The device-side limit on apps signed by a free Apple ID.
///
/// iOS allows three installed apps per free developer profile. A fourth install
/// is refused by `installd`, not by signing, and the refusal names the apps that
/// hold the slots:
///
/// ```
/// Application verification failed: This device has reached the maximum number
/// of installed apps using a free developer profile: {(
///     "TEAMID.bundle.id",
///     ...
/// )}
/// ```
///
/// This type recognises that refusal and recovers the bundle identifiers, so the
/// user is told which apps to remove instead of seeing a signing error that has
/// nothing wrong with it. Nothing here changes signing: the package was valid.
///
/// The error's shape and the team-prefix rule were identified from
/// `Probe/AppLimit.swift` in illixion/Apparition at commit
/// `85cd669d8b8563bcb2ada927f6950f4737df1460` (MIT); this parsing is an
/// independent implementation. Attribution is recorded in `NOTICE`.
public struct FreeDeveloperProfileAppLimit: Equatable, Sendable {
    /// How iOS words the refusal. Matching ignores case and surrounding text.
    public static let marker =
        "maximum number of installed apps using a free developer profile"

    /// Application identifiers exactly as the device printed them, in its order.
    public let occupiedApplicationIdentifiers: [String]

    /// The same entries with a leading team identifier removed, deduplicated and
    /// in device order. Empty when the device recognised the limit but named no
    /// apps, which the error does when it has no set to print.
    public let occupiedBundleIdentifiers: [String]

    /// Guidance for the downloads list. It names the removal step, because
    /// nothing about this package or its signing needs to change.
    public var guidance: String {
        if occupiedBundleIdentifiers.isEmpty {
            return """
                iOS allows three installed apps per free Apple ID. Remove an app \
                signed by this account, then install this one again.
                """
        }
        let names = occupiedBundleIdentifiers.joined(separator: ", ")
        return """
            iOS allows three installed apps per free Apple ID, and this device \
            already has its slots: \(names). Remove one of them, then install this \
            one again.
            """
    }

    /// Recognises the free-profile limit in `message`, or returns `nil` when the
    /// text is some other failure.
    public static func parse(from message: String) -> FreeDeveloperProfileAppLimit? {
        guard let markerRange = message.range(
            of: marker, options: [.caseInsensitive])
        else { return nil }
        let rest = message[markerRange.upperBound...]

        // `installd` prints an NSSet: `{( "a", "b" )}`. Without both delimiters
        // the limit is still the cause, but no app names are available.
        guard let open = rest.range(of: "{("),
            let close = rest.range(of: ")}", range: open.upperBound..<rest.endIndex)
        else {
            return FreeDeveloperProfileAppLimit(
                occupiedApplicationIdentifiers: [],
                occupiedBundleIdentifiers: [])
        }

        let separators = CharacterSet.whitespacesAndNewlines.union(
            CharacterSet(charactersIn: "\"\\"))
        let identifiers = rest[open.upperBound..<close.lowerBound]
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: separators) }
            .filter { !$0.isEmpty }
        guard !identifiers.isEmpty else {
            return FreeDeveloperProfileAppLimit(
                occupiedApplicationIdentifiers: [],
                occupiedBundleIdentifiers: [])
        }

        var seen = Set<String>()
        let bundleIdentifiers = identifiers
            .map(bundleIdentifier(fromApplicationIdentifier:))
            .filter { seen.insert($0).inserted }
        return FreeDeveloperProfileAppLimit(
            occupiedApplicationIdentifiers: identifiers,
            occupiedBundleIdentifiers: bundleIdentifiers)
    }

    /// `V4H6J97B85.com.example.app` becomes `com.example.app`.
    ///
    /// A team identifier is exactly ten upper-case ASCII letters or digits. Any
    /// other leading component is part of the bundle identifier and is kept, so
    /// a name such as `com.example.app` is never shortened to `example.app`.
    static func bundleIdentifier(fromApplicationIdentifier identifier: String) -> String {
        guard let dot = identifier.firstIndex(of: ".") else { return identifier }
        let prefix = identifier[..<dot]
        guard prefix.count == teamIdentifierLength, prefix.allSatisfy({
            ($0.isASCII && $0.isUppercase) || ($0.isASCII && $0.isNumber)
        }) else { return identifier }
        let remainder = identifier[identifier.index(after: dot)...]
        return remainder.isEmpty ? identifier : String(remainder)
    }

    private static let teamIdentifierLength = 10
}
