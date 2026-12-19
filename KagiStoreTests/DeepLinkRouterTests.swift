import XCTest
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

    // MARK: - Actions

    func testInstallRequiresHTTPSPayload() {
        let good = DeepLinkRouter.action(
            from: url("kagistore://install?url=https%3A%2F%2Fexample.com%2Fa.ipa"))
        guard case .installRemote(let target)? = good else {
            return XCTFail("expected installRemote, got \(String(describing: good))")
        }
        XCTAssertEqual(target.host, "example.com")

        XCTAssertNil(DeepLinkRouter.action(
            from: url("kagistore://install?url=ftp%3A%2F%2Fexample.com%2Fa.ipa")))
    }

    func testAddSourceRequiresHTTPS() {
        let good = DeepLinkRouter.action(
            from: url("kagistore://source?url=https%3A%2F%2Ffeeds.example.com%2Fsrc.json"))
        guard case .addSource(let target)? = good else {
            return XCTFail("expected addSource, got \(String(describing: good))")
        }
        XCTAssertEqual(target.scheme, "https")

        XCTAssertNil(DeepLinkRouter.action(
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

    func testStateMutatingLinksLandOnDiscover() {
        XCTAssertEqual(DeepLinkRouter.route(from: url("kagistore://refresh")), .discover)
        XCTAssertEqual(
            DeepLinkRouter.route(from: url("kagistore://install?url=https%3A%2F%2Fa.example%2Fa.ipa")),
            .discover)
    }

    func testOpenAppRoutesToDetail() {
        XCTAssertEqual(
            DeepLinkRouter.route(from: url("kagistore://app?id=com.example.demo")),
            .appDetail(bundleIdentifier: "com.example.demo"))
    }
}
