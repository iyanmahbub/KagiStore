// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Stable identifiers for reorderable Home dashboard modules.
public enum HomeDashboardModule: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case certificateHealth
    case expiringSoon
    case pinnedApps
    case pendingUpdates
    case toolbox
    case storage
    case activityTimeline

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .certificateHealth: "Certificate Health"
        case .expiringSoon: "Expiring Soon"
        case .pinnedApps: "Pinned Apps"
        case .pendingUpdates: "Pending Updates"
        case .toolbox: "Toolbox"
        case .storage: "Storage"
        case .activityTimeline: "Activity Timeline"
        }
    }

    public var symbol: String {
        switch self {
        case .certificateHealth: "checkmark.seal"
        case .expiringSoon: "clock.badge.exclamationmark"
        case .pinnedApps: "pin"
        case .pendingUpdates: "arrow.down.circle"
        case .toolbox: "square.grid.2x2"
        case .storage: "internaldrive"
        case .activityTimeline: "clock.arrow.circlepath"
        }
    }
}

/// A normalized, persistable order and visibility selection for Home modules.
public struct HomeDashboardLayout: Codable, Equatable, Sendable {
    public private(set) var order: [HomeDashboardModule]
    public private(set) var hidden: Set<HomeDashboardModule>

    public static let `default` = HomeDashboardLayout(
        order: HomeDashboardModule.allCases,
        hidden: []
    )

    public init(order: [HomeDashboardModule], hidden: Set<HomeDashboardModule>) {
        var seen = Set<HomeDashboardModule>()
        let uniqueOrder = order.filter { seen.insert($0).inserted }
        let normalizedOrder = uniqueOrder + HomeDashboardModule.allCases.filter { seen.insert($0).inserted }
        var normalizedHidden = hidden
        if normalizedHidden.count == HomeDashboardModule.allCases.count,
           let first = normalizedOrder.first {
            normalizedHidden.remove(first)
        }
        self.order = normalizedOrder
        self.hidden = normalizedHidden
    }

    public var visibleModules: [HomeDashboardModule] {
        order.filter { !hidden.contains($0) }
    }

    public mutating func setVisible(_ isVisible: Bool, for module: HomeDashboardModule) {
        if isVisible {
            hidden.remove(module)
        } else if visibleModules.count > 1 {
            hidden.insert(module)
        }
    }

    public mutating func move(from sourceIndex: Int, to destinationIndex: Int) {
        guard order.indices.contains(sourceIndex), order.indices.contains(destinationIndex),
              sourceIndex != destinationIndex else { return }
        let module = order.remove(at: sourceIndex)
        order.insert(module, at: destinationIndex)
    }

    public mutating func move(from offsets: IndexSet, toOffset destination: Int) {
        let sortedOffsets = offsets.sorted()
        let moving = sortedOffsets.compactMap { order.indices.contains($0) ? order[$0] : nil }
        for offset in sortedOffsets.reversed() where order.indices.contains(offset) {
            order.remove(at: offset)
        }
        let earlierMoves = offsets.filter { $0 < destination }.count
        let insertionIndex = min(max(0, destination - earlierMoves), order.count)
        order.insert(contentsOf: moving, at: insertionIndex)
    }

    public static func decode(_ data: Data?) -> HomeDashboardLayout {
        guard let data, let layout = try? JSONDecoder().decode(HomeDashboardLayout.self, from: data) else {
            return .default
        }
        return HomeDashboardLayout(order: layout.order, hidden: layout.hidden)
    }

    public func encoded() -> Data? { try? JSONEncoder().encode(self) }
}

/// Storage locations displayed by the Home storage card.
public enum HomeStorageCategory: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case signedArchives
    case downloadedArchives
    case sandboxContainers
    case temporaryCaches

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .signedArchives: "Signed IPAs"
        case .downloadedArchives: "Downloaded Archives"
        case .sandboxContainers: "Sandbox Containers"
        case .temporaryCaches: "Temp & Superseded Caches"
        }
    }
}

/// One measured storage category, safe to pass between tasks.
public struct HomeStorageItem: Equatable, Sendable, Identifiable {
    public let category: HomeStorageCategory
    public let bytes: Int64
    public var id: String { category.id }

    public init(category: HomeStorageCategory, bytes: Int64) {
        self.category = category
        self.bytes = max(0, bytes)
    }
}

/// Disk usage summary built from app-owned folders, excluding symbolic links.
public struct HomeStorageBreakdown: Equatable, Sendable {
    public let items: [HomeStorageItem]

    public init(items: [HomeStorageItem]) {
        let values = Dictionary(items.map { ($0.category, $0.bytes) }, uniquingKeysWith: { _, last in last })
        self.items = HomeStorageCategory.allCases.map {
            HomeStorageItem(category: $0, bytes: values[$0] ?? 0)
        }
    }

    public var totalBytes: Int64 { items.reduce(0) { $0 + $1.bytes } }

    public func bytes(for category: HomeStorageCategory) -> Int64 {
        items.first(where: { $0.category == category })?.bytes ?? 0
    }

    public static func measure(
        directories: [HomeStorageCategory: URL],
        fileManager: FileManager = .default
    ) -> HomeStorageBreakdown {
        let items = HomeStorageCategory.allCases.map { category in
            HomeStorageItem(
                category: category,
                bytes: directories[category].map { directorySize($0, fileManager: fileManager) } ?? 0
            )
        }
        return HomeStorageBreakdown(items: items)
    }

    private static func directorySize(_ root: URL, fileManager: FileManager) -> Int64 {
        guard let values = try? root.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey]) else {
            return 0
        }
        if values.isRegularFile == true {
            return fileSize(root, fileManager: fileManager)
        }
        guard values.isDirectory == true,
              let enumerator = fileManager.enumerator(
                at: root,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
              ) else { return 0 }
        var total: Int64 = 0
        while let url = enumerator.nextObject() as? URL {
            guard let item = try? url.resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
            ), item.isRegularFile == true, item.isSymbolicLink != true else { continue }
            total += Int64(item.fileSize ?? 0)
        }
        return total
    }

    private static func fileSize(_ url: URL, fileManager: FileManager) -> Int64 {
        guard let values = try? fileManager.attributesOfItem(atPath: url.path),
              let size = values[.size] as? NSNumber else { return 0 }
        return size.int64Value
    }
}
