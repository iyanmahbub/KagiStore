//
//  DeepLinkRouterTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
import KagiStoreKit
@testable import KagiStore

/// Deep-link parsing for `kagistore://` URLs.
///
/// The share extension, widgets, and shortcuts all hand URLs to this
/// router; every accepted and rejected form is pinned here so a
/// parsing change cannot silently break an entry point.
final class DeepLinkRouterTests: XCTestCase {
    private func url(_ string: String) -> URL {
        URL(string: string)!
    }

    // MARK: - Five-tab shell

    func testPrimaryNavigationHasExactlyTheRequiredFiveTabs() {
        XCTAssertEqual(
            RootTab.allCases,
            [.today, .games, .apps, .library, .search])
        XCTAssertEqual(
            RootTab.allCases.map(\.title),
            [
                "Today", "Games", "Apps", "Library", "Search",
            ])
    }

    // MARK: - Actions

    func testInstallRequiresHTTPSPayload() {
        let good = DeepLinkRouter.action(
            from: url("kagistore://install?url=https%3A%2F%2Fexample.com%2Fa.ipa"))
        guard case .installRemote(let target)? = good else {
            return XCTFail("expected installRemote, got \(String(describing: good))")
        }
        XCTAssertEqual(target.host, "example.com")

        XCTAssertNil(
            DeepLinkRouter.action(
                from: url("kagistore://install?url=ftp%3A%2F%2Fexample.com%2Fa.ipa")))
    }

    func testInstallRejectsHTTPAndCredentialURLs() {
        XCTAssertNil(
            DeepLinkRouter.action(
                from: url(
                    "kagistore://install?url=http%3A%2F%2Fexample.com%2Fa.ipa")))
        XCTAssertNil(
            DeepLinkRouter.action(
                from: url(
                    "kagistore://install?url=https%3A%2F%2Fuser%3Apass%40example.com%2Fa.ipa")))
    }

    func testAddSourceRequiresHTTPS() {
        let good = DeepLinkRouter.action(
            from: url("kagistore://source?url=https%3A%2F%2Ffeeds.example.com%2Fsrc.json"))
        guard case .addSource(let target)? = good else {
            return XCTFail("expected addSource, got \(String(describing: good))")
        }
        XCTAssertEqual(target.scheme, "https")

        XCTAssertNil(
            DeepLinkRouter.action(
                from: url("kagistore://source?url=http%3A%2F%2Ffeeds.example.com%2Fsrc.json")))
    }

    func testOpenAppCarriesIdentifier() {
        let action = DeepLinkRouter.action(
            from: url("kagistore://app?id=com.example.demo"))
        XCTAssertEqual(action, .openApp("com.example.demo"))
        XCTAssertNil(DeepLinkRouter.action(from: url("kagistore://app")))
    }

    func testRefreshAction() {
        XCTAssertEqual(DeepLinkRouter.action(from: url("kagistore://refresh")), .refresh)
    }

    func testImportRequiresTicketsOrLink() {
        let action = DeepLinkRouter.action(
            from: url("kagistore://import?tickets=a,b&link=https%3A%2F%2Fexample.com%2Fa.ipa"))
        guard case .importStaged(let tickets, let link)? = action else {
            return XCTFail("expected importStaged, got \(String(describing: action))")
        }
        XCTAssertEqual(tickets, ["a", "b"])
        XCTAssertEqual(link?.host, "example.com")

        XCTAssertNil(DeepLinkRouter.action(from: url("kagistore://import")))
    }

    func testForeignSchemeIsRejected() {
        XCTAssertNil(DeepLinkRouter.action(from: url("https://example.com/install")))
        XCTAssertNil(DeepLinkRouter.action(from: url("other://settings")))
    }

    // MARK: - Routes

    func testRouteMapsNavigationLinks() {
        XCTAssertEqual(DeepLinkRouter.route(from: url("kagistore://library")), .library)
        XCTAssertEqual(DeepLinkRouter.route(from: url("kagistore://settings")), .settings)
        XCTAssertEqual(DeepLinkRouter.route(from: url("kagistore://jit")), .jit)
        XCTAssertEqual(DeepLinkRouter.route(from: url("kagistore://loopback")), .loopback)
    }

    func testStateMutatingLinksLandOnStore() {
        XCTAssertEqual(DeepLinkRouter.route(from: url("kagistore://refresh")), .store)
        XCTAssertEqual(
            DeepLinkRouter.route(from: url("kagistore://install?url=https%3A%2F%2Fa.example%2Fa.ipa")),
            .store)
    }

    func testOpenAppRoutesToDetail() {
        XCTAssertEqual(
            DeepLinkRouter.route(from: url("kagistore://app?id=com.example.demo")),
            .appDetail(bundleIdentifier: "com.example.demo"))
    }

    // MARK: - Five-tab information architecture (M2)

