//
//  DeepLinkRouter.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import KagiStoreKit

/// A destination the app can be asked to show.
enum AppRoute: Hashable {
    case store
    case appDetail(bundleIdentifier: String)
    case sources
    case library
    case downloads
    case certificates
    case tools
    case pairing
    case jit
    case location
    case settings
    case loopback
    // Five-tab information architecture (M2).
    case today
    case games
    case apps
    case search
    case profile

    var debugName: String {
        switch self {
        case .store: return "store"
        case .appDetail(let id): return "app/\(id)"
        case .sources: return "sources"
        case .library: return "library"
        case .downloads: return "downloads"
        case .certificates: return "certificates"
        case .tools: return "tools"
        case .pairing: return "pairing"
        case .jit: return "jit"
        case .location: return "location"
        case .settings: return "settings"
        case .loopback: return "loopback"
        case .today: return "today"
        case .games: return "games"
        case .apps: return "apps"
        case .search: return "search"
        case .profile: return "profile"
        }
    }
}

/// Parses `kagistore://` deep links.
///
/// Supported forms:
/// - `kagistore://install?url=<encoded https IPA link>`
/// - `kagistore://source?url=<encoded feed URL>`
/// - `kagistore://app?id=<bundle identifier>`
/// - `kagistore://library`, `kagistore://refresh`, `kagistore://pair`,
///   `kagistore://jit`, `kagistore://certificate`, `kagistore://settings`,
///   `kagistore://diagnostics`
/// - `kagistore://today`, `kagistore://games`, `kagistore://apps`,
///   `kagistore://search`, `kagistore://profile` — the five-tab
///   information architecture; retired tab links (`sources`,
///   `certificates`, `tools`, `pairing`, `location`, `loopback`)
///   still resolve through the tabs or the Profile Hub.
/// - `kagistore://import?tickets=<ids>&link=<encoded https URL>` —
///   payloads the share extension staged in the app group inbox.
enum DeepLinkRouter {
    static var scheme: String? { BrandingConfiguration.urlScheme }

    /// What the link asked the app to do.
    enum Action: Equatable {
        case installRemote(URL)
        case addSource(URL)
        case openApp(String)
        case refresh
        case route(AppRoute)
        /// Raw certificate payload handoff (base64 `.p12` plus password).
        case certificate(data: Data, password: String)
        /// Files staged by the share extension, plus an optional link
        /// that arrived as text or a web URL.
        case importStaged(tickets: [String], link: URL?)
    }

    static func action(from url: URL) -> Action? {
        guard let scheme, url.scheme?.lowercased() == scheme else { return nil }
        let host = url.host?.lowercased() ?? ""
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        func query(_ name: String) -> String? {
            components?.queryItems?.first { $0.name == name }?.value
        }

        switch host {
        case "install":
            guard let raw = query("url"), let target = URL(string: raw),
                target.scheme?.lowercased() == "https",
                target.host != nil, target.user == nil, target.password == nil
            else {
                return nil
            }
            return .installRemote(target)

        case "source", "addsource":
            guard let raw = query("url"), let target = URL(string: raw),
                target.scheme?.lowercased() == "https",
                target.host != nil, target.user == nil, target.password == nil
            else {
                return nil
            }
            return .addSource(target)

        case "app":
            guard let identifier = query("id"), !identifier.isEmpty else { return nil }
            return .openApp(identifier)

        case "refresh":
            return .refresh

        case "certificate":
            guard let raw = query("data"), let data = Data(base64Encoded: raw) else {
                return nil
            }
            return .certificate(data: data, password: query("password") ?? "")
        case "library": return .route(.library)
        case "sources": return .route(.sources)
        case "downloads": return .route(.downloads)
        case "certificates", "certificate-import": return .route(.certificates)
        case "pair", "pairing": return .route(.pairing)
        case "jit": return .route(.jit)
        case "location": return .route(.location)
        case "settings", "diagnostics": return .route(.settings)

        case "import":
            let tickets =
                (query("tickets")?.split(separator: ",")
                    .map(String.init)) ?? query("ticket").map { [$0] } ?? []
            let link = query("link").flatMap(URL.init(string:)).flatMap { target in
                let scheme = target.scheme?.lowercased()
                return (scheme == "https" || scheme == "http") ? target : nil
            }
            guard !tickets.isEmpty || link != nil else { return nil }
            return .importStaged(tickets: tickets, link: link)
        case "loopback", "vpn": return .route(.loopback)
        case "today": return .route(.today)
        case "games": return .route(.games)
        case "apps": return .route(.apps)
        case "search": return .route(.search)
        case "profile": return .route(.profile)
        default: return nil
        }
    }

    static func route(from url: URL) -> AppRoute? {
        switch action(from: url) {
        case .openApp(let identifier):
            return .appDetail(bundleIdentifier: identifier)
        case .route(let route):
            return route
        case .installRemote, .addSource, .refresh, .certificate:
            // These mutate state rather than navigate; the environment
            // routes them to the right store and then shows a sensible
            // destination.
            return .store
        case .importStaged:
            return .library
        case nil:
            return nil
        }
    }
}

// MARK: - Five-tab navigation mapping (M2)
//
// Every route still parses exactly as before; these projections tell
// the shell which root tab to select and whether the route belongs to
// the Profile Hub orbit (certificates, tools, settings) that retired
// as root tabs.

/// Apps and Games both retain their hosts. Only the requested tab may consume
/// an app detail; legacy untargeted requests still use the catalog category.
enum AppDetailNavigation {
    static func accepts(_ tab: RootTab, target: RootTab?, category: AppCategory) -> Bool {
        guard tab == .apps || tab == .games else { return false }
        if let target { return tab == target }
        switch tab {
        case .apps: return category != .games
        case .games: return category == .games
        default: return false
        }
    }
}

extension AppRoute {
    /// The root tab the shell selects for this route.
    var rootTab: RootTab {
        switch self {
        // State-mutating links keep landing where they always did:
        // the home feed that used to be the Store tab.
        case .store: return .today
        case .appDetail, .sources, .apps: return .apps
        case .library, .downloads: return .library
        case .today, .profile, .certificates, .tools, .pairing,
            .jit, .location, .settings, .loopback:
            return .today
        case .games: return .games
        case .search: return .search
        }
    }

    /// Routes that resolve through the Profile Hub instead of their
    /// retired root tab; `nil` for plain tab routes.
    var profileTarget: ProfileTarget? {
        switch self {
        case .profile: return .hub
        case .certificates: return .certificates
        case .tools, .pairing, .jit, .location: return .tools
        case .settings, .loopback: return .settings
        default: return nil
        }
    }

    /// Which screen inside Tools a tool route should open first.
    var initialToolDestination: ToolDestination? {
        switch self {
        case .pairing: return .pairing
        case .jit: return .jit
        case .location: return .location
        default: return nil
        }
    }
}
