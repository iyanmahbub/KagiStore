// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Lightweight storefront categories inferred from package names until feeds publish genres.
enum DiscoverCategory: String, CaseIterable, Identifiable {
    case all
    case updates
    case productivity
    case utilities
    case entertainment
    case games

    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: "All Apps"
        case .updates: "Updates"
        case .productivity: "Productivity"
        case .utilities: "Utilities"
        case .entertainment: "Entertainment"
        case .games: "Games"
        }
    }

    private var keywords: [String] {
        switch self {
        case .all, .updates: []
        case .productivity: ["task", "todo", "calendar", "notes", "mail", "office", "write", "planner"]
        case .utilities: ["file", "tool", "utility", "browser", "keyboard", "settings", "system"]
        case .entertainment: ["music", "video", "stream", "photo", "media", "movie", "podcast"]
        case .games: ["game", "arcade", "play", "quest", "puzzle"]
        }
    }

    func matches(name: String, bundleIdentifier: String) -> Bool {
        guard self != .all, self != .updates else { return true }
        let searchableText = "\(name) \(bundleIdentifier)".localizedLowercase
        return keywords.contains { searchableText.contains($0) }
    }
}
