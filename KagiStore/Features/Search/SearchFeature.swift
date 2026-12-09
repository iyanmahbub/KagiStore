// Copyright (c) KagiStore. All rights reserved.

/// Search domain entry point and result models.
public enum SearchFeature {
    /// The kind of local or repository-backed result.
    public enum ResultKind: String, Hashable {
        case catalogApp, libraryApp, tweak, repository, certificate, account, setting
    }

    /// Search categories presented as compact filter chips.
    public enum Scope: String, CaseIterable, Identifiable, Hashable {
        case all, repositories, library, tweaks, identities, settings

        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .all: "All"
            case .repositories: "Sources"
            case .library: "Library"
            case .tweaks: "Tweaks"
            case .identities: "Identities"
            case .settings: "Settings"
            }
        }
        public var symbol: String {
            switch self {
            case .all: "square.grid.2x2"
            case .repositories: "safari"
            case .library: "square.stack"
            case .tweaks: "slider.horizontal.3"
            case .identities: "checkmark.seal"
            case .settings: "gearshape"
            }
        }
    }

    /// A ranked row with enough context to navigate to its local destination.
    public struct Result: Identifiable, Hashable {
        public let id: String
        public let kind: ResultKind
        public let title: String
        public let subtitle: String
        public let bundleIdentifier: String?
        public let version: String?
        public let context: String?

        public init(
            id: String,
            kind: ResultKind,
            title: String,
            subtitle: String,
            bundleIdentifier: String? = nil,
            version: String? = nil,
            context: String? = nil
        ) {
            self.id = id
            self.kind = kind
            self.title = title
            self.subtitle = subtitle
            self.bundleIdentifier = bundleIdentifier
            self.version = version
            self.context = context
        }

        var symbol: String {
            switch kind {
            case .catalogApp: "safari"
            case .libraryApp: "square.stack"
            case .tweak: "slider.horizontal.3"
            case .repository: "antenna.radiowaves.left.and.right"
            case .certificate: "checkmark.seal"
            case .account: "person.crop.circle.badge.checkmark"
            case .setting: "gearshape"
            }
        }
    }
}
