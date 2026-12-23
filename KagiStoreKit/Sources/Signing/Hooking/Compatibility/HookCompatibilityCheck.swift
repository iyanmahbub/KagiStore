//
//  HookCompatibilityCheck.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Whether a hook binary can run against a target: architectures
/// must overlap, and the hook cannot demand a newer system than the
/// target declares.
public enum HookCompatibilityCheck {
    /// True when the two architecture lists share at least one
    /// slice. An empty hook list is never compatible; an empty
    /// target list means "unknown", which fails closed.
    public func architecturesOverlap(
        target: [String],
        hook: [String]
    ) -> Bool {
        guard !target.isEmpty, !hook.isEmpty else { return false }
        return !Set(target).isDisjoint(with: hook)
    }

    /// True when the hook's minimum system version is at or below
    /// the target's. Equal versions are compatible.
    public func systemVersions(
        target: String,
        hookMinimum: String
    ) -> Bool {
        let targetParts = target.split(separator: ".").map { Int($0) ?? 0 }
        let hookParts = hookMinimum.split(separator: ".").map { Int($0) ?? 0 }
        for (t, h) in zip(targetParts, hookParts) where t != h {
            return t >= h
        }
        return targetParts.count >= hookParts.count
    }

    public func isCompatible(
        targetArchitectures: [String],
        hookArchitectures: [String],
        targetSystemVersion: String,
        hookMinimumSystemVersion: String
    ) -> Bool {
        architecturesOverlap(
            target: targetArchitectures,
            hook: hookArchitectures)
            && systemVersions(
                target: targetSystemVersion,
                hookMinimum: hookMinimumSystemVersion)
    }
}
