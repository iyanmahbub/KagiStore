// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Search domain entry point and result models.
public enum SearchFeature {
    /// The kind of local or repository-backed result.
    public enum ResultKind: String, Hashable, Sendable {
        case catalogApp, libraryApp, tweak, repository, news, certificate, account, setting
    }

    /// Categories presented as compact search scopes.
    public enum Scope: String, CaseIterable, Identifiable, Hashable, Sendable {
        case all, storeApps, library, tweaks, news, identities, settings

        public static let primaryCases: [Scope] = [.all, .storeApps, .library, .tweaks, .news, .identities, .settings]
        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .all: "All"
            case .storeApps: "Discover"
            case .library: "Library"
            case .tweaks: "Tweaks"
            case .news: "News"
            case .identities: "Identities"
            case .settings: "Settings"
            }
        }

        public var symbol: String {
            switch self {
            case .all: "square.grid.2x2"
            case .storeApps: "safari"
            case .library: "square.stack"
            case .tweaks: "slider.horizontal.3"
            case .news: "newspaper"
            case .identities: "checkmark.seal"
            case .settings: "gearshape"
            }
        }
    }

    /// A ranked row with enough context to navigate to its native destination.
    public struct Result: Identifiable, Hashable, Sendable {
        public let id: String
        public let kind: ResultKind
        public let title: String
        public let subtitle: String
        public let bundleIdentifier: String?
        public let version: String?
        public let context: String?
        public let sourceCount: Int
        public let isInLibrary: Bool
        public let developerName: String?
        public let iconURL: URL?
        public let updatedAt: Date?
        public let fileSizeBytes: Int64?
        public let isFreeAccountCompatible: Bool?
        public let isTweaked: Bool?
        public let score: Int

        public init(
            id: String,
            kind: ResultKind,
            title: String,
            subtitle: String,
            bundleIdentifier: String? = nil,
            version: String? = nil,
            context: String? = nil,
            sourceCount: Int = 0,
            isInLibrary: Bool = false,
            developerName: String? = nil,
            iconURL: URL? = nil,
            updatedAt: Date? = nil,
            fileSizeBytes: Int64? = nil,
            isFreeAccountCompatible: Bool? = nil,
            isTweaked: Bool? = nil,
            score: Int = 0
        ) {
            self.id = id
            self.kind = kind
            self.title = title
            self.subtitle = subtitle
            self.bundleIdentifier = bundleIdentifier
            self.version = version
            self.context = context
            self.sourceCount = sourceCount
            self.isInLibrary = isInLibrary
            self.developerName = developerName
            self.iconURL = iconURL
            self.updatedAt = updatedAt
            self.fileSizeBytes = fileSizeBytes
            self.isFreeAccountCompatible = isFreeAccountCompatible
            self.isTweaked = isTweaked
            self.score = score
        }

        var symbol: String {
            switch kind {
            case .catalogApp: "safari"
            case .libraryApp: "square.stack"
            case .tweak: "slider.horizontal.3"
            case .repository: "antenna.radiowaves.left.and.right"
            case .news: "newspaper"
            case .certificate: "checkmark.seal"
            case .account: "person.crop.circle.badge.checkmark"
            case .setting: "gearshape"
            }
        }
    }
}
