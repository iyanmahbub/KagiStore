//
//  VersionNumber.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// A SemVer-style feed version that preserves its source spelling while
/// comparing numeric core components and prerelease identifiers correctly.
/// One or more dotted core numbers are accepted, along with a common `v` tag
/// prefix; build metadata is ignored for precedence, and malformed versions are
/// rejected for updates.
public struct VersionNumber: Equatable, Hashable, Codable, CustomStringConvertible, Comparable, Sendable {
    public let rawValue: String
    private let core: [String]
    private let prerelease: [String]
    public let isValid: Bool

    public init(_ rawValue: String) {
        self.rawValue = rawValue
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let buildParts = trimmed.split(separator: "+", maxSplits: 1, omittingEmptySubsequences: false)
        let versionPart = String(buildParts.first ?? "")
        let normalizedVersionPart: String
        if let prefix = versionPart.first,
            (prefix == "v" || prefix == "V"),
            let firstNumber = versionPart.dropFirst().first,
            firstNumber.isASCII, firstNumber.isNumber
        {
            normalizedVersionPart = String(versionPart.dropFirst())
        } else {
            normalizedVersionPart = versionPart
        }
        let prereleaseParts = normalizedVersionPart.split(
            separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let coreString = String(prereleaseParts.first ?? "")
        self.core = coreString.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        self.prerelease = prereleaseParts.count > 1
            ? prereleaseParts[1].split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            : []
        self.isValid = Self.valid(
            trimmed: trimmed, buildParts: buildParts, core: core,
            prereleaseParts: prereleaseParts, prerelease: prerelease)
    }

    public var description: String { rawValue }
    public var isPreRelease: Bool { !prerelease.isEmpty }

    private static func valid(
        trimmed: String, buildParts: [Substring], core: [String],
        prereleaseParts: [Substring], prerelease: [String]
    ) -> Bool {
        guard !trimmed.isEmpty, !core.isEmpty,
            core.allSatisfy(isValidCoreNumber),
            buildParts.count <= 2,
            buildParts.count == 1 || validIdentifiers(buildParts[1]),
            prereleaseParts.count <= 2,
            prereleaseParts.count == 1 || validPrereleaseIdentifiers(prerelease)
        else { return false }
        return true
    }

    private static func validIdentifiers(_ value: Substring) -> Bool {
        let identifiers = value.split(separator: ".", omittingEmptySubsequences: false)
        return !identifiers.isEmpty && identifiers.allSatisfy { identifier in
            !identifier.isEmpty && identifier.allSatisfy(isIdentifierCharacter)
        }
    }

    private static func validPrereleaseIdentifiers(_ identifiers: [String]) -> Bool {
        !identifiers.isEmpty && identifiers.allSatisfy { identifier in
            guard !identifier.isEmpty, identifier.allSatisfy(isIdentifierCharacter) else {
                return false
            }
            return !isNumeric(identifier) || identifier == "0" || !identifier.hasPrefix("0")
        }
    }

    private static func isValidCoreNumber(_ value: String) -> Bool {
        isNumeric(value) && (value == "0" || !value.hasPrefix("0"))
    }

    private static func isNumeric(_ value: String) -> Bool {
        !value.isEmpty && value.allSatisfy { $0.isASCII && $0.isNumber }
    }

    private static func isIdentifierCharacter(_ character: Character) -> Bool {
        character.isASCII && (character.isLetter || character.isNumber || character == "-")
    }

    public static func < (lhs: VersionNumber, rhs: VersionNumber) -> Bool {
        let count = max(lhs.core.count, rhs.core.count)
        for index in 0..<count {
            let left = index < lhs.core.count ? lhs.core[index] : "0"
            let right = index < rhs.core.count ? rhs.core[index] : "0"
            let comparison = compareCoreToken(left, right)
            if comparison != 0 { return comparison < 0 }
        }
        if lhs.prerelease.isEmpty != rhs.prerelease.isEmpty {
            return !lhs.prerelease.isEmpty
        }
        for index in 0..<max(lhs.prerelease.count, rhs.prerelease.count) {
            guard index < lhs.prerelease.count else { return true }
            guard index < rhs.prerelease.count else { return false }
            let left = lhs.prerelease[index]
            let right = rhs.prerelease[index]
            if left == right { continue }
            let leftNumeric = Self.isNumeric(left)
            let rightNumeric = Self.isNumeric(right)
            if leftNumeric && rightNumeric { return compareNumericStrings(left, right) < 0 }
            if leftNumeric != rightNumeric { return leftNumeric }
            return left < right
        }
        return false
    }

    private static func compareCoreToken(_ lhs: String, _ rhs: String) -> Int {
        let leftNumeric = Self.isNumeric(lhs)
        let rightNumeric = Self.isNumeric(rhs)
        if leftNumeric && rightNumeric { return compareNumericStrings(lhs, rhs) }
        if leftNumeric != rightNumeric { return leftNumeric ? -1 : 1 }
        return lhs == rhs ? 0 : (lhs < rhs ? -1 : 1)
    }

    private static func compareNumericStrings(_ lhs: String, _ rhs: String) -> Int {
        let left = lhs.drop(while: { $0 == "0" })
        let right = rhs.drop(while: { $0 == "0" })
        if left.count != right.count { return left.count < right.count ? -1 : 1 }
        return left == right ? 0 : (left.lexicographicallyPrecedes(right) ? -1 : 1)
    }

    public static func == (lhs: VersionNumber, rhs: VersionNumber) -> Bool {
        !(lhs < rhs) && !(rhs < lhs)
    }

    private enum CodingKeys: String, CodingKey {
        case rawValue
        // Preserve the original synthesized Codable shape for existing clients.
        case components
        case preRelease
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(try values.decode(String.self, forKey: .rawValue))
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(rawValue, forKey: .rawValue)
        try values.encode(core, forKey: .components)
        try values.encode(prerelease, forKey: .preRelease)
    }

    public func hash(into hasher: inout Hasher) {
        var normalized = core
        while normalized.count > 1, normalized.last == "0" { normalized.removeLast() }
        hasher.combine(normalized.map { token in
            Self.isNumeric(token) ? String(token.drop(while: { $0 == "0" })) : token
        })
        hasher.combine(prerelease.map { token in
            Self.isNumeric(token)
                ? String(token.drop(while: { $0 == "0" }))
                : token
        })
    }
}
