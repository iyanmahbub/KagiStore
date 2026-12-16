// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation
import KagiStoreNetwork
import Security
import XCTest
@testable import Signing

/// End-to-end protocol checks for the real loopback servers and wire encoders.
/// Existing focused tests retain broader malformed-input coverage; this suite verifies that
/// higher-level requests still agree with those production APIs.
@MainActor
final class LocalServiceE2ETests: XCTestCase {
    func testLiveWebDAVOptionsPropfindPutGetDeleteAndBasicAuthentication() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiStore-WebDAV-E2E-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("seed".utf8).write(to: root.appendingPathComponent("Seed.ipa"))

        let credentials = TransferCredentials(username: "e2e-user", password: "e2e-pass")
        let server = WebDAVTransferServer(
            rootDirectory: root,
            configuration: .init(credentials: credentials, allowBrowserPortal: false)
        )
        let advertisedURL = try await server.start()
        defer { Task { await server.stop() } }
        var components = try XCTUnwrap(URLComponents(url: advertisedURL, resolvingAgainstBaseURL: false))
        // The server binds to all interfaces. Use loopback so this test needs no LAN setup.
        components.host = "127.0.0.1"
        let baseURL = try XCTUnwrap(components.url)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }

        let unauthorized = try await sendWebDAVRequest(
            session: session,
            baseURL: baseURL,
            method: "OPTIONS",
            path: "/",
            authenticated: false
        )
        XCTAssertEqual(unauthorized.response.statusCode, 401)

        let options = try await sendWebDAVRequest(
            session: session,
            baseURL: baseURL,
            method: "OPTIONS",
            path: "/"
        )
        XCTAssertEqual(options.response.statusCode, 200)
        XCTAssertEqual(options.response.value(forHTTPHeaderField: "DAV"), WebDAVTransferServer.davCapabilities)
        XCTAssertTrue(options.response.value(forHTTPHeaderField: "Allow")?.contains("PROPFIND") == true)

        let propfind = try await sendWebDAVRequest(
            session: session,
            baseURL: baseURL,
            method: "PROPFIND",
            path: "/",
            headers: ["Depth": "1"]
        )
        XCTAssertEqual(propfind.response.statusCode, 207)
        XCTAssertTrue(String(decoding: propfind.data, as: UTF8.self).contains("Seed.ipa"))

        let uploaded = Data("verified ipa fixture".utf8)
        let put = try await sendWebDAVRequest(
            session: session,
            baseURL: baseURL,
            method: "PUT",
            path: "/Uploaded.ipa",
            body: uploaded
        )
        XCTAssertEqual(put.response.statusCode, 201)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("Uploaded.ipa")), uploaded)

        let get = try await sendWebDAVRequest(
            session: session,
            baseURL: baseURL,
            method: "GET",
            path: "/Uploaded.ipa"
        )
        XCTAssertEqual(get.response.statusCode, 200)
        XCTAssertEqual(get.data, uploaded)

        let delete = try await sendWebDAVRequest(
            session: session,
            baseURL: baseURL,
            method: "DELETE",
            path: "/Uploaded.ipa"
        )
        XCTAssertEqual(delete.response.statusCode, 204)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Uploaded.ipa").path))
    }

    func testLiveLocalHTTPSInstallerServesManifestAndIPAAndStopsCleanly() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiStore-Local-HTTPS-E2E-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sourceIPA = root.appendingPathComponent("fixture.ipa")
        let packageData = Data("test package bytes".utf8)
        try packageData.write(to: sourceIPA)

        let installer = LocalHTTPSInstaller()
        let installSession = try await installer.start(
            ipaURL: sourceIPA,
            metadata: LocalInstallManifestMetadata(
                bundleIdentifier: "org.example.fixture",
                displayName: "Fixture",
                version: "1.0"
            ),
            advertisedHost: "127.0.0.1",
            customEntitlementsAvailable: true
        )
        defer { Task { await installer.stop() } }
        let serverURL = try XCTUnwrap(installSession.serverURL)
        XCTAssertEqual(serverURL.scheme, "https")
        XCTAssertNotNil(serverURL.port)

        let rootData = try LocalHTTPSCertificateAuthority.rootCertificateData()
        let delegate = try TrustingTestTLSDelegate(rootCertificateData: rootData)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 2
        configuration.timeoutIntervalForResource = 5
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        let healthURL = try XCTUnwrap(URL(string: "healthz", relativeTo: serverURL))
        let (healthData, healthResponse) = try await session.data(from: healthURL)
        XCTAssertEqual((healthResponse as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(String(decoding: healthData, as: UTF8.self), "ok\n")

        let (manifestData, manifestResponse) = try await session.data(from: installSession.manifestURL)
        XCTAssertEqual((manifestResponse as? HTTPURLResponse)?.statusCode, 200)
        let manifest = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: manifestData, options: [], format: nil) as? [String: Any]
        )
        XCTAssertNotNil(manifest["items"] as? [[String: Any]])

        let packageURL = try XCTUnwrap(URL(string: "app.ipa", relativeTo: serverURL))
        let (servedPackage, packageResponse) = try await session.data(from: packageURL)
        XCTAssertEqual((packageResponse as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(servedPackage, packageData)

        await installer.stop()
        let stoppedState = await installer.currentState()
        XCTAssertEqual(stoppedState, .stopped)

        do {
            _ = try await session.data(from: installSession.manifestURL)
            XCTFail("A stopped local server must not continue serving the manifest")
        } catch {
            // Expected: the listener was cancelled and its temporary response assets were removed.
        }
    }

    func testLiveUDIDProfileServiceUsesTLSAndRedirectsEnrollmentCallback() async throws {
        let expectedUDID = "00008130-0011223344556677"
        let host = "127.0.0.1"
        let identity = try LocalHTTPSCertificateAuthority.identity(for: host)
        let capture = UDIDCallbackCapture()
        let server = LocalUDIDProfileServer(
            applicationScheme: "exampleapp",
            profileHost: host,
            tlsIdentity: identity,
            applicationName: "Example App",
            applicationBundleIdentifier: "org.example.app"
        ) { value in
            await capture.record(value)
        }
        let profileURL = try await server.start()
        defer { Task { await server.stop() } }

        XCTAssertEqual(profileURL.scheme, "https")
        XCTAssertEqual(profileURL.host, host)
        XCTAssertEqual(profileURL.path, "/udid.mobileconfig")

        let rootData = try LocalHTTPSCertificateAuthority.rootCertificateData()
        let delegate = try TrustingTestTLSDelegate(rootCertificateData: rootData)
        let session = URLSession(
            configuration: .ephemeral,
            delegate: delegate,
            delegateQueue: nil
        )
        defer { session.invalidateAndCancel() }
        let (profileData, profileResponse) = try await session.data(from: profileURL)
        XCTAssertEqual((profileResponse as? HTTPURLResponse)?.statusCode, 200)
        let profile = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: profileData, options: [], format: nil) as? [String: Any]
        )
        let content = try XCTUnwrap(profile["PayloadContent"] as? [String: Any])
        let callbackURL = try XCTUnwrap(URL(string: content["URL"] as? String ?? ""))
        XCTAssertEqual(callbackURL.scheme, "https")
        XCTAssertEqual(callbackURL.host, host)
        XCTAssertEqual(content["DeviceAttributes"] as? [String], ["UDID", "PRODUCT", "VERSION", "SERIAL"])

        var request = URLRequest(url: callbackURL)
        request.httpMethod = "POST"
        request.setValue("application/xml", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(Self.deviceAttributesXML(udid: expectedUDID).utf8)
        let (_, callbackResponse) = try await session.data(for: request)
        let redirect = try XCTUnwrap(callbackResponse as? HTTPURLResponse)
        XCTAssertEqual(redirect.statusCode, 301)
        XCTAssertEqual(redirect.value(forHTTPHeaderField: "Location"), "exampleapp://udid?udid=\(expectedUDID)")

        var capturedUDID = await capture.value()
        for _ in 0..<20 where capturedUDID == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
            capturedUDID = await capture.value()
        }
        XCTAssertEqual(capturedUDID, expectedUDID)
    }

    func testLockdownMisagentProfilePayloadAndAFCPacketHeaderSerialization() throws {
        let profile = Data([0x30, 0x82, 0x01, 0x00, 0xA1, 0x02])
        // AFCDeviceTransport sends this Lockdown service plist to com.apple.misagent.
        let misagentFrame = try LockdownCodec.frame([
            "MessageType": "Install",
            "Profile": profile,
            "ProfileType": "Provisioning"
        ])
        let lengthBytes = [UInt8](misagentFrame.prefix(4))
        let declaredLength = lengthBytes.reduce(UInt32.zero) { ($0 << 8) | UInt32($1) }
        XCTAssertEqual(Int(declaredLength), misagentFrame.count - 4)
        let decoded = try XCTUnwrap(
            PropertyListSerialization.propertyList(
                from: Data(misagentFrame.dropFirst(4)),
                options: [],
                format: nil
            ) as? [String: Any]
        )
        XCTAssertEqual(decoded["MessageType"] as? String, "Install")
        XCTAssertEqual(decoded["Profile"] as? Data, profile)
        XCTAssertEqual(decoded["ProfileType"] as? String, "Provisioning")

        let packet = AFCPacket(
            packetNumber: 41,
            operation: AFCPacketOperation.fileWrite.rawValue,
            payload: profile
        )
        let framedPacket = try AFCPacketCodec.encode(packet)
        XCTAssertEqual(framedPacket.count, AFCPacketCodec.headerLength + profile.count)
        XCTAssertEqual(AFCPacketCodec.headerLength, 40)
        XCTAssertEqual(Data(framedPacket.prefix(8)), Data("CFA6LPAA".utf8))
        XCTAssertEqual(try AFCPacketCodec.decode(framedPacket), packet)
    }

    func testOTAUpdateVerifierAcceptsMatchingSHA256AndRejectsTampering() async throws {
        let package = Data("KagiStore OTA test package".utf8)
        let expectedDigest = Self.sha256(package)
        let downloadURL = try XCTUnwrap(URL(string: "https://updates.example.test/KagiStore.ipa"))
        let temporaryFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiStore-OTA-E2E-\(UUID().uuidString).ipa")
        defer { try? FileManager.default.removeItem(at: temporaryFile) }

        let feed = SelfUpdateManager.ReleaseFeed(
            repository: "https://github.com/iyanmahbub/KagiStore",
            owner: "iyanmahbub",
            version: "9.9.9",
            downloadURL: downloadURL.absoluteString,
            sha256: expectedDigest,
            size: Int64(package.count),
            channel: "stable",
            manifestURL: "https://updates.example.test/manifest.plist"
        )
        let manager = SelfUpdateManager(
            installedVersion: "1.0.0",
            downloadTransport: { request in
                try package.write(to: temporaryFile, options: .atomic)
                let response = URLResponse(
                    url: request.url ?? downloadURL,
                    mimeType: "application/octet-stream",
                    expectedContentLength: package.count,
                    textEncodingName: nil
                )
                return (temporaryFile, response)
            }
        )

        let verifiedDigest = try await manager.verifyDownload(for: feed)
        XCTAssertEqual(verifiedDigest, expectedDigest)
        var tamperedFeed = feed
        tamperedFeed.sha256 = String(repeating: "0", count: 64)
        do {
            _ = try await manager.verifyDownload(for: tamperedFeed)
            XCTFail("The OTA verifier must reject a package whose SHA-256 does not match the feed.")
        } catch let error as SelfUpdateManager.UpdateError {
            XCTAssertEqual(
                error,
                .checksumMismatch(expected: String(repeating: "0", count: 64), actual: expectedDigest)
            )
        }
    }

    private func sendWebDAVRequest(
        session: URLSession,
        baseURL: URL,
        method: String,
        path: String,
        headers: [String: String] = [:],
        body: Data? = nil,
        authenticated: Bool = true
    ) async throws -> (data: Data, response: HTTPURLResponse) {
        var components = try XCTUnwrap(URLComponents(url: baseURL, resolvingAgainstBaseURL: false))
        components.path = path
        var request = URLRequest(url: try XCTUnwrap(components.url))
        request.httpMethod = method
        request.httpBody = body
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        if authenticated {
            let token = Data("e2e-user:e2e-pass".utf8).base64EncodedString()
            request.setValue("Basic \(token)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await session.data(for: request)
        return (data, try XCTUnwrap(response as? HTTPURLResponse))
    }

    private static func deviceAttributesXML(udid: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict>
          <key>CHALLENGE</key><string>e2e-challenge</string>
          <key>DeviceAttributes</key><dict>
            <key>UDID</key><string>\(udid)</string>
            <key>PRODUCT</key><string>iPhone17,1</string>
            <key>VERSION</key><string>18.0</string>
            <key>SERIAL</key><string>F2L000000000</string>
          </dict>
        </dict></plist>
        """
    }

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

private actor UDIDCallbackCapture {
    private var capturedValue: String?

    func record(_ value: String) {
        capturedValue = value
    }

    func value() -> String? {
        capturedValue
    }
}

private final class TrustingTestTLSDelegate: NSObject, URLSessionDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    private let rootCertificate: SecCertificate

    init(rootCertificateData: Data) throws {
        guard let rootCertificate = SecCertificateCreateWithData(nil, rootCertificateData as CFData) else {
            throw NSError(domain: "LocalServiceE2ETests", code: 1)
        }
        self.rootCertificate = rootCertificate
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              SecTrustSetAnchorCertificates(trust, [rootCertificate] as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
              SecTrustEvaluateWithError(trust, nil) else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
