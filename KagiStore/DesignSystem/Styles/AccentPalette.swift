//
//  AccentPalette.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI

/// The named accents the appearance screen offers.
///
/// A `ColorPicker` alone makes every install look like a different app: the
/// accent drives the active tab, the primary call to action, badges and
/// navigation, and a random hex breaks the contrast those surfaces assume.
/// These are the choices that were checked against both light and dark
/// surfaces, and they sit beside the picker rather than replacing it — anyone
/// who wants a specific colour can still have one.
enum AccentPalette: String, CaseIterable, Identifiable {
    case lagoon
    case emerald
    case sunsetCoral
    case midnightIndigo
    case rose
    case amber
    case violet
    case graphite

    var id: String { rawValue }

    /// `#RRGGBB`, the form `Color(hex:)` and the stored preference use.
    var hex: String {
        switch self {
        case .lagoon: "#4A5CF2"
        case .emerald: "#1FA97C"
        case .sunsetCoral: "#F2664A"
        case .midnightIndigo: "#5B4BD6"
        case .rose: "#E0518B"
        case .amber: "#C98A16"
        case .violet: "#8E5CE6"
        case .graphite: "#5C6470"
        }
    }

    var title: String {
        switch self {
        case .lagoon: "Lagoon"
        case .emerald: "Emerald"
        case .sunsetCoral: "Sunset Coral"
        case .midnightIndigo: "Midnight Indigo"
        case .rose: "Rose"
        case .amber: "Amber"
        case .violet: "Violet"
        case .graphite: "Graphite"
        }
    }

    var color: Color { Color(hex: hex) }

    /// The palette whose swatch is currently selected, when the stored accent is
    /// one of them. A custom colour matches nothing, which is what the "Custom"
    /// state shows.
    static func matching(hex: String?) -> AccentPalette? {
        guard let hex else { return nil }
        let normalized = hex.uppercased()
        return allCases.first { $0.hex.uppercased() == normalized }
    }
}
