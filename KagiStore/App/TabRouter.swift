// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Observation

/// Destinations available in the app's primary navigation and utility sheets.
enum AppTab: String, CaseIterable, Identifiable, Hashable {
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

enum FloatingActionDestination: String, CaseIterable, Identifiable {
    case search
    case settings
    case studio

    var id: String { rawValue }

    var title: String {
        switch self {
        case .search: "Search"
        case .settings: "Settings"
        case .studio: "Studio"
        }
    }

    var symbol: String {
        switch self {
        case .search: "magnifyingglass"
        case .settings: "gearshape"
        case .studio: "slider.horizontal.3"
        }
    }
}

/// Owns primary-tab order, visibility, pinning, and app-wide presentations.
@MainActor @Observable
final class TabRouter {
    static let primaryTabs: [AppTab] = [.discover, .library, .home, .certificates, .search]
    static let defaultVisible = primaryTabs

    private(set) var tabOrder: [AppTab]
    private(set) var hiddenTabs: Set<AppTab>
    private(set) var pinnedTabs: Set<AppTab>

    var selection: AppTab {
        didSet {
            guard visibleTabs.contains(selection) else {
                selection = visibleTabs.first ?? .home
                return
            }
            defaults.set(selection.rawValue, forKey: selectionStorageKey)
        }
    }

    var searchPresented = false
    var searchQuery = ""
    var settingsPresented = false
    var studioPresented = false
    var downloadsPresented = false
    var commandPalettePresented = false
    var libraryImportRequested = false

    /// Pinned destinations lead the tab and sidebar lists; Search retains its native role position.
    var visibleTabs: [AppTab] {
        let visible = tabOrder.filter { !hiddenTabs.contains($0) }
        let pinned = visible.filter { pinnedTabs.contains($0) && $0 != .search }
        let unpinned = visible.filter { !pinnedTabs.contains($0) && $0 != .search }
        let search = visible.filter { $0 == .search }
        return pinned + unpinned + search
    }

    @ObservationIgnored private let defaults: UserDefaults
    private let selectionStorageKey = "selectedPrimaryTab"
    private let orderStorageKey = "primaryTabOrder"
    private let hiddenStorageKey = "hiddenPrimaryTabs"
    private let pinnedStorageKey = "pinnedPrimaryTabs"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: ["defaultLaunchTab": AppTab.home.rawValue])
        let decodedOrder = Self.decodeTabs(
            defaults.string(forKey: "primaryTabOrder"),
            fallback: Self.primaryTabs
        )
        var decodedHiddenTabs = Self.decodeTabSet(defaults.string(forKey: "hiddenPrimaryTabs"))
        if decodedHiddenTabs.count == Self.primaryTabs.count {
            decodedHiddenTabs.remove(.home)
        }
        let decodedPinnedTabs = Self.decodeTabSet(defaults.string(forKey: "pinnedPrimaryTabs"))
        let visibleTabs = Self.primaryTabs.filter { !decodedHiddenTabs.contains($0) }
        let configuredDefault = defaults.string(forKey: "defaultLaunchTab").flatMap(AppTab.init(rawValue:))
        let storedSelection = defaults.string(forKey: "selectedPrimaryTab").flatMap(AppTab.init(rawValue:))
        let initialSelection: AppTab
        if let configuredDefault, visibleTabs.contains(configuredDefault) {
            initialSelection = configuredDefault
        } else if let storedSelection, visibleTabs.contains(storedSelection) {
            initialSelection = storedSelection
        } else {
            initialSelection = visibleTabs.first ?? .home
        }

        tabOrder = decodedOrder
        hiddenTabs = decodedHiddenTabs
        pinnedTabs = decodedPinnedTabs
        selection = initialSelection
    }

    func select(_ tab: AppTab) {
        guard visibleTabs.contains(tab) else { return }
        selection = tab
    }

    func openSearch() {
        if visibleTabs.contains(.search) {
            select(.search)
        } else {
            searchPresented = true
        }
    }

    func requestLibraryImport() {
        if !visibleTabs.contains(.library) {
            setVisible(true, for: .library)
        }
        libraryImportRequested = true
        select(.library)
    }

    func consumeLibraryImportRequest() -> Bool {
        guard libraryImportRequested else { return false }
        libraryImportRequested = false
        return true
    }

    func setVisible(_ isVisible: Bool, for tab: AppTab) {
        guard Self.primaryTabs.contains(tab) else { return }
        if isVisible {
            hiddenTabs.remove(tab)
        } else {
            guard visibleTabs.count > 1 else { return }
            hiddenTabs.insert(tab)
            if selection == tab {
                selection = visibleTabs.first ?? .home
            }
        }
        persistTabSet(hiddenTabs, key: hiddenStorageKey)
        if defaults.string(forKey: "defaultLaunchTab") == tab.rawValue, !isVisible {
            defaults.set((visibleTabs.first ?? .home).rawValue, forKey: "defaultLaunchTab")
        }
    }

    func setPinned(_ isPinned: Bool, for tab: AppTab) {
        guard Self.primaryTabs.contains(tab), tab != .search else { return }
        if isPinned {
            pinnedTabs.insert(tab)
        } else {
            pinnedTabs.remove(tab)
        }
        persistTabSet(pinnedTabs, key: pinnedStorageKey)
    }

    func move(_ tab: AppTab, by offset: Int) {
        guard tab != .search,
              let index = tabOrder.firstIndex(of: tab) else { return }
        let destination = min(max(index + offset, 0), tabOrder.count - 2)
        guard destination != index else { return }
        tabOrder.remove(at: index)
        tabOrder.insert(tab, at: destination)
        defaults.set(tabOrder.map(\.rawValue).joined(separator: ","), forKey: orderStorageKey)
    }

    func resetNavigation() {
        tabOrder = Self.primaryTabs
        hiddenTabs = []
        pinnedTabs = []
        selection = .home
        defaults.set(tabOrder.map(\.rawValue).joined(separator: ","), forKey: orderStorageKey)
        defaults.set("", forKey: hiddenStorageKey)
        defaults.set("", forKey: pinnedStorageKey)
        defaults.set(AppTab.home.rawValue, forKey: "defaultLaunchTab")
    }

    private func persistTabSet(_ tabs: Set<AppTab>, key: String) {
        let orderedValues = Self.primaryTabs.filter { tabs.contains($0) }.map(\.rawValue)
        defaults.set(orderedValues.joined(separator: ","), forKey: key)
    }

    private static func decodeTabs(_ value: String?, fallback: [AppTab]) -> [AppTab] {
        guard let value else { return fallback }
        let decoded = value.split(separator: ",").compactMap { AppTab(rawValue: String($0)) }
        let uniqueDecoded = decoded.reduce(into: [AppTab]()) { result, tab in
            if Self.primaryTabs.contains(tab), !result.contains(tab) {
                result.append(tab)
            }
        }
        return uniqueDecoded + Self.primaryTabs.filter { !uniqueDecoded.contains($0) }
    }

    private static func decodeTabSet(_ value: String?) -> Set<AppTab> {
        Set(value?.split(separator: ",").compactMap { AppTab(rawValue: String($0)) } ?? [])
            .intersection(Set(primaryTabs))
    }
}
