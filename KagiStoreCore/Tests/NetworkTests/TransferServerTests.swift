// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreDomain
import XCTest
@testable import Network

final class WebDAVTransferTests: XCTestCase {
    func testPropfindReturnsRFC4918MultiStatusXML() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("KagiStore-WebDAV-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("archive".utf8).write(to: root.appendingPathComponent("sample.ipa"))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Nested", isDirectory: true), withIntermediateDirectories: false)

        let xml = try WebDAVResponseBuilder.propfindXML(rootDirectory: root, relativePath: "", depth: 1)

        XCTAssertTrue(xml.contains("<d:multistatus xmlns:d=\"DAV:\">"))
        XCTAssertTrue(xml.contains("<d:response>"))
        XCTAssertTrue(xml.contains("<d:href>/sample.ipa</d:href>"))
        XCTAssertTrue(xml.contains("<d:getcontentlength>7</d:getcontentlength>"))
        XCTAssertTrue(xml.contains("<d:collection/>"))
        XCTAssertTrue(xml.contains("HTTP/1.1 200 OK"))
    }

    func testPropfindEscapesNamesAndRejectsTraversal() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("KagiStore-WebDAV-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: root.appendingPathComponent("<sample&one>.ipa"))
        try Data().write(to: root.appendingPathComponent("hash#query?.ipa"))

        let xml = try WebDAVResponseBuilder.propfindXML(rootDirectory: root, relativePath: "", depth: 1)
        XCTAssertTrue(xml.contains("&lt;sample&amp;one&gt;.ipa"))
        XCTAssertTrue(xml.contains("<d:href>/hash%23query%3F.ipa</d:href>"))
        XCTAssertThrowsError(try WebDAVResponseBuilder.propfindXML(rootDirectory: root, relativePath: "../private", depth: 1))
    }

    func testRejectsUnsupportedDepth() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("KagiStore-WebDAV-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        XCTAssertThrowsError(try WebDAVResponseBuilder.propfindXML(rootDirectory: root, relativePath: "", depth: 2))
    }

    func testPropfindDoesNotFollowSymlinksOutsideRoot() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent("KagiStore-WebDAV-\(UUID().uuidString)", isDirectory: true)
        let outside = fileManager.temporaryDirectory.appendingPathComponent("KagiStore-WebDAV-Outside-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: outside, withIntermediateDirectories: true)
        defer {
            try? fileManager.removeItem(at: root)
            try? fileManager.removeItem(at: outside)
        }
        try Data("private".utf8).write(to: outside.appendingPathComponent("secret.ipa"))
        try fileManager.createSymbolicLink(
            atPath: root.appendingPathComponent("escape").path,
            withDestinationPath: outside.path
        )

        let listing = try WebDAVResponseBuilder.propfindXML(rootDirectory: root, relativePath: "", depth: 1, fileManager: fileManager)

        XCTAssertFalse(listing.contains("escape"))
        XCTAssertThrowsError(try WebDAVResponseBuilder.propfindXML(rootDirectory: root, relativePath: "escape", depth: 1, fileManager: fileManager))
    }

    func testRejectsEncodedTraversalPaths() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("KagiStore-WebDAV-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        XCTAssertThrowsError(try WebDAVResponseBuilder.propfindXML(rootDirectory: root, relativePath: "%2e%2e/private", depth: 1))
        XCTAssertThrowsError(try WebDAVResponseBuilder.propfindXML(rootDirectory: root, relativePath: "%5C..%5Cprivate", depth: 1))
    }

    func testTransferPortalAcceptsOnlyRequestedExtensions() {
        XCTAssertEqual(TransferHubServer.allowedExtensions, ["ipa", "deb", "dylib", "p12", "mobileprovision"])
        let portal = TransferHubServer.uploadPortal(accept: TransferHubServer.allowedExtensions.sorted())
        XCTAssertTrue(portal.contains("accept=\".deb,.dylib,.ipa,.mobileprovision,.p12\""))
    }

    func testBasicAuthenticationProtectsTheRootPortalWhenEnabled() {
        let credentials = TransferCredentials(username: "alice", password: "s3cret")
        let rootRequest = HTTPRequestHead(method: "GET", target: "/", headers: [:])
        let token = Data("alice:s3cret".utf8).base64EncodedString()
        let wrongToken = Data("alice:wrong".utf8).base64EncodedString()
        let authorizedRequest = HTTPRequestHead(
            method: "GET",
            target: "/",
            headers: ["authorization": "basic \(token)"]
        )
        let rejectedRequest = HTTPRequestHead(
            method: "GET",
            target: "/",
            headers: ["authorization": "Basic \(wrongToken)"]
        )

        XCTAssertFalse(TransferAuthentication.isAuthorized(rootRequest, credentials: credentials))
        XCTAssertTrue(TransferAuthentication.isAuthorized(authorizedRequest, credentials: credentials))
        XCTAssertFalse(TransferAuthentication.isAuthorized(rejectedRequest, credentials: credentials))
        XCTAssertTrue(TransferAuthentication.isAuthorized(rootRequest, credentials: nil))
    }

    func testWebDAVPortalEscapesFileNamesInTextAndLinks() {
        let portal = WebDAVTransferServer.portalHTML(files: ["<svg onload=\"alert(1)\">&bad.ipa"])

        XCTAssertFalse(portal.contains("<svg"))
        XCTAssertTrue(portal.contains("&lt;svg onload=&quot;alert(1)&quot;&gt;&amp;bad.ipa"))
        XCTAssertTrue(portal.contains("href=\"/%3Csvg%20onload%3D%22alert%281%29%22%3E%26bad.ipa\""))
    }

    func testTransferPathGuardRejectsTraversalAndEscapes() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("KagiStore-Guard-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let guardrail = TransferPathGuard(root: root)

        XCTAssertEqual(try guardrail.resolve("/nested/sample.ipa").relativePath, "nested/sample.ipa")
        XCTAssertThrowsError(try guardrail.resolve("/../../etc/passwd"))
        XCTAssertThrowsError(try guardrail.resolve("/%5C..%5Cprivate"))
    }

    func testHTTPResponseWriterSerializesStatusAndBody() {
        let response = HTTPResponseWriter.data(status: 207, headers: ["DAV": "1"], body: Data("ok".utf8))
        let text = String(decoding: response, as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("HTTP/1.1 207 Multi-Status"))
        XCTAssertTrue(text.contains("Content-Length: 2"))
        XCTAssertTrue(text.contains("DAV: 1"))
        XCTAssertTrue(text.hasSuffix("ok"))
    }
}
