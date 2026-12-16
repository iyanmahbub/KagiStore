// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Lightweight storefront categories inferred from package names until feeds publish genres.
enum DiscoverCategory: String, CaseIterable, Identifiable, Sendable {
    case all
    case games
    case apps
    case tweaked
    case emulators
    case updates

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "All"
        case .games: "Games"
        case .apps: "Apps"
        case .tweaked: "Tweaked"
        case .emulators: "Emulators"
        case .updates: "Updates"
        }
    }

    private var keywords: [String] {
        switch self {
        case .all, .apps, .updates: []
        case .games: ["game", "arcade", "play", "quest", "puzzle"]
        case .tweaked: ["tweak", "patched", "modified", "plus", "premium"]
        case .emulators: ["emulator", "emu", "retro", "console", "rom"]
        }
    }

    func matches(name: String, bundleIdentifier: String, declaredCategory: String? = nil) -> Bool {
        guard self != .all, self != .apps, self != .updates else { return true }
        let searchableText = "\(declaredCategory ?? "") \(name) \(bundleIdentifier)".localizedLowercase
        return keywords.contains { searchableText.contains($0) }
    }
}
