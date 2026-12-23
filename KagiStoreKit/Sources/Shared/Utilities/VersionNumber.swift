//
//  VersionNumber.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// A version number that compares the way app feeds mean it.
///
/// Sources publish versions like `2.4.1`, `1.10.0-beta.3`, or `2024.11.06`.
/// Comparison walks each dot-separated component numerically when both sides
/// are numeric and lexically otherwise, then treats a pre-release suffix
/// (`-beta.3`) as older than the same version without one.
public struct VersionNumber: Equatable, Hashable, Codable, CustomStringConvertible, Comparable, Sendable {
    public let rawValue: String
    private let components: [String]
    private let preRelease: [String]

    public init(_ rawValue: String) {
        self.rawValue = rawValue.trimmingCharacters(in: .whitespaces)
        let base = self.rawValue.split(separator: "-", maxSplits: 1)
        self.components =
            base.first?
            .split(separator: ".", omittingEmptySubsequences: false)
            .map(String.init) ?? []
        self.preRelease =
            base.count > 1
            ? (base[1].split(separator: ".").map(String.init))
            : []
    }

    public var description: String { rawValue }

    /// True when the version carries a pre-release suffix such as `-beta.1`.
    public var isPreRelease: Bool { !preRelease.isEmpty }

    public static func < (lhs: VersionNumber, rhs: VersionNumber) -> Bool {
        let count = max(lhs.components.count, rhs.components.count)
        for index in 0..<count {
            let left = index < lhs.components.count ? lhs.components[index] : "0"
            let right = index < rhs.components.count ? rhs.components[index] : "0"
            switch (Int(left), Int(right)) {
            case let (l?, r?) where l != r:
                return l < r
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            default:
                if left != right {
                    return left < right
                }
            }
        }
        // Same numeric core: a pre-release sorts before the release.
        if lhs.preRelease.isEmpty != rhs.preRelease.isEmpty {
            return !lhs.preRelease.isEmpty
        }
        for index in 0..<max(lhs.preRelease.count, rhs.preRelease.count) {
            let left = index < lhs.preRelease.count ? lhs.preRelease[index] : ""
            let right = index < rhs.preRelease.count ? rhs.preRelease[index] : ""
            if left == right { continue }
            switch (Int(left), Int(right)) {
            case let (l?, r?):
                return l < r
            default:
                return left < right
            }
        }
        return false
    }

    public static func == (lhs: VersionNumber, rhs: VersionNumber) -> Bool {
        lhs.rawValue == rhs.rawValue
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(rawValue)
    }
}
