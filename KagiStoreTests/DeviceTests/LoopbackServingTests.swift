//
//  LoopbackServingTests.swift
//  KagiStoreTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
import KagiStoreKit

/// Loopback install serving: the token guards every path, the bytes
/// that leave match what was published, and teardown clears the
/// published package so a stopped server serves nothing.
final class LoopbackServingTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("loop-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeServed(
        token: String = "token",
        manifest: Data = Data("plist-bytes".utf8),
        packageExists: Bool = true
    ) throws -> InstallServer.ServedPackage {
        let package = directory.appendingPathComponent("app.ipa")
        if packageExists {
            try Data("ipa-bytes".utf8).write(to: package)
        } else {
            try? FileManager.default.removeItem(at: package)
        }
        return InstallServer.ServedPackage(
            packageURL: package,
            manifestData: manifest,
            token: token)
    }

    func testMissingTokenIsForbiddenForEveryPath() throws {
        let served = try makeServed()
        let paths = [
            "/manifest.plist", "/app.ipa",
            "/manifest.plist?token=wrong",
            "/app.ipa?token=", "/manifest.plist?other=1",
        ]
        for target in paths {
            let routed = InstallServer.route(target: target, served: served)
            XCTAssertEqual(routed.status, 403, target)
        }
    }

    func testNothingIsServedWithoutAPublishedPackage() throws {
        let routed = InstallServer.route(
            target: "/manifest.plist?token=token",
            served: nil)
        XCTAssertEqual(routed.status, 403)
    }

    func testCorrectTokenServesExactBytes() throws {
        let manifest = Data("plist-bytes".utf8)
        let served = try makeServed(token: "t0ken", manifest: manifest)

        let manifestRoute = InstallServer.route(
            target: "/manifest.plist?token=t0ken", served: served)
        XCTAssertEqual(manifestRoute.status, 200)
        XCTAssertEqual(manifestRoute.body, manifest)
        XCTAssertEqual(manifestRoute.contentType, "application/x-plist")

        let packageRoute = InstallServer.route(
            target: "/app.ipa?token=t0ken", served: served)
        XCTAssertEqual(packageRoute.status, 200)
        XCTAssertEqual(packageRoute.body, Data("ipa-bytes".utf8))
        XCTAssertEqual(packageRoute.contentType, "application/octet-stream")
    }

    func testUnknownPathWithAValidTokenIsNotFound() throws {
        let served = try makeServed()
        let routed = InstallServer.route(
            target: "/other?token=token",
            served: served)
        XCTAssertEqual(routed.status, 404)
    }

    func testTokenCanBeAccompaniedByUnrelatedQueryItems() throws {
        let served = try makeServed(token: "t0ken")
        let routed = InstallServer.route(
            target: "/manifest.plist?campaign=test&token=t0ken", served: served)
        XCTAssertEqual(
            routed.path, "/manifest.plist",
            "query values never become logged route paths")
        XCTAssertEqual(routed.status, 200)
    }

    func testDuplicateTokenParametersFailClosed() throws {
        let served = try makeServed(token: "t0ken")
        let wrongFirst = InstallServer.route(
            target: "/manifest.plist?token=wrong&token=t0ken", served: served)
        let correctFirst = InstallServer.route(
            target: "/manifest.plist?token=t0ken&token=wrong", served: served)
        let malformedSecond = InstallServer.route(
            target: "/manifest.plist?token=t0ken&token", served: served)
        XCTAssertEqual(wrongFirst.status, 403)
        XCTAssertEqual(correctFirst.status, 403)
        XCTAssertEqual(malformedSecond.status, 403)
    }

    func testMissingPackageFileIsARefusalNotACrash() throws {
        let served = try makeServed(packageExists: false)
        let routed = InstallServer.route(
            target: "/app.ipa?token=token",
            served: served)
        XCTAssertEqual(routed.status, 500)
    }

    func testTokenUrlsPointAtTheLoopbackHost() throws {
        let manifest = InstallServer.manifestURL(token: "abc")
        let package = InstallServer.packageURL(token: "abc")
        XCTAssertEqual(
            manifest?.absoluteString,
            "https://127.0.0.1:\(InstallServer.tlsPort)/manifest.plist?token=abc")
        XCTAssertEqual(
            package?.absoluteString,
            "https://127.0.0.1:\(InstallServer.tlsPort)/app.ipa?token=abc")
    }

    func testEachInstallPublishesAFreshToken() throws {
        let first = try makeServed(token: InstallServer.ServedPackage.newToken())
        let second = try makeServed(token: InstallServer.ServedPackage.newToken())
        XCTAssertNotEqual(first.token, second.token)
        XCTAssertEqual(first.token.count, 32, "unguessable, fixed width")
    }

    func testStopClearsThePublishedPackage() throws {
        let server = InstallServer()
        XCTAssertFalse(server.isRunning)
        let served = try makeServed()
        server.serve(served)
        XCTAssertNotNil(server.servedPackage)
        server.stop()
        XCTAssertNil(
            server.servedPackage,
            "a stopped server publishes nothing")
        XCTAssertFalse(server.isRunning)
        let routed = InstallServer.route(
            target: "/app.ipa?token=\(served.token)",
            served: server.servedPackage)
        XCTAssertEqual(routed.status, 403)
    }

    func testHealthDecidesWhetherInstallsAreAccepted() {
        let controller = LocalServerController()
        XCTAssertFalse(
            controller.acceptsInstalls(
                controller.health(isRunning: false, recentStatuses: [])))
        XCTAssertTrue(
            controller.acceptsInstalls(
                controller.health(isRunning: true, recentStatuses: [])))
        XCTAssertTrue(
            controller.acceptsInstalls(
                controller.health(isRunning: true, recentStatuses: ["200", "404"])),
            "ordinary request statuses do not block installs")
        XCTAssertFalse(
            controller.acceptsInstalls(
                controller.health(isRunning: true, recentStatuses: ["error"])),
            "a failing listener refuses installs")
    }
}
