// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Numeric semantic-version ordering for feed releases, including prerelease precedence.
struct SemanticVersion: Comparable {
    private enum PrereleaseIdentifier: Equatable, Comparable {
        case number(Int)
        case text(String)

        static func < (lhs: Self, rhs: Self) -> Bool {
            switch (lhs, rhs) {
            case let (.number(left), .number(right)):
                return left < right
            case (.number(_), .text(_)):
                return true
            case (.text(_), .number(_)):
                return false
            case let (.text(left), .text(right)):
                return left < right
            }
        }
    }

    private let components: [Int]
    private let prerelease: [PrereleaseIdentifier]?

    init?(_ rawValue: String) {
        var value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.lowercased().hasPrefix("v") { value.removeFirst() }
        value = String(value.split(separator: "+", maxSplits: 1).first ?? "")
        let sections = value.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let core = sections[0].split(separator: ".", omittingEmptySubsequences: false)
        let parsed = core.compactMap { Int($0) }
        guard !core.isEmpty,
              core.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }),
              parsed.count == core.count else {
            return nil
        }
        components = parsed
        if sections.count == 1 {
            prerelease = nil
        } else {
            let identifiers = sections[1].split(separator: ".", omittingEmptySubsequences: false)
            guard !identifiers.isEmpty, identifiers.allSatisfy({ !$0.isEmpty }) else { return nil }
            prerelease = identifiers.map { identifier in
                if identifier.allSatisfy(\.isNumber), let number = Int(identifier) {
                    .number(number)
                } else {
                    .text(identifier.lowercased())
                }
            }
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        for index in 0..<max(lhs.components.count, rhs.components.count) {
            let left = index < lhs.components.count ? lhs.components[index] : 0
            let right = index < rhs.components.count ? rhs.components[index] : 0
            if left != right { return left < right }
        }
        switch (lhs.prerelease, rhs.prerelease) {
        case (nil, nil):
            return false
        case (nil, .some):
            return false
        case (.some, nil):
            return true
        case let (.some(left), .some(right)):
            for index in 0..<max(left.count, right.count) {
                guard index < left.count else { return true }
                guard index < right.count else { return false }
                if left[index] != right[index] { return left[index] < right[index] }
            }
            return false
        }
    }
}