    func testFiveTabRoutesParse() {
        XCTAssertEqual(DeepLinkRouter.route(from: url("kagistore://today")), .today)
        XCTAssertEqual(DeepLinkRouter.route(from: url("kagistore://games")), .games)
        XCTAssertEqual(DeepLinkRouter.route(from: url("kagistore://apps")), .apps)
        XCTAssertEqual(DeepLinkRouter.route(from: url("kagistore://search")), .search)
        XCTAssertEqual(DeepLinkRouter.route(from: url("kagistore://profile")), .profile)
    }

    func testRetiredTabRoutesStillResolve() {
        // The root tabs went away in M2; the links must not.
        XCTAssertEqual(DeepLinkRouter.route(from: url("kagistore://sources")), .sources)
        XCTAssertEqual(DeepLinkRouter.route(from: url("kagistore://certificates")), .certificates)
        XCTAssertEqual(DeepLinkRouter.route(from: url("kagistore://certificate-import")), .certificates)
        XCTAssertEqual(DeepLinkRouter.route(from: url("kagistore://tools")), .tools)
        XCTAssertEqual(DeepLinkRouter.route(from: url("kagistore://pairing")), .pairing)
        XCTAssertEqual(DeepLinkRouter.route(from: url("kagistore://jit")), .jit)
        XCTAssertEqual(DeepLinkRouter.route(from: url("kagistore://location")), .location)
        XCTAssertEqual(DeepLinkRouter.route(from: url("kagistore://settings")), .settings)
        XCTAssertEqual(DeepLinkRouter.route(from: url("kagistore://diagnostics")), .settings)
        XCTAssertEqual(DeepLinkRouter.route(from: url("kagistore://loopback")), .loopback)
        XCTAssertEqual(DeepLinkRouter.route(from: url("kagistore://vpn")), .loopback)
    }

    func testRouteRootTabMapping() {
        // State-mutating links keep landing on the home feed.
        XCTAssertEqual(AppRoute.store.rootTab, .today)
        XCTAssertEqual(AppRoute.appDetail(bundleIdentifier: "x").rootTab, .apps)
        XCTAssertEqual(AppRoute.sources.rootTab, .apps)
        XCTAssertEqual(AppRoute.apps.rootTab, .apps)
        XCTAssertEqual(AppRoute.games.rootTab, .games)
        XCTAssertEqual(AppRoute.search.rootTab, .search)
        XCTAssertEqual(AppRoute.library.rootTab, .library)
        XCTAssertEqual(AppRoute.downloads.rootTab, .library)
        XCTAssertEqual(AppRoute.today.rootTab, .today)
    }

    func testAppDetailTargetPreventsRetainedAppsAndGamesTabsFromConsumingEachOther() {
        XCTAssertTrue(AppDetailNavigation.accepts(.games, target: .games, category: .games))
        XCTAssertFalse(AppDetailNavigation.accepts(.apps, target: .games, category: .games))
        XCTAssertTrue(AppDetailNavigation.accepts(.apps, target: .apps, category: .games))
        XCTAssertFalse(AppDetailNavigation.accepts(.games, target: .apps, category: .games))
        XCTAssertTrue(AppDetailNavigation.accepts(.apps, target: nil, category: .utilities))
        XCTAssertFalse(AppDetailNavigation.accepts(.games, target: nil, category: .utilities))
        XCTAssertTrue(AppDetailNavigation.accepts(.games, target: nil, category: .games))
        XCTAssertFalse(AppDetailNavigation.accepts(.apps, target: nil, category: .games))
        XCTAssertFalse(AppDetailNavigation.accepts(.today, target: .today, category: .games))
    }

    func testAppDetailNavigationRequestKeepsBundleSourceAndTargetTogether() {
        let sourceURL = URL(string: "https://example.com/source.json")
        let request = AppDetailNavigationRequest(
            bundleIdentifier: "org.example.app",
            sourceURL: sourceURL,
            tab: .games)

        XCTAssertEqual(request.bundleIdentifier, "org.example.app")
        XCTAssertEqual(request.sourceURL, sourceURL)
        XCTAssertEqual(request.tab, .games)
    }

    func testProfileOrbitMapping() {
        XCTAssertEqual(AppRoute.profile.profileTarget, .hub)
        XCTAssertEqual(AppRoute.certificates.profileTarget, .certificates)
        XCTAssertEqual(AppRoute.tools.profileTarget, .tools)
        XCTAssertEqual(AppRoute.pairing.profileTarget, .tools)
        XCTAssertEqual(AppRoute.jit.profileTarget, .tools)
        XCTAssertEqual(AppRoute.location.profileTarget, .tools)
        XCTAssertEqual(AppRoute.settings.profileTarget, .settings)
        XCTAssertEqual(AppRoute.loopback.profileTarget, .settings)
        XCTAssertNil(AppRoute.today.profileTarget)
        XCTAssertNil(AppRoute.games.profileTarget)
        XCTAssertNil(AppRoute.store.profileTarget)

        XCTAssertEqual(AppRoute.pairing.initialToolDestination, .pairing)
        XCTAssertEqual(AppRoute.jit.initialToolDestination, .jit)
        XCTAssertEqual(AppRoute.location.initialToolDestination, .location)
        XCTAssertNil(AppRoute.settings.initialToolDestination)
    }
}
