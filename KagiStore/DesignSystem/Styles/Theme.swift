//
//  Theme.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import SwiftUI
import UIKit
import KagiStoreKit

/// The single theme authority: surfaces, accents, metrics, gradients,
/// and the formatting helpers every screen shares.
///
/// Visual presets, palettes, and the type scale live in the sibling
/// files of this folder; persistence lives in AppearanceStore. These
/// tokens define the presentation language used throughout KagiStore.
enum Theme {
    // MARK: - Surfaces (per visual theme)

    static var background: Color {
        background(for: AppearanceStore.snapshot().visualTheme)
    }

    static func background(for theme: VisualTheme) -> Color {
        switch theme {
        case .midnightViolet: return Color(red: 0.045, green: 0.041, blue: 0.065)
        case .graphite: return Color(red: 0.065, green: 0.069, blue: 0.078)
        case .paper: return Color(red: 0.965, green: 0.953, blue: 0.925)
        case .oled: return .black
        case .flare: return Color(red: 0.035, green: 0.045, blue: 0.10)
        case .luna: return Color(red: 0.055, green: 0.065, blue: 0.14)
        case .system: return Color(uiColor: .systemGroupedBackground)
        }
    }

    static var card: Color {
        card(for: AppearanceStore.snapshot().visualTheme)
    }

    static func card(for theme: VisualTheme) -> Color {
        switch theme {
        case .midnightViolet: return Color(red: 0.090, green: 0.082, blue: 0.116)
        case .graphite: return Color(red: 0.112, green: 0.118, blue: 0.133)
        case .paper: return Color(red: 0.998, green: 0.992, blue: 0.973)
        case .oled: return Color(white: 0.065)
        case .flare: return Color(red: 0.075, green: 0.09, blue: 0.17)
        case .luna: return Color(red: 0.105, green: 0.115, blue: 0.22)
        case .system: return Color(uiColor: .secondarySystemGroupedBackground)
        }
    }

    static var cardElevated: Color {
        let theme = AppearanceStore.snapshot().visualTheme
        if !theme.isLegacyPresentation && theme != .system { return card }
        switch theme {
        case .flare: return Color(red: 0.105, green: 0.125, blue: 0.23)
        case .luna: return Color(red: 0.14, green: 0.145, blue: 0.28)
        default: return Color(uiColor: .secondarySystemGroupedBackground)
        }
    }

    static var separator: Color {
        switch AppearanceStore.snapshot().visualTheme {
        case .flare:
            return Color(red: 0.30, green: 0.35, blue: 0.62).opacity(0.34)
        case .luna:
            return Color.white.opacity(0.12)
        default:
            return Color(uiColor: .separator).opacity(0.55)
        }
    }

    static var quaternary: Color {
        switch AppearanceStore.snapshot().visualTheme {
        case .flare: return Color(red: 0.15, green: 0.18, blue: 0.32)
        case .luna: return Color(red: 0.19, green: 0.19, blue: 0.34)
        default: return Color(uiColor: .quaternarySystemFill)
        }
    }

    /// Card surface that adapts to the current theme.
    static var cardBackground: Color { card }

    /// Grouped screen backdrop color that adapts to the current theme.
    static var groupedBackground: Color { background }

    // MARK: - Text

    static var primary: Color { .primary }
    static var secondary: Color { .secondary }
    static var tertiary: Color { Color(uiColor: .tertiaryLabel) }

    // MARK: - Tint and accents

    /// Shared accent for navigation, buttons, and highlights. Flare
    /// carries its own website-inspired accent; every other theme
    /// resolves to the user tint (theme default until customized).
    static var tint: Color {
        AppearanceStore.snapshot().isFlare ? websiteAccent : Color.userTint
    }

    /// Darker sibling for gradients, pressed states, and secondary fills.
    static var tintDeep: Color {
        AppearanceStore.snapshot().isFlare
            ? Color(red: 0.31, green: 0.25, blue: 0.76)
            : Color.userTintDeep
    }

    /// Translucent tint for fills.
    static var tintSoft: Color { tint.opacity(0.12) }

    /// Brand accent — resolves to the active theme's accent until the
    /// user picks a custom tint. Reads on light and dark surfaces.
    static var accent: Color { tint }

    /// Lighter sibling of the accent, used for status pills and
    /// secondary highlights.
    static var accentSoft: Color { Color.userTintSoft }

    /// Status colors used across library rows and cards. Their explicit light
    /// and dark variants remain legible when used as text as well as icons.
    static var success: Color {
        dynamicStatusColor(light: Status.success(for: .light), dark: Status.success(for: .dark))
    }

    static var warning: Color {
        dynamicStatusColor(light: Status.warning(for: .light), dark: Status.warning(for: .dark))
    }

    static var danger: Color {
        dynamicStatusColor(light: Status.danger(for: .light), dark: Status.danger(for: .dark))
    }

    enum Status {
        static func success(for scheme: ColorScheme) -> Color {
            scheme == .dark
                ? Color(red: 0.31, green: 0.88, blue: 0.54)
                : Color(red: 0.08, green: 0.43, blue: 0.23)
        }

        static func warning(for scheme: ColorScheme) -> Color {
            scheme == .dark
                ? Color(red: 1.00, green: 0.78, blue: 0.28)
                : Color(red: 0.52, green: 0.31, blue: 0.00)
        }

