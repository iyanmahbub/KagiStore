//
//  FilesBatch2Tests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest

@testable import KagiStoreKit

/// Writes need a credential; `..` never resolves.
final class LocalFileTransferServerTests: XCTestCase {
    private let server = LocalFileTransferServer(
        authorization: LocalFileTransferServer.Authorization.basic(
            username: "kagi", password: "hunter2")!)

    private func basic(_ pair: String) -> String {
        "Basic " + Data(pair.utf8).base64EncodedString()
    }

    func testTheDropPageNeedsNoCredentialButAnUploadDoes() {
        XCTAssertEqual(server.route(.init(method: "GET", path: "/")), .serve(.dropPage, path: ""))
        XCTAssertEqual(
            server.route(.init(method: "POST", path: "/upload")),
            .refuse(.unauthorized(realm: "KagiStore")))
        XCTAssertEqual(
            server.route(.init(method: "PUT", path: "/Example.ipa", authorizationHeader: basic("kagi:wrong"))),
            .refuse(.forbidden))
        XCTAssertEqual(
            server.route(
                .init(method: "PUT", path: "/Example.ipa", authorizationHeader: basic("kagi:hunter2"))),
            .serve(.davPut, path: "Example.ipa"))
    }

    func testTraversalIsRefusedBeforeAnyCredentialIsConsulted() {
        XCTAssertEqual(
            server.route(.init(method: "PUT", path: "/../etc/passwd", authorizationHeader: basic("kagi:hunter2"))),
            .refuse(.pathOutsideWorkspace("/../etc/passwd")))
        XCTAssertEqual(
            server.route(.init(method: "GET", path: "/%2e%2e/secret")),
            .refuse(.pathOutsideWorkspace("/%2e%2e/secret")))
    }

    func testTheVerbsMapToWebDAV() {
        for route in [
            LocalFileTransferServer.Route.davPut, .davGet, .davDelete, .davPropfind, .davMkcol,
            .davOptions,
        ] {
            XCTAssertTrue(route.isWebDAV, "\(route) should be WebDAV")
        }
        XCTAssertFalse(LocalFileTransferServer.Route.upload.isWebDAV)
        XCTAssertEqual(
            LocalFileTransferServer.route(for: "POST", path: "Example.ipa"), nil)
        XCTAssertEqual(LocalFileTransferServer.normalize("a/b/./c"), .success("a/b/c"))
    }

    func testAnOversizedUploadIsRefused() {
        let small = LocalFileTransferServer(
            authorization: .bearer(token: "local-test-token")!, maximumUploadBytes: 1_024)
        XCTAssertEqual(
            small.route(.init(method: "PUT", path: "/big.ipa", contentLength: 4_096)),
            .refuse(.tooLarge(limit: 1_024)))
        XCTAssertEqual(
            small.route(.init(method: "PUT", path: "/ok.ipa", contentLength: 1_024)),
            .serve(.davPut, path: "ok.ipa"))
    }


    func testOpenPolicyIsReadOnlyForEveryFileOperation() {
        let readOnly = LocalFileTransferServer(authorization: .open)
        XCTAssertEqual(
            readOnly.route(.init(method: "GET", path: "/")),
            .serve(.dropPage, path: ""))
        XCTAssertEqual(
            readOnly.route(.init(method: "GET", path: "/private.ipa")),
            .refuse(.unauthorized(realm: "KagiStore")))
        XCTAssertEqual(
            readOnly.route(.init(method: "PUT", path: "/upload.ipa")),
            .refuse(.unauthorized(realm: "KagiStore")))
        XCTAssertEqual(
            readOnly.route(.init(method: "DELETE", path: "/old.ipa")),
            .refuse(.unauthorized(realm: "KagiStore")))
    }

    func testTheDigestComparisonIsConstantTime() {
        XCTAssertTrue(LocalFileTransferServer.constantTimeEquals("abc", "abc"))
        XCTAssertFalse(LocalFileTransferServer.constantTimeEquals("abc", "abd"))
        XCTAssertFalse(LocalFileTransferServer.constantTimeEquals("abc", "ab"))
        let bearer = LocalFileTransferServer(
            authorization: LocalFileTransferServer.Authorization.bearer(token: "t0k3n")!)
        XCTAssertEqual(
            bearer.route(.init(method: "POST", path: "/upload", authorizationHeader: "Bearer t0k3n")),
            .serve(.upload, path: "upload"))
        XCTAssertEqual(
            bearer.route(.init(method: "POST", path: "/upload", authorizationHeader: "Bearer no")),
            .refuse(.forbidden))
    }

    func testTheAllowHeaderListsWhatFinderNeeds() {
        XCTAssertEqual(
            LocalFileTransferServer.webDAVAllowHeader,
            "OPTIONS, GET, PUT, DELETE, PROPFIND, MKCOL")
        XCTAssertEqual(LocalFileTransferServer.Refusal.unauthorized(realm: "K").statusCode, 401)
        XCTAssertEqual(LocalFileTransferServer.Refusal.forbidden.statusCode, 403)
    }
}

