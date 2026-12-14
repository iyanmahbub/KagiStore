// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Structural presentation tokens mapped from KagiStore's six persisted accent themes.
public struct ThemeVisualProfile: Sendable, Equatable, Codable {
    public enum Theme: String, CaseIterable, Identifiable, Codable, Sendable {
        case storeBlue
        case skyMint
        case berrySunset
        case obsidianFrost
        case zeus
        case midnight

        public var id: String { rawValue }

        public var visualProfile: ThemeVisualProfile {
            switch self {
            case .storeBlue:
                ThemeVisualProfile(surfaceStyle: .liquidGlass, cardCornerRadius: 24, tileCornerRadius: 19,
                                   subtleEdgeOpacity: 0.17, shadowRadius: 15, rowDensity: .comfortable,
                                   headingDesign: .default, toolTileArtStyle: .glassGlyph)
            case .skyMint:
                ThemeVisualProfile(surfaceStyle: .liquidGlass, cardCornerRadius: 22, tileCornerRadius: 18,
                                   subtleEdgeOpacity: 0.14, shadowRadius: 12, rowDensity: .comfortable,
                                   headingDesign: .rounded, toolTileArtStyle: .glassGlyph)
            case .berrySunset:
                ThemeVisualProfile(surfaceStyle: .editorialSoft, cardCornerRadius: 26, tileCornerRadius: 20,
                                   subtleEdgeOpacity: 0.12, shadowRadius: 10, rowDensity: .comfortable,
                                   headingDesign: .rounded, toolTileArtStyle: .patternedBadge)
            case .zeus:
                ThemeVisualProfile(surfaceStyle: .editorialSoft, cardCornerRadius: 21, tileCornerRadius: 16,
                                   subtleEdgeOpacity: 0.16, shadowRadius: 13, rowDensity: .compact,
                                   headingDesign: .default, toolTileArtStyle: .patternedBadge)
            case .obsidianFrost:
                ThemeVisualProfile(surfaceStyle: .tactileMinimal, cardCornerRadius: 18, tileCornerRadius: 14,
                                   subtleEdgeOpacity: 0.20, shadowRadius: 8, rowDensity: .compact,
                                   headingDesign: .default, toolTileArtStyle: .classicBevel)
            case .midnight:
                ThemeVisualProfile(surfaceStyle: .tactileMinimal, cardCornerRadius: 20, tileCornerRadius: 15,
                                   subtleEdgeOpacity: 0.18, shadowRadius: 9, rowDensity: .comfortable,
                                   headingDesign: .rounded, toolTileArtStyle: .classicBevel)
            }
        }
    }

    public enum SurfaceStyle: String, Codable, Sendable {
        case liquidGlass
        case editorialSoft
        case tactileMinimal
    }

    public enum RowDensity: String, Codable, Sendable {
        case comfortable
        case compact
    }

    public enum HeadingDesign: String, Codable, Sendable {
        case `default`
        case rounded
    }

    public enum ToolTileArtStyle: String, CaseIterable, Identifiable, Codable, Sendable {
        case glassGlyph
        case patternedBadge
        case classicBevel

        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .glassGlyph: "Glass glyph"
            case .patternedBadge: "Patterned badge"
            case .classicBevel: "Classic bevel"
            }
        }
    }

    public enum PreferredImportAction: String, CaseIterable, Identifiable, Codable, Sendable {
        case browseFiles
        case downloadFromURL
        case wifiTransfer

        public static let storageKey = "preferredImportAction"

        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .browseFiles: "Files"
            case .downloadFromURL: "URL"
            case .wifiTransfer: "Wi-Fi / WebDAV"
            }
        }

        public static func stored(in defaults: UserDefaults = .standard) -> Self {
            guard let rawValue = defaults.string(forKey: storageKey) else { return .browseFiles }
            return Self(rawValue: rawValue) ?? .browseFiles
        }

        public func persist(in defaults: UserDefaults = .standard) {
            defaults.set(rawValue, forKey: Self.storageKey)
        }
    }

    public let surfaceStyle: SurfaceStyle
    public let cardCornerRadius: Double
    public let tileCornerRadius: Double
    public let subtleEdgeOpacity: Double
    public let shadowRadius: Double
    public let rowDensity: RowDensity
    public let headingDesign: HeadingDesign
    public let toolTileArtStyle: ToolTileArtStyle

    private init(surfaceStyle: SurfaceStyle, cardCornerRadius: Double, tileCornerRadius: Double,
                 subtleEdgeOpacity: Double, shadowRadius: Double, rowDensity: RowDensity,
                 headingDesign: HeadingDesign, toolTileArtStyle: ToolTileArtStyle) {
        self.surfaceStyle = surfaceStyle
        self.cardCornerRadius = cardCornerRadius
        self.tileCornerRadius = tileCornerRadius
        self.subtleEdgeOpacity = subtleEdgeOpacity
        self.shadowRadius = shadowRadius
        self.rowDensity = rowDensity
        self.headingDesign = headingDesign
        self.toolTileArtStyle = toolTileArtStyle
    }

    public static func resolvedPrimarySurfaceHex(pureBlack: Bool, darkMode: Bool) -> String? {
        pureBlack && darkMode ? "#000000" : nil
    }
}
