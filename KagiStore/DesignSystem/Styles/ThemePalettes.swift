//
//  ThemePalettes.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI

/// Palettes for surfaces that need their own colours: a fixed dark
/// console, the download overlay's presets, the Flare presentation,
/// and the accents that tell file roots and setup tiles apart.
///
/// These values used to sit inline in the views that drew them, which
/// is how duplicates drifted apart. Colour literals outside this file
/// and `Color+UserTint` are reviewed against this palette.
extension Theme {
    /// The log console keeps a fixed dark surface in both appearances,
    /// so its contrast is chosen once rather than inherited.
    enum Console {
        static let background = Color(white: 0.095)
        static let text = Color(red: 0.90, green: 0.91, blue: 0.96)
        static let dim = Color(red: 0.62, green: 0.65, blue: 0.72)
        static let meta = Color(red: 0.56, green: 0.60, blue: 0.72)
        static let success = Color(red: 0.34, green: 0.86, blue: 0.60)
        static let warning = Color(red: 1.00, green: 0.78, blue: 0.34)
        static let error = Color(red: 1.00, green: 0.45, blue: 0.47)
    }

    /// Log levels on a light surface — the Logs screen, which is not
    /// the console.
    enum LogLevel {
        // Each token clears WCAG AA (4.5:1) as text on a light
        // surface; checked by ThemeContrastTests.
        static let info = Color(red: 0.15, green: 0.44, blue: 0.90)
        static let success = Color(red: 0.04, green: 0.47, blue: 0.25)
        static let warning = Color(red: 0.59, green: 0.33, blue: 0.00)
        static let error = Color(red: 0.80, green: 0.15, blue: 0.20)
        static let detail = Color(red: 0.42, green: 0.45, blue: 0.52)
    }

    /// The download overlay's background presets and the card that
    /// floats above them.
    enum Overlay {
        static let greyish = Color(uiColor: UIColor(red: 0.15, green: 0.15, blue: 0.15, alpha: 1.0))
        static let darkGrey = Color(uiColor: UIColor(red: 0.08, green: 0.08, blue: 0.08, alpha: 1.0))
        /// AMOLED black: the pixels are off, not merely dark.
        static let amoled = Color(uiColor: UIColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 1.0))
        static let card = Color(uiColor: UIColor(red: 0.12, green: 0.12, blue: 0.12, alpha: 1.0))
    }

    /// The Flare presentation's own colours. `VisualTheme` decides
    /// *when* each applies; the values live here so both stay in one
    /// file with the rest of the palette.
    enum Flare {
        static let background = Color(red: 0.025, green: 0.022, blue: 0.045)
        static let card = Color(red: 0.065, green: 0.065, blue: 0.095)
        static let grid = Color(red: 0.42, green: 0.025, blue: 0.19)
        static let muted = Color(red: 0.49, green: 0.47, blue: 0.55)
        static let pink = Color(red: 1.0, green: 0.12, blue: 0.34)
        static let purple = Color(red: 0.62, green: 0.20, blue: 1.0)
        static let green = Color(red: 0.03, green: 0.76, blue: 0.50)
    }

    /// Accents that identify a file root or a setup tile. They are
    /// deliberately outside the tint: two roots side by side have to
    /// read as different places.
    enum Accent {
        // Each token clears WCAG AA graphics contrast (3:1) on a
        // light surface; checked by ThemeContrastTests.
        static let mint = Color(red: 0.13, green: 0.55, blue: 0.35)
        static let orange = Color(red: 0.80, green: 0.40, blue: 0.05)
        static let documents = Color(red: 0.0, green: 0.48, blue: 1.0)
        static let downloads = Color(red: 0.05, green: 0.48, blue: 0.78)
        static let archives = Color(red: 0.55, green: 0.36, blue: 0.96)
        static let certificates = Color(red: 0.15, green: 0.58, blue: 0.38)
        static let signed = Color(red: 0.75, green: 0.42, blue: 0.05)
        static let tweaks = Color(red: 0.96, green: 0.33, blue: 0.26)
    }

    /// Colours that distinguish log categories. They are `UIColor`
    /// because the log renderer is UIKit — attributed text, not a
    /// SwiftUI view.
    enum LogPhase {
        static let sign = UIColor(red: 0.40, green: 0.64, blue: 1.00, alpha: 1)
        static let analyze = UIColor(red: 1.00, green: 0.69, blue: 0.30, alpha: 1)
        static let inject = UIColor(red: 0.78, green: 0.58, blue: 1.00, alpha: 1)
        static let install = UIColor(red: 0.35, green: 0.80, blue: 0.76, alpha: 1)
        static let update = UIColor(red: 1.00, green: 0.55, blue: 0.72, alpha: 1)
        static let other = UIColor(red: 0.65, green: 0.65, blue: 0.70, alpha: 1)
    }

    /// The app store banner's gradient, and the shadow it casts.
    enum Banner {
        static let start = Color(red: 0.04, green: 0.36, blue: 0.95)
        static let middle = Color(red: 0.20, green: 0.52, blue: 1.0)
        static let end = Color(red: 0.45, green: 0.20, blue: 0.95)
    }

    /// Text over publisher artwork is always white; the bottom of the scrim
    /// remains dark enough for small labels, irrespective of the source image.
    enum Editorial {
        static let text = Color.white
        static let secondaryTextOpacity = 0.88
        static let scrimTextOpacity = 0.65
        static let secondaryText = Color.white.opacity(secondaryTextOpacity)
        static let artworkFallback = Color(white: 0.12)
        static var artworkScrim: LinearGradient {
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.12), location: 0),
                    .init(color: .black.opacity(scrimTextOpacity), location: 0.16),
                    .init(color: .black.opacity(0.82), location: 0.65),
                    .init(color: .black.opacity(0.92), location: 1),
                ], startPoint: .top, endPoint: .bottom)
        }
    }
}