/// Offloading frees a slot; a failed restore keeps the archive.
final class AppDataArchiveManagerTests: XCTestCase {
    private func archive(_ identifier: String = "com.example.app", bytes: Int = 2_048)
        -> AppDataArchive
    {
        AppDataArchive(
            bundleIdentifier: identifier, appName: "Example",
            archivePath: "/backups/\(identifier).zip", createdAt: .zero, bytes: bytes)
    }

    func testOffloadingFreesExactlyOneSlot() throws {
        var manager = AppDataArchiveManager(installedCount: 3)
        XCTAssertFalse(manager.canInstallAnotherApp)
        try manager.recordOffload(archive())
        XCTAssertEqual(manager.installedCount, 2)
        XCTAssertEqual(manager.freeSlots, 1)
        XCTAssertTrue(manager.canInstallAnotherApp)
        XCTAssertEqual(manager.archive(for: "com.example.app")?.state, .offloaded)
        XCTAssertThrowsError(try manager.recordOffload(archive())) { error in
            XCTAssertEqual(error as? AppDataArchiveManager.Failure, .alreadyOffloaded("com.example.app"))
        }
    }

    func testAReactivationOnlyClaimsTheSlotWhenItSucceeds() throws {
        var manager = AppDataArchiveManager(installedCount: 3)
        try manager.recordOffload(archive())
        try manager.beginReactivation(bundleIdentifier: "com.example.app")
        XCTAssertEqual(manager.archive(for: "com.example.app")?.state, .reactivating)
        XCTAssertEqual(manager.installedCount, 2, "a restore in flight is not a slot yet")
        try manager.failReactivation(bundleIdentifier: "com.example.app")
        XCTAssertEqual(manager.installedCount, 2)
        XCTAssertEqual(manager.offloaded.count, 0)
        try manager.beginReactivation(bundleIdentifier: "com.example.app")
        try manager.completeReactivation(bundleIdentifier: "com.example.app")
        XCTAssertEqual(manager.installedCount, 3)
        XCTAssertEqual(manager.freeSlots, 0)
    }

    func testOffloadingRequiresAnActualInstalledApp() {
        var manager = AppDataArchiveManager(installedCount: 0)
        XCTAssertThrowsError(try manager.recordOffload(archive())) { error in
            XCTAssertEqual(error as? AppDataArchiveManager.Failure, .notInstalled("com.example.app"))
        }
        XCTAssertThrowsError(try manager.beginReactivation(bundleIdentifier: "com.example.app")) {
            error in
            XCTAssertEqual(error as? AppDataArchiveManager.Failure, .noArchive("com.example.app"))
        }
    }

    func testAnArchiveIsOnlyTrustedWhenItsBytesMatch() throws {
        let data = Data("zip-bytes".utf8)
        let digest = VerifiedArchiveHash.digest(of: data)
        XCTAssertNoThrow(try AppDataArchiveManager.verify(archive(), bytes: data, expectedHash: digest))
        XCTAssertThrowsError(
            try AppDataArchiveManager.verify(
                archive(), bytes: data, expectedHash: String(repeating: "c", count: 64))
        ) { error in
            XCTAssertEqual(
                error as? AppDataArchiveManager.Failure,
                .archiveHashMismatch("com.example.app"))
        }
    }

    func testTheSummarySaysWhatWasFreed() {
        XCTAssertTrue(
            AppDataArchiveManager.offloadSummary(archive()).contains("one of the 3 slots is free"))
        XCTAssertEqual(AppDataArchiveManager.freeSlotCount, 3)
    }
}


final class LocalFileTransferRuntimeTests: XCTestCase {
    private func makeWorkspace() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiWebManagerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }

    func testRuntimeAcceptsAnOwnedDirectoryAndStartsStopped() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let policy = LocalFileTransferServer(
            port: 18_081,
            authorization: .bearer(token: "test-secret-token")!,
            maximumUploadBytes: 1_024)
        let runtime = try LocalFileTransferRuntime(rootDirectory: root, policy: policy)
        XCTAssertFalse(runtime.isRunning)
        runtime.stop()
        XCTAssertFalse(runtime.isRunning)
    }

    func testRuntimeRejectsSymbolicLinkWorkspaceRoot() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let link = root.deletingLastPathComponent()
            .appendingPathComponent("KagiWebManagerLink-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: link) }
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)
        let policy = LocalFileTransferServer(
            authorization: .bearer(token: "test-secret-token")!)
        XCTAssertThrowsError(try LocalFileTransferRuntime(rootDirectory: link, policy: policy)) {
            XCTAssertEqual($0 as? LocalFileTransferRuntime.RuntimeError, .invalidRoot)
        }
    }

    func testRuntimeRejectsPortZero() throws {
        let root = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let policy = LocalFileTransferServer(
            port: 0,
            authorization: .bearer(token: "test-secret-token")!)
        XCTAssertThrowsError(try LocalFileTransferRuntime(rootDirectory: root, policy: policy)) {
            XCTAssertEqual($0 as? LocalFileTransferRuntime.RuntimeError, .invalidPort)
        }
    }
}
