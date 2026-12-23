//
//  ArchivePathGuard.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Rejects archive entry paths that would escape their destination.
///
/// A package is untrusted input: an entry named `Payload/../../evil`
/// must never be written outside the scratch directory it was
/// extracted into. Directories are flattened to their components and
/// anything absolute, parent-relative, or empty is refused.
public enum ArchivePathGuard {
    /// True when `relative` stays inside the directory it resolves
    /// against.
    public static func isSafe(_ relative: String) -> Bool {
        guard !relative.isEmpty else { return false }
        guard !relative.hasPrefix("/"), !relative.contains("//") else { return false }
        // A Windows-style drive or backslash separators have no
        // business in a POSIX extraction path either.
        guard !relative.contains("\\") else { return false }
        guard !relative.hasPrefix("~") else { return false }
        guard !relative.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            return false
        }
        for component in relative.split(separator: "/") {
            if component == ".." || component == "." {
                return false
            }
            if component.isEmpty {
                return false
            }
        }
        return true
    }
}
