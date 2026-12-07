// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Observation

/// Available sections of the application shell.
enum AppTab: String, CaseIterable, Identifiable {
    case discover, library, tweaks, certificates, toolbox, settings
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .discover: "safari"
        case .library: "square.stack"
        case .tweaks: "slider.horizontal.3"
        case .certificates: "checkmark.seal"
        case .toolbox: "wrench.and.screwdriver"
        case .settings: "gearshape"
        }
    }
}

/// Persists the visible tabs while keeping Settings reachable.
@MainActor @Observable
final class TabRouter {
    var selection: AppTab = .discover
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
            visibleTabs = AppTab.allCases.filter { chosen.contains($0) || $0 == .settings }
        } else {
            visibleTabs = AppTab.allCases
        }
        selection = visibleTabs.first ?? .settings
    }

    func setVisible(_ tab: AppTab, _ visible: Bool) {
        guard tab != .settings else { return }
        let selected = Set(visibleTabs)
        visibleTabs = AppTab.allCases.filter { $0 == .settings || ($0 == tab ? visible : selected.contains($0)) }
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
