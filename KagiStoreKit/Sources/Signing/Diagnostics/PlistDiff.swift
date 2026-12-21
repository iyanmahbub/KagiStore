//
//  PlistDiff.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Compares plist entries against a reference set, such as what a
/// provisioning profile grants or an app's untouched Info.plist.
public enum PlistDiff {
    public enum Match: Equatable {
        case matches
        case missing
        case differs
    }

    /// How one entry compares against the reference.
    public static func match(
        key: String, value: Any,
        against reference: [String: Any]
    ) -> Match {
        guard let referenceValue = reference[key] else { return .missing }
        return equal(value, referenceValue) ? .matches : .differs
    }

    /// Count of entries that don't cleanly match; a nil reference
    /// (nothing selected) flags nothing.
    public static func flaggedCount(
        in dict: [String: Any],
        against reference: [String: Any]?
    ) -> Int {
        guard let reference else { return 0 }
        return dict.reduce(into: 0) { count, entry in
            if match(
                key: entry.key, value: entry.value,
                against: reference) != .matches
            {
                count += 1
            }
        }
    }

    /// Foundation value comparison: NSString/NSNumber/NSArray/
    /// NSDictionary all implement isEqual correctly, nested included.
    private static func equal(_ a: Any, _ b: Any) -> Bool {
        (a as? NSObject)?.isEqual(b as? NSObject) ?? false
    }
}
