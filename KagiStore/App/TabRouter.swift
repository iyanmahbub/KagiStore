// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Observation
import SwiftUI

/// Destinations available in the app's primary navigation and utility sheets.
public enum AppTab: String, CaseIterable, Identifiable, Hashable, Sendable {
    case home, discover, search, library, games, studio, certificates, files, downloads, updates, sources, settings

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .home: "Today"
        case .games: "Games"
        case .discover: "Apps"
        case .library: "Signer"
        case .search: "Search"
        case .studio: "Studio"
        case .certificates: "Certificates"
        case .files: "Files"
        case .downloads: "Downloads"
        case .updates: "Updates"
        case .sources: "Sources"
        case .settings: "Settings"
        }
    }

    public var symbol: String {
        switch self {
        case .home: "doc.text.image"
        case .discover: "square.stack.3d.up"
        case .search: "magnifyingglass"
        case .library: "signature"
        case .games: "rocket.fill"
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

/// Owns primary-tab order, visibility, pinning, and app-wide presentations.
@MainActor @Observable
public final class TabRouter {
    /// All feature destinations remain addressable; the storefront shell presents the first five tabs.
    public static let primaryTabs: [AppTab] = [
        .home, .games, .discover, .library, .search,
        .certificates, .files, .downloads, .sources, .studio, .updates, .settings
    ]
    /// Native storefront order shared by iOS 18+ and the legacy fallback.
    public static let defaultVisible: [AppTab] = [.home, .games, .discover, .library, .search]
    private static let navigationSchemaVersion = 4
    private static let defaultHiddenTabs = Set(primaryTabs.filter { !defaultVisible.contains($0) })

    public private(set) var tabOrder: [AppTab]
    public private(set) var hiddenTabs: Set<AppTab>
    public private(set) var pinnedTabs: Set<AppTab>

    public var selection: AppTab {
        didSet {
            guard Self.defaultVisible.contains(selection) else {
                selection = .home
                return
            }
            defaults.set(selection.rawValue, forKey: selectionStorageKey)
        }
    }

    public var searchPresented = false
    public var searchScope: SearchFeature.Scope = .all
    var searchQuery = ""
    var accountPresented = false
    var accountShowsCertificates = false
    var settingsPresented = false
    var studioPresented = false
    var downloadsPresented = false
    var updatesPresented = false
    var filesPresented = false
    var sourcesPresented = false
    var commandPalettePresented = false
    var libraryImportRequested = false
    var libraryDownloadCopiedLinkRequested = false
    var librarySignLatestIPARequested = false
    var pendingStoreInstallBundleIdentifier: String?
    var certificateBundleImportURL: URL?
    var sandboxImportURL: URL?

    /// Pinned destinations lead the ordered visible list; all other rows retain drag order.
    public var visibleTabs: [AppTab] {
        let visible = tabOrder.filter { !hiddenTabs.contains($0) }
        let pinned = visible.filter { pinnedTabs.contains($0) }
        let unpinned = visible.filter { !pinnedTabs.contains($0) }
        return pinned + unpinned
    }

    @ObservationIgnored private let defaults: UserDefaults
    private let selectionStorageKey = "selectedPrimaryTab"
    private let orderStorageKey = "primaryTabOrder"
    private let hiddenStorageKey = "hiddenPrimaryTabs"
    private let pinnedStorageKey = "pinnedPrimaryTabs"
    private let schemaVersionKey = "primaryNavigationSchemaVersion"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: ["defaultLaunchTab": AppTab.home.rawValue])
        let decodedOrder = Self.decodeTabs(
            defaults.string(forKey: "primaryTabOrder"),
            fallback: Self.primaryTabs
        )
        let storedSchemaVersion = defaults.integer(forKey: schemaVersionKey)
        var decodedHiddenTabs = Self.defaultHiddenTabs
        if defaults.string(forKey: hiddenStorageKey) != nil {
            decodedHiddenTabs = Self.decodeTabSet(defaults.string(forKey: hiddenStorageKey))
        }
        if storedSchemaVersion < Self.navigationSchemaVersion {
            decodedHiddenTabs.formUnion(Self.defaultHiddenTabs)
        }
        decodedHiddenTabs.subtract(Self.defaultVisible)
        let decodedPinnedTabs = Self.decodeTabSet(defaults.string(forKey: pinnedStorageKey))
        let visibleTabs = Self.primaryTabs.filter { !decodedHiddenTabs.contains($0) }
        let configuredDefault = defaults.string(forKey: "defaultLaunchTab")
            .flatMap { AppTab(rawValue: $0) }
            .flatMap { Self.defaultVisible.contains($0) ? $0 : nil }
        let storedSelection = defaults.string(forKey: "selectedPrimaryTab")
            .flatMap { AppTab(rawValue: $0) }
            .flatMap { Self.defaultVisible.contains($0) ? $0 : nil }
        let initialSelection: AppTab
        if let configuredDefault {
            initialSelection = visibleTabs.contains(configuredDefault)
                ? configuredDefault
                : (visibleTabs.contains(.home) ? .home : (visibleTabs.first ?? .home))
        } else if let storedSelection, visibleTabs.contains(storedSelection) {
            initialSelection = storedSelection
        } else {
            initialSelection = visibleTabs.first ?? .home
        }

        tabOrder = decodedOrder
        hiddenTabs = decodedHiddenTabs
        pinnedTabs = decodedPinnedTabs
        selection = initialSelection
        if defaults.string(forKey: "defaultLaunchTab") != initialSelection.rawValue {
            defaults.set(initialSelection.rawValue, forKey: "defaultLaunchTab")
        }
        if storedSchemaVersion < Self.navigationSchemaVersion {
            defaults.set(Self.navigationSchemaVersion, forKey: schemaVersionKey)
            persistTabSet(hiddenTabs, key: hiddenStorageKey)
        }
    }

    public func select(_ tab: AppTab) {
        switch tab {
        case .home, .games, .discover, .library, .search:
            selection = tab
        case .certificates:
            accountShowsCertificates = true
            accountPresented = true
        case .settings:
            settingsPresented = true
        case .studio:
            studioPresented = true
        case .downloads:
            downloadsPresented = true
        case .updates:
            updatesPresented = true
        case .files:
            filesPresented = true
        case .sources:
            sourcesPresented = true
        }
    }

    public func openSearch() {
        searchScope = Self.contextualSearchScope(for: selection)
        searchPresented = true
    }

    public func toggleSearch() {
        if searchPresented {
            dismissSearch()
        } else {
            openSearch()
        }
    }

    public func dismissSearch() {
        searchPresented = false
    }

    static func contextualSearchScope(for tab: AppTab) -> SearchFeature.Scope {
        switch tab {
        case .discover: .storeApps
        case .library: .library
        case .certificates: .identities
        case .studio: .tweaks
        case .updates: .news
        case .home, .games, .files, .downloads, .sources, .settings, .search: .all
        }
    }

    func requestSandboxImport(_ url: URL) {
        sandboxImportURL = url
    }

    /// Marks a catalog acquisition so the imported archive enters Sign & Install automatically.
    public func markStoreInstall(for bundleIdentifier: String) {
        pendingStoreInstallBundleIdentifier = Self.baseBundleIdentifier(bundleIdentifier)
    }

    /// Sends a store acquisition to Signer and starts its install-after-sign flow once imported.
    public func requestStoreInstall(for bundleIdentifier: String) {
        markStoreInstall(for: bundleIdentifier)
        if !visibleTabs.contains(.library) {
            setVisible(true, for: .library)
        }
        select(.library)
    }

    public func consumeStoreInstallRequest(for bundleIdentifier: String) -> Bool {
        guard let pendingStoreInstallBundleIdentifier,
              pendingStoreInstallBundleIdentifier == Self.baseBundleIdentifier(bundleIdentifier) else {
            return false
        }
        self.pendingStoreInstallBundleIdentifier = nil
        return true
    }

    public func cancelPendingStoreInstall() {
        pendingStoreInstallBundleIdentifier = nil
    }

    public func requestLibraryImport() {
        if !visibleTabs.contains(.library) {
            setVisible(true, for: .library)
        }
        libraryImportRequested = true
        select(.library)
    }

    public func consumeLibraryImportRequest() -> Bool {
        guard libraryImportRequested else { return false }
        libraryImportRequested = false
        return true
    }

    public func requestDownloadCopiedLink() {
        if !visibleTabs.contains(.library) { setVisible(true, for: .library) }
        libraryDownloadCopiedLinkRequested = true
        select(.library)
    }

    public func consumeDownloadCopiedLinkRequest() -> Bool {
        guard libraryDownloadCopiedLinkRequested else { return false }
        libraryDownloadCopiedLinkRequested = false
        return true
    }

    public func requestSignLatestIPA() {
        if !visibleTabs.contains(.library) { setVisible(true, for: .library) }
        librarySignLatestIPARequested = true
        select(.library)
    }

    public func consumeSignLatestIPARequest() -> Bool {
        guard librarySignLatestIPARequested else { return false }
        librarySignLatestIPARequested = false
        return true
    }

    func requestCertificateBundleImport(_ url: URL) {
        certificateBundleImportURL = url
        selectImportDestination(.certificates)
    }

    func selectImportDestination(_ tab: AppTab) {
        if !visibleTabs.contains(tab) { setVisible(true, for: tab) }
        select(tab)
    }

    func consumeCertificateBundleImport() -> URL? {
        defer { certificateBundleImportURL = nil }
        return certificateBundleImportURL
    }

    public func setVisible(_ isVisible: Bool, for tab: AppTab) {
        guard Self.primaryTabs.contains(tab), !Self.defaultVisible.contains(tab) else { return }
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

    public func setPinned(_ isPinned: Bool, for tab: AppTab) {
        guard Self.primaryTabs.contains(tab), !Self.defaultVisible.contains(tab) else { return }
        if isPinned {
            pinnedTabs.insert(tab)
        } else {
            pinnedTabs.remove(tab)
        }
        persistTabSet(pinnedTabs, key: pinnedStorageKey)
    }

    public func move(_ tab: AppTab, by offset: Int) {
        guard let index = tabOrder.firstIndex(of: tab) else { return }
        let destination = min(max(index + offset, 0), tabOrder.count - 1)
        guard destination != index else { return }
        var updated = tabOrder
        updated.remove(at: index)
        updated.insert(tab, at: destination)
        persistOrder(updated)
    }

    /// Applies SwiftUI List's drag-reorder offsets, including the Search destination.
    public func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        var updated = tabOrder
        updated.move(fromOffsets: source, toOffset: destination)
        guard updated != tabOrder else { return }
        persistOrder(updated)
    }

    public func resetNavigation() {
        tabOrder = Self.primaryTabs
        hiddenTabs = Self.defaultHiddenTabs
        pinnedTabs = []
        selection = .home
        defaults.set(tabOrder.map(\.rawValue).joined(separator: ","), forKey: orderStorageKey)
        persistTabSet(hiddenTabs, key: hiddenStorageKey)
        defaults.set("", forKey: pinnedStorageKey)
        defaults.set(AppTab.home.rawValue, forKey: "defaultLaunchTab")
    }

    private func persistOrder(_ tabs: [AppTab]) {
        tabOrder = tabs
        defaults.set(tabOrder.map(\.rawValue).joined(separator: ","), forKey: orderStorageKey)
    }

    private func persistTabSet(_ tabs: Set<AppTab>, key: String) {
        let orderedValues = Self.primaryTabs.filter { tabs.contains($0) }.map(\.rawValue)
        defaults.set(orderedValues.joined(separator: ","), forKey: key)
    }

    private static func baseBundleIdentifier(_ value: String) -> String {
        value.components(separatedBy: ".clone.").first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            ?? value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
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
