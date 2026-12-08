// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Observation

/// Available destinations in the application, including tools opened from Settings.
enum AppTab: String, CaseIterable, Identifiable {
    case home, discover, search, library, games, studio, certificates, files, downloads, updates, sources, settings

    var id: String { rawValue }
    var title: String { rawValue.capitalized }

    var symbol: String {
        switch self {
        case .home: "house"
        case .discover: "safari"
        case .search: "magnifyingglass"
        case .library: "square.stack"
        case .games: "gamecontroller"
        case .studio: "slider.horizontal.3"
        case .certificates: "checkmark.seal"
        case .files: "folder"
        case .downloads: "arrow.down.circle"
        case .updates: "arrow.triangle.2.circlepath"
        case .sources: "antenna.radiowaves.left.and.right"
        case .settings: "gearshape"
        }
    }
}

/// Routes the four primary tabs and app-wide presentations.
@MainActor @Observable
final class TabRouter {
    static let primaryTabs: [AppTab] = [.discover, .library, .home, .certificates]
    static let defaultVisible = primaryTabs

    var selection: AppTab {
        didSet {
            guard Self.primaryTabs.contains(selection) else {
                selection = oldValue
                return
            }
            defaults.set(selection.rawValue, forKey: selectionStorageKey)
        }
    }

    var searchPresented = false
    var searchQuery = ""
    var settingsPresented = false
    var downloadsPresented = false

    var visibleTabs: [AppTab] { Self.primaryTabs }

    @ObservationIgnored private let defaults: UserDefaults
    private let selectionStorageKey = "selectedPrimaryTab"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let configuredDefault = defaults.string(forKey: "defaultLaunchTab")
            .flatMap(AppTab.init(rawValue:))
            .flatMap { Self.primaryTabs.contains($0) ? $0 : nil }
        let stored = defaults.string(forKey: selectionStorageKey)
            .flatMap(AppTab.init(rawValue:))
            .flatMap { Self.primaryTabs.contains($0) ? $0 : nil }
        selection = configuredDefault ?? stored ?? .home
    }

    func select(_ tab: AppTab) {
        guard Self.primaryTabs.contains(tab) else { return }
        selection = tab
    }
}