        static func danger(for scheme: ColorScheme) -> Color {
            scheme == .dark
                ? Color(red: 1.00, green: 0.45, blue: 0.44)
                : Color(red: 0.70, green: 0.12, blue: 0.13)
        }
    }

    private static func dynamicStatusColor(light: Color, dark: Color) -> Color {
        Color(
            uiColor: UIColor { traits in
                UIColor(traits.userInterfaceStyle == .dark ? dark : light)
            })
    }

    // MARK: - Website-inspired palette (Flare)

    /// Original native tokens for the Flare presentation.
    static var websiteAccent: Color { Color(red: 0.47, green: 0.39, blue: 1.0) }
    static var websiteAccentSecondary: Color { Color(red: 0.17, green: 0.78, blue: 0.95) }
    static var websiteGlow: Color { websiteAccent.opacity(0.25) }

    // MARK: - Metrics

    enum Radius {
        static let large: CGFloat = 12
        static let card: CGFloat = 18
        static let compactCard: CGFloat = 14
        static let control: CGFloat = 10
        static let featured: CGFloat = 16
        static let cardWide: CGFloat = 22
        static let rail: CGFloat = 20
        static let hero: CGFloat = 30
        static let editorial: CGFloat = 24
        static let mark: CGFloat = 14
        static let medium: CGFloat = 12
        static let pill: CGFloat = 999
    }

    enum Spacing {
        static let xSmall: CGFloat = 4
        static let small: CGFloat = 8
        static let medium: CGFloat = 12
        static let compactCard: CGFloat = 12
        static let control: CGFloat = 10
        static let controlGap: CGFloat = 12
        static let storeRow: CGFloat = 10
        static let cardPadding: CGFloat = 16
        static let section: CGFloat = 24
        static let large: CGFloat = 32
    }

    /// Minimum interactive dimensions and layout limits shared by native
    /// controls. Keep these separate from visual padding: hit targets should
    /// remain usable even when a control's glyph or surface is compact.
    enum Control {
        static let minimumHitTarget: CGFloat = 44
        static let compactHitTarget: CGFloat = 36
        static let iconPointSize: CGFloat = 20
    }

    /// Shared scroll thresholds prevent headers and navigation chrome from
    /// developing subtly different motion rules between root tabs.
    enum Motion {
        static let headerCondenseDistance: CGFloat = 28
        static let tabRailSplitThreshold: CGFloat = 56
        static let tabRailSplitDeadBand: CGFloat = 16
    }

    enum Layout {
        static let regularContentMaximumWidth: CGFloat = 900
        static let sheetMaximumWidth: CGFloat = 560
        static let horizontalScreenInset: CGFloat = 16
    }

    // MARK: - Shadows

    static func cardShadow(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.black.opacity(0.20) : Color.black.opacity(0.06)
    }

    // MARK: - Gradients

    static var appStoreGradient: LinearGradient {
        LinearGradient(
            colors: [
                Color(red: 0.05, green: 0.38, blue: 0.96),
                Color(red: 0.32, green: 0.60, blue: 1.0),
            ],
            startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    static var filesGradient: LinearGradient {
        LinearGradient(
            colors: [Color.userTint.opacity(0.22), Color.userTintDeep.opacity(0.18)],
            startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// Shared accent treatment for cards, headers, and touch feedback.
    /// Intentionally translucent so it stays legible in both appearances.
    static var flareGradient: LinearGradient {
        LinearGradient(
            colors: [tint.opacity(0.28), tintDeep.opacity(0.08)],
            startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    static var flareShadow: Color { tint.opacity(0.20) }

    // MARK: - Legacy backdrop

    /// Background gradient behind grouped content (pre-theme brand
    /// backdrop, kept for the one screen that layers it manually).
    static var backdrop: some View {
        let activeTheme = AppearanceStore.snapshot().visualTheme
        return LinearGradient(
            colors: [background(for: activeTheme), tint.opacity(0.06)],
            startPoint: .top,
            endPoint: .bottom
        )
        .ignoresSafeArea()
    }

    // MARK: - Formatting helpers

    /// Formats byte counts the way the rest of the system does.
    static func byteCount(_ bytes: Int64?) -> String {
        guard let bytes, bytes > 0 else { return "—" }
        return ByteCountFormatter.string(
            fromByteCount: bytes,
            countStyle: .file)
    }

    /// Formats a date for list rows: time today, date otherwise.
    static func shortDate(_ date: Date?) -> String {
        guard let date else { return "—" }
        let formatter = DateFormatter()
        if Calendar.current.isDateInToday(date) {
            formatter.dateFormat = "HH:mm"
        } else {
            formatter.dateStyle = .medium
            formatter.timeStyle = .none
        }
        return formatter.string(from: date)
    }

    /// "in 3 days", "expired", or "today" for expiry labels.
    static func relativeExpiry(_ date: Date?) -> String {
        guard let date else { return "no profile" }
        let days = ExpiryCalculator.daysRemaining(until: date)
        if date <= Date() { return "expired" }
        if days == 0 { return "expires today" }
        if days == 1 { return "expires tomorrow" }
        return "expires in \(days) days"
    }
}

extension View {
    /// Standard grouped screen container with the brand backdrop.
    func screenBackground() -> some View {
        background(Theme.backdrop)
    }

    /// Standard card styling for rows and panels.
    func cardStyle() -> some View {
        padding(Theme.Spacing.compactCard)
            .background(
                Theme.cardBackground,
                in: RoundedRectangle(
                    cornerRadius: Theme.Radius.compactCard,
                    style: .continuous))
    }
}
