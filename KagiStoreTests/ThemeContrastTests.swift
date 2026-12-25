//
//  ThemeContrastTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
import SwiftUI
import UIKit
@testable import KagiStore

/// WCAG contrast checks for the palette's chosen values — the
/// "contrast check per theme palette" evidence for the design-language
/// milestone. Text roles must clear AA (4.5:1) against their surface;
/// graphic tokens (icons, badges) clear the graphics threshold (3:1).
///
/// The ratios were pre-verified against the same sRGB literals before
/// these assertions were written; failures here mean someone edited a
/// palette value without re-checking it.
final class ThemeContrastTests: XCTestCase {
    private func relativeLuminance(_ color: Color) -> CGFloat {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        func channel(_ c: CGFloat) -> CGFloat {
            c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b)
    }

    private func contrast(_ foreground: Color, _ background: Color) -> CGFloat {
        let la = relativeLuminance(foreground)
        let lb = relativeLuminance(background)
        let high = max(la, lb)
        let low = min(la, lb)
        return (high + 0.05) / (low + 0.05)
    }

    private func assertText(
        _ foreground: Color, _ background: Color,
        _ name: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertGreaterThanOrEqual(
            contrast(foreground, background), 4.5,
            "\(name) must clear AA as text (4.5:1)",
            file: file, line: line)
    }

    private func assertGraphic(
        _ foreground: Color, _ background: Color,
        _ name: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertGreaterThanOrEqual(
            contrast(foreground, background), 3.0,
            "\(name) must clear the graphics threshold (3:1)",
            file: file, line: line)
    }

    func testConsoleTextClearsAAOnTheConsoleBackground() {
        let bg = Theme.Console.background
        assertText(Theme.Console.text, bg, "Console.text")
        assertText(Theme.Console.dim, bg, "Console.dim")
        assertText(Theme.Console.meta, bg, "Console.meta")
        assertText(Theme.Console.success, bg, "Console.success")
        assertText(Theme.Console.warning, bg, "Console.warning")
        assertText(Theme.Console.error, bg, "Console.error")
    }

    func testFlareTextClearsAAOnTheFlareBackground() {
        let bg = Theme.Flare.background
        assertText(Theme.Flare.muted, bg, "Flare.muted")
        assertText(Theme.Flare.pink, bg, "Flare.pink")
        assertText(Theme.Flare.green, bg, "Flare.green")
        // Purple is a graphic accent, not body copy.
        assertGraphic(Theme.Flare.purple, bg, "Flare.purple")
    }

    func testOverlayPresetsHoldWhiteText() {
        for (name, surface) in [
            ("Overlay.greyish", Theme.Overlay.greyish),
            ("Overlay.darkGrey", Theme.Overlay.darkGrey),
            ("Overlay.amoled", Theme.Overlay.amoled),
            ("Overlay.card", Theme.Overlay.card),
        ] as [(String, Color)] {
            assertText(Color.white, surface, "white on \(name)")
        }
    }

    func testLogLevelTokensClearAAAsTextOnLight() {
        for (name, token) in [
            ("LogLevel.info", Theme.LogLevel.info),
            ("LogLevel.success", Theme.LogLevel.success),
            ("LogLevel.warning", Theme.LogLevel.warning),
            ("LogLevel.error", Theme.LogLevel.error),
            ("LogLevel.detail", Theme.LogLevel.detail),
        ] as [(String, Color)] {
            assertText(token, .white, name)
        }
    }

    func testAccentTokensClearGraphicsContrastOnLight() {
        for (name, token) in [
            ("Accent.mint", Theme.Accent.mint),
            ("Accent.orange", Theme.Accent.orange),
            ("Accent.documents", Theme.Accent.documents),
            ("Accent.downloads", Theme.Accent.downloads),
            ("Accent.archives", Theme.Accent.archives),
            ("Accent.certificates", Theme.Accent.certificates),
            ("Accent.signed", Theme.Accent.signed),
            ("Accent.tweaks", Theme.Accent.tweaks),
        ] as [(String, Color)] {
            assertGraphic(token, .white, name)
        }
    }

    func testEditorialArtworkTextClearsAAAtTheScrimBoundaryAndFallback() {
        let worstArtwork = 1 - Theme.Editorial.scrimTextOpacity
        let foreground = Theme.Editorial.secondaryTextOpacity
            + (1 - Theme.Editorial.secondaryTextOpacity) * worstArtwork
        assertText(Theme.Editorial.text, Color(white: worstArtwork), "Editorial primary on artwork")
        assertText(Color(white: foreground), Color(white: worstArtwork), "Editorial secondary on artwork")
        assertText(Theme.Editorial.text, Theme.Editorial.artworkFallback, "Editorial fallback")
    }

    func testSemanticStatusTextClearsAAInLightAndDarkAppearances() {
        let lightStatuses = [
            ("Status.success.light", Theme.Status.success(for: .light)),
            ("Status.warning.light", Theme.Status.warning(for: .light)),
            ("Status.danger.light", Theme.Status.danger(for: .light)),
        ]
        let darkStatuses = [
            ("Status.success.dark", Theme.Status.success(for: .dark)),
            ("Status.warning.dark", Theme.Status.warning(for: .dark)),
            ("Status.danger.dark", Theme.Status.danger(for: .dark)),
        ]

        for (name, token) in lightStatuses {
            assertText(token, .white, name)
        }
        for (name, token) in darkStatuses {
            assertText(token, .black, name)
        }
    }
}
