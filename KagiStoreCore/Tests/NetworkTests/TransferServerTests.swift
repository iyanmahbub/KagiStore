// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import XCTest
@testable import KagiStoreNetwork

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

    func testTransferPortalIncludesCertificateInspectorRepoBuilderAndLocalUDIDTools() {
        let portal = TransferHubServer.uploadPortal(accept: TransferHubServer.allowedExtensions.sorted())

        XCTAssertTrue(portal.contains(
            "accept=\".appex,.bundle,.deb,.dylib,.framework,.ipa,.kagibackup,.kgbackup,.mobileprovision,.p12\""
        ))
        XCTAssertTrue(portal.contains("webkitdirectory"))
        XCTAssertTrue(portal.contains("file.webkitRelativePath"))
        XCTAssertTrue(portal.contains("/api/certificate"))
        XCTAssertTrue(portal.contains("/api/files"))
        XCTAssertTrue(portal.contains("Build source JSON"))
        XCTAssertTrue(portal.contains("Normalize UDID"))
        XCTAssertTrue(portal.contains("The profile is parsed locally in this browser and is not uploaded"))
        XCTAssertTrue(portal.contains("text.slice(start,closing + '</plist>'.length)"))
        XCTAssertTrue(portal.contains("function sha256Bytes(bytes)"))
        XCTAssertTrue(portal.contains("Password protection is enabled"))
        XCTAssertTrue(portal.contains("Basic Authentication does not encrypt traffic"))
        XCTAssertFalse(portal.contains("{{ACCEPT_LIST}}"))
        XCTAssertFalse(portal.contains("{{SUPPORTED_TYPES}}"))
    }

    func testTransferDestinationsRouteSupportedFilesAndFrameworkContents() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiTransfer-Destination-\(UUID().uuidString)", isDirectory: true)
        let tweakRoot = root.appendingPathComponent("TweakVault", isDirectory: true)
        let server = TransferHubServer(rootDirectory: root, tweakVaultDirectory: tweakRoot)

        XCTAssertTrue(TransferUploadDestination.library.allowsUpload(relativePath: "Received.kgbackup"))
        XCTAssertTrue(TransferUploadDestination.library.allowsUpload(relativePath: "Sample.ipa"))
        XCTAssertFalse(TransferUploadDestination.library.allowsUpload(relativePath: "Notes.txt"))
        XCTAssertTrue(
            TransferUploadDestination.tweakVault.allowsUpload(
                relativePath: "Sample.framework/Versions/A/Info.plist"
            )
        )
        XCTAssertTrue(TransferUploadDestination.tweakVault.allowsUpload(relativePath: "Share.bundle/Info.plist"))
        XCTAssertTrue(TransferUploadDestination.tweakVault.allowsUpload(relativePath: "Extension.appex/Info.plist"))
        XCTAssertFalse(TransferUploadDestination.library.allowsUpload(relativePath: "Extension.appex/Info.plist"))
        XCTAssertTrue(TransferUploadDestination.tweakVault.allowsUpload(relativePath: "Tweak.deb"))
        XCTAssertFalse(TransferUploadDestination.tweakVault.allowsUpload(relativePath: "Received.kgbackup"))

        try await server.setDestination(.tweakVault)
        let destination = await server.currentDestination()
        let selectedRoot = await server.rootDirectory
        let extensions = await server.supportedUploadExtensions()

        XCTAssertEqual(destination, .tweakVault)
        XCTAssertEqual(selectedRoot.standardizedFileURL, tweakRoot.standardizedFileURL)
        XCTAssertEqual(extensions, ["appex", "bundle", "deb", "dylib", "framework"])
    }

    func testTransferPortalEscapesConfiguredAcceptValues() {
        let portal = UploadPortalPage.render(accept: ["<ipa", "x\" onfocus=\"alert(1)"])

        XCTAssertTrue(portal.contains("accept=\".&lt;ipa,.x&quot; onfocus=&quot;alert(1)\""))
        XCTAssertTrue(portal.contains("Supported formats: &lt;IPA, X&quot; ONFOCUS=&quot;ALERT(1)."))
    }

    func testRepositoryFileCatalogListsRegularIPAsAndEscapesFileNames() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent("KagiStore-Portal-Catalog-\(UUID().uuidString)", isDirectory: true)
        let outside = fileManager.temporaryDirectory.appendingPathComponent("KagiStore-Portal-Catalog-Outside-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: outside, withIntermediateDirectories: true)
        defer {
            try? fileManager.removeItem(at: root)
            try? fileManager.removeItem(at: outside)
        }
        try Data("ipa".utf8).write(to: root.appendingPathComponent("Example App.ipa"))
        try Data("secret".utf8).write(to: root.appendingPathComponent("Private.p12"))
        try Data("hidden".utf8).write(to: root.appendingPathComponent(".hidden.ipa"))
        let outsideIPA = outside.appendingPathComponent("External.ipa")
        try Data("outside".utf8).write(to: outsideIPA)
        try fileManager.createSymbolicLink(
            atPath: root.appendingPathComponent("Linked.ipa").path,
            withDestinationPath: outsideIPA.path
        )

        let data = try TransferHubServer.repositoryFileCatalog(rootDirectory: root, fileManager: fileManager)
        let response = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let files = try XCTUnwrap(response["files"] as? [[String: Any]])
        let ipa = try XCTUnwrap(files.first)

        XCTAssertEqual(files.count, 1)
        XCTAssertEqual(ipa["name"] as? String, "Example App.ipa")
        XCTAssertEqual(ipa["path"] as? String, "/Example%20App.ipa")
        XCTAssertEqual(ipa["size"] as? Int, 3)
        XCTAssertEqual(response["authenticationRequired"] as? Bool, false)

        let protectedData = try TransferHubServer.repositoryFileCatalog(
            rootDirectory: root,
            fileManager: fileManager,
            authenticationRequired: true
        )
        let protectedResponse = try XCTUnwrap(JSONSerialization.jsonObject(with: protectedData) as? [String: Any])
        XCTAssertEqual(protectedResponse["authenticationRequired"] as? Bool, true)
    }

    func testRepositoryBuilderFeedShapeIsAcceptedBySourceParser() throws {
        let data = try JSONSerialization.data(withJSONObject: [
            "name": "Local Repo",
            "apps": [[
                "name": "Example App",
                "bundleIdentifier": "com.example.app",
                "version": "1.0",
                "downloadURL": "http://192.168.1.10:1234/Example%20App.ipa"
            ]]
        ])
        let sourceURL = try XCTUnwrap(URL(string: "http://192.168.1.10:1234/app-source.json"))
        let parsed = try SourceFeedParser().parse(data, sourceURL: sourceURL)

        XCTAssertEqual(parsed.source.name, "Local Repo")
        XCTAssertEqual(parsed.apps.first?.name, "Example App")
        XCTAssertEqual(parsed.apps.first?.bundleIdentifier, "com.example.app")
        XCTAssertEqual(parsed.apps.first?.version, "1.0")
        XCTAssertEqual(parsed.apps.first?.downloadURL?.absoluteString, "http://192.168.1.10:1234/Example%20App.ipa")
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

        let protectedAPIRequest = HTTPRequestHead(method: "GET", target: "/api/certificate", headers: [:])
        let protectedUploadRequest = HTTPRequestHead(method: "PUT", target: "/upload?filename=app.ipa", headers: [:])

        XCTAssertFalse(TransferAuthentication.isAuthorized(rootRequest, credentials: credentials))
        XCTAssertFalse(TransferAuthentication.isAuthorized(protectedAPIRequest, credentials: credentials))
        XCTAssertFalse(TransferAuthentication.isAuthorized(protectedUploadRequest, credentials: credentials))
        XCTAssertTrue(TransferAuthentication.isAuthorized(authorizedRequest, credentials: credentials))
        XCTAssertFalse(TransferAuthentication.isAuthorized(rejectedRequest, credentials: credentials))
        XCTAssertTrue(TransferAuthentication.isAuthorized(rootRequest, credentials: nil))
    }

    func testOnlyEnabledRootGETBypassesWebDAVAuthentication() {
        let rootGET = HTTPRequestHead(method: "GET", target: "/", headers: [:])
        let rootHEAD = HTTPRequestHead(method: "HEAD", target: "/", headers: [:])
        let portalEnabled = true

        XCTAssertTrue(WebDAVTransferServer.isPublicPortalRequest(
            rootGET,
            relativePath: "",
            enabled: portalEnabled
        ))
        XCTAssertFalse(WebDAVTransferServer.isPublicPortalRequest(
            rootGET,
            relativePath: "",
            enabled: false
        ))
        XCTAssertFalse(WebDAVTransferServer.isPublicPortalRequest(
            rootHEAD,
            relativePath: "",
            enabled: portalEnabled
        ))
        XCTAssertFalse(WebDAVTransferServer.isPublicPortalRequest(
            rootGET,
            relativePath: "app.ipa",
            enabled: portalEnabled
        ))
    }

    func testWebDAVPortalEscapesFileNamesInTextAndLinks() {
        let portal = WebDAVPortal.render(files: ["<svg onload=\"alert(1)\">&bad.ipa"])

        XCTAssertFalse(portal.contains("<svg"))
        XCTAssertTrue(portal.contains("&lt;svg onload=&quot;alert(1)&quot;&gt;&amp;bad.ipa"))
        XCTAssertTrue(portal.contains("href=\"/%3Csvg%20onload%3D%22alert%281%29%22%3E%26bad.ipa\""))
    }

    func testTransferPathGuardRejectsTraversalAndEscapes() throws {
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
