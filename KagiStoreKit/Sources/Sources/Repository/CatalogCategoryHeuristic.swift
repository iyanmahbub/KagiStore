//
//  CatalogCategoryHeuristic.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Fills in a category for the feeds that never published one.
///
/// Feeds in the wild declare categories loosely or not at all: an AltStore
/// source may say `developer`, while its emulators — RetroArch, Dolphin, PPSSPP
/// — are the most obviously "Games" apps it publishes. Without a fallback the
/// Games tab stays empty after the user adds a perfectly good source, which
/// reads as the app having failed to import anything.
///
/// The order matters and is deliberately conservative:
///
/// 1. A declared category that is anything but `.other` wins. The feed knows
///    what it published; a name heuristic does not get to overrule it.
/// 2. Emulator and game names, matched against bundle identifier, name and
///    subtitle.
/// 3. Tweaks, media and utilities by their own tokens.
/// 4. Everything else stays `.other`, which is where the Apps tab shows it.
public enum CatalogCategoryHeuristic {
    /// Emulator and game tokens, strongest first: a bundle identifier needs the
    /// full token to count, because `game` appears inside unrelated words.
    public static let gameTokens: [String] = [
        "retroarch", "dolphin", "delta", "ppsspp", "utm", "melonx", "provenance",
        "folium", "ryujinx", "citra", "duckstation", "aether", "game", "games",
        "gaming", "emulator", "emulators", "emu", "arcade", "rpg", "retro",
    ]

    public static let customizationTokens: [String] = [
        "tweak", "tweaks", "theme", "themes", "widget", "widgets", "icon", "icons",
        "jailbreak", "bootstrap", "customis", "customiz",
    ]

    public static let mediaTokens: [String] = [
        "player", "video", "music", "photo", "camera", "podcast", "tv", "movies",
        "gallery",
    ]

    public static let utilityTokens: [String] = [
        "utility", "utilities", "tools", "tool", "manager", "file", "files",
        "cleaner", "vpn", "installer", "store", "signer", "browser", "downloader",
    ]

    /// The category KagiStore should file `app` under.
    public static func category(for app: StoreApp) -> AppCategory {
        if app.category != .other { return app.category }
        return category(
            bundleIdentifier: app.bundleIdentifier,
            name: app.name,
            subtitle: app.subtitle)
    }

    /// The same decision from the strings alone, so it can be tested and reused
    /// without building a whole `StoreApp`.
    public static func category(
        bundleIdentifier: String,
        name: String,
        subtitle: String? = nil
    ) -> AppCategory {
        let haystack = [bundleIdentifier, name, subtitle ?? ""]
            .joined(separator: " ")
            .lowercased()
        if contains(haystack, anyOf: gameTokens) { return .games }
        if contains(haystack, anyOf: customizationTokens) { return .customization }
        if contains(haystack, anyOf: mediaTokens) { return .media }
        if contains(haystack, anyOf: utilityTokens) { return .utilities }
        return .other
    }

    /// Whether any token appears in `haystack` as a whole word or as a bundle-id
    /// component. `game` matches `com.example.game` and "Game Boy", but not
    /// "endgame console" — the substring test is anchored to a separator.
    public static func contains(_ haystack: String, anyOf tokens: [String]) -> Bool {
        for token in tokens {
            if haystack == token { return true }
            for separator in [" ", ".", "-", "_", "/", ":", "(", ")", ","] {
                if haystack.contains(token + separator) || haystack.contains(separator + token) {
                    return true
                }
            }
        }
        return false
    }
}
