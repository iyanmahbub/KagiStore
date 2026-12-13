// Copyright (c) KagiStore. All rights reserved.

enum SourceSort: String, CaseIterable, Identifiable {
    case pinnedFirst
    case name
    case appCount
    case recentlyUpdated
    case offlineOrErrors
    case manualOrder

    var id: String { rawValue }
    var title: String {
        switch self {
        case .pinnedFirst: "Pinned First"
        case .name: "Name"
        case .appCount: "App Count"
        case .recentlyUpdated: "Recently Updated"
        case .offlineOrErrors: "Offline / Errors"
        case .manualOrder: "Custom Order"
        }
    }
}

enum SourceFilter: String, CaseIterable, Identifiable {
    case all
    case pinned
    case needsReview

    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: "All"
        case .pinned: "Pinned"
        case .needsReview: "Review"
        }
    }
}
