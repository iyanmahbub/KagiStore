// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage

/// Broad storefront categories used by the compact Games browse filter.
public enum GameBrowseCategory: String, CaseIterable, Identifiable, Sendable {
    case all, emulators, indie, ports, arcade

    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }

    public func matches(_ package: AppPackage) -> Bool {
        guard self != .all else { return true }
        let words = Set("\(package.category ?? "") \(package.name) \(package.appDescription ?? "")"
            .localizedLowercase
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty })
        return switch self {
        case .all: true
        case .emulators: !words.isDisjoint(with: ["emulator", "emulators", "retro", "console"])
        case .indie: words.contains("indie")
        case .ports: !words.isDisjoint(with: ["port", "ports", "ported"])
        case .arcade: words.contains("arcade")
        }
    }
}
