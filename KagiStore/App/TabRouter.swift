// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Observation

/// Available sections of the application shell, one per feature domain.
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

    /// Tabs shown on first launch; everything else stays opt-in via Settings.
    static let defaultVisible: [AppTab] = [
        .home, .discover, .library, .games, .studio, .certificates, .files, .settings
    ]
}

/// Persists the visible tabs while keeping Settings reachable.
@MainActor @Observable
final class TabRouter {
    var selection: AppTab = .home
    var visibleTabs: [AppTab] {
        didSet {
            defaults.set(visibleTabs.map(\.rawValue), forKey: storageKey)
            if !visibleTabs.contains(selection) { selection = .settings }
        }
    }
    private let defaults: UserDefaults
    private let storageKey = "visibleTabs"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let values = defaults.stringArray(forKey: storageKey) {
            let chosen = Set(values.compactMap(AppTab.init(rawValue:)))
            let ordered = AppTab.allCases.filter { chosen.contains($0) }
            visibleTabs = ordered.contains(.settings) ? ordered : ordered + [.settings]
        } else {
            visibleTabs = AppTab.defaultVisible
        }
        selection = visibleTabs.first ?? .settings
    }

    func setVisible(_ tab: AppTab, _ visible: Bool) {
        guard tab != .settings else { return }
        var selected = Set(visibleTabs)
        if visible { selected.insert(tab) } else { selected.remove(tab) }
        selected.insert(.settings)
        visibleTabs = AppTab.allCases.filter { selected.contains($0) }
    }

    func move(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        var reordered = visibleTabs
        let validOffsets = offsets.filter(reordered.indices.contains).sorted()
        let movedTabs = validOffsets.map { reordered[$0] }
        for index in validOffsets.reversed() {
            reordered.remove(at: index)
        }
        let adjustedDestination = destination - validOffsets.filter { $0 < destination }.count
        let insertionIndex = min(max(adjustedDestination, 0), reordered.count)
        reordered.insert(contentsOf: movedTabs, at: insertionIndex)
        visibleTabs = reordered
    }
}
