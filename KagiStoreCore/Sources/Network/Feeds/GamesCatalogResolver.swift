// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage

/// Optional hardware and signing capabilities exposed by a game listing.
public enum GameCatalogFilter: String, CaseIterable, Identifiable, Sendable, Hashable {
    case controllerSupported
    case jitRecommended
    case jitLessReady
    case iPadFullScreen
    case freeAppleIDReady

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .controllerSupported: "Controller Supported"
        case .jitRecommended: "JIT Recommended"
        case .jitLessReady: "JIT-Less Ready"
        case .iPadFullScreen: "iPad Full-Screen"
        case .freeAppleIDReady: "Free Apple ID Ready"
        }
    }

    public var symbol: String {
        switch self {
        case .controllerSupported: "gamecontroller"
        case .jitRecommended: "bolt.fill"
        case .jitLessReady: "bolt.slash"
        case .iPadFullScreen: "ipad"
        case .freeAppleIDReady: "person.crop.circle.badge.checkmark"
        }
    }
}

/// Filters and groups game catalog entries while preserving source alternatives per bundle ID.
public enum GamesCatalogResolver {
    public static func resolve(
        packages: [AppPackage],
        filters: Set<GameCatalogFilter> = [],
        category: GameBrowseCategory = .all
    ) -> [GroupedAppListing] {
        let eligible = packages.filter { package in
            isGame(package) && category.matches(package)
                && filters.allSatisfy { supports($0, package: package) }
        }
        return SourceFeedParser().groupAppsByBundleID(eligible)
    }

    public static func supports(_ filter: GameCatalogFilter, package: AppPackage) -> Bool {
        let capabilities = (package.capabilities ?? []).joined(separator: " ").lowercased()
        let descriptive = "\(package.category ?? "") \(package.name) \(package.appDescription ?? "")"
            .lowercased()
        let text = "\(capabilities) \(descriptive)"
        switch filter {
        case .controllerSupported:
            return containsAny(text, ["controller", "gamepad", "mfi", "extended game"])
        case .jitRecommended:
            return containsAny(text, ["jit recommended", "requires jit", "jit required"])
        case .jitLessReady:
            return containsAny(text, ["jitless", "jit-less", "jit less", "jit-free"])
        case .iPadFullScreen:
            return containsAny(text, ["ipad full-screen", "ipad fullscreen", "tablet optimized"])
        case .freeAppleIDReady:
            return package.isFreeAccountCompatible == true
                || containsAny(text, ["free apple id", "free-account ready"])
        }
    }

    private static func isGame(_ package: AppPackage) -> Bool {
        let category = package.category?.localizedLowercase ?? ""
        let text = "\(package.name) \(package.bundleIdentifier) \(package.appDescription ?? "")"
            .localizedLowercase
        return containsAny(category, ["game", "emulator", "entertainment"])
            || containsAny(text, ["game", "emulator", "arcade", "retro", "console", "rom"])
    }

    private static func containsAny(_ text: String, _ terms: [String]) -> Bool {
        terms.contains { text.contains($0) }
    }
}
