// Copyright (c) KagiStore. All rights reserved.

import CryptoKit
import Foundation
import KagiFoundation
import XCTest
@testable import KagiStoreNetwork

final class PairingAndInstallationTests: XCTestCase {
    func testHTTPByteRangeParsingProducesInclusiveHTTPOffsets() {
        XCTAssertEqual(
            LocalHTTPByteRange.parseContentRange("bytes 2-5/10", statusCode: 206, expectedTotalLength: 10),
            2..<6
        )
        XCTAssertNil(
            LocalHTTPByteRange.parseContentRange("bytes 2-5/10", statusCode: 200, expectedTotalLength: 10)
        )
        XCTAssertNil(
            LocalHTTPByteRange.parseContentRange("bytes 2-10/10", statusCode: 206, expectedTotalLength: 10)
        )
        XCTAssertEqual(LocalHTTPByteRange.parse(nil, totalLength: 10), .absent)
        XCTAssertEqual(LocalHTTPByteRange.parse("bytes=2-5", totalLength: 10), .range(2..<6))
        XCTAssertEqual(LocalHTTPByteRange.parse("bytes=7-", totalLength: 10), .range(7..<10))
        XCTAssertEqual(LocalHTTPByteRange.parse("bytes=-3", totalLength: 10), .range(7..<10))
        XCTAssertEqual(LocalHTTPByteRange.parse("bytes=8-99", totalLength: 10), .range(8..<10))
        XCTAssertEqual(LocalHTTPByteRange.parse("bytes=10-", totalLength: 10), .unsatisfiable)
        XCTAssertEqual(LocalHTTPByteRange.parse("bytes=0-1,4-5", totalLength: 10), .unsatisfiable)
    }

    func testManifestIncludesPackageAndMetadataAssets() throws {
        let metadata = LocalInstallManifestMetadata(
            bundleIdentifier: "example.application",
            displayName: "Example App",
            version: "4.2"
        )
        let ipaURL = try XCTUnwrap(URL(string: "https://device.example.test/app.ipa"))
        let iconURL = try XCTUnwrap(URL(string: "https://device.example.test/icon.png"))
        let data = try LocalInstallManifest.data(metadata: metadata, ipaURL: ipaURL, iconURL: iconURL)
        let plist = try XCTUnwrap(try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any])
        let items = try XCTUnwrap(plist["items"] as? [[String: Any]])
        let firstItem = try XCTUnwrap(items.first)
        let metadataDictionary = try XCTUnwrap(firstItem["metadata"] as? [String: String])
        let assets = try XCTUnwrap(firstItem["assets"] as? [[String: String]])

        XCTAssertEqual(metadataDictionary["bundle-identifier"], metadata.bundleIdentifier)
        XCTAssertEqual(metadataDictionary["bundle-version"], metadata.version)
        XCTAssertEqual(metadataDictionary["title"], metadata.displayName)
        XCTAssertEqual(assets.count, 3)
        XCTAssertTrue(assets.contains { $0["kind"] == "software-package" && $0["url"] == ipaURL.absoluteString })
    }

    func testManifestRejectsNonHTTPSAssetsAndCredentialBearingURLs() throws {
        let metadata = LocalInstallManifestMetadata(bundleIdentifier: "example.application", displayName: "Example", version: "1")
        let fileURL = URL(fileURLWithPath: "/tmp/app.ipa")
        let credentialURL = try XCTUnwrap(URL(string: "https://user:secret@example.test/app.ipa"))
        XCTAssertThrowsError(try LocalInstallManifest.propertyList(metadata: metadata, ipaURL: fileURL))
        XCTAssertThrowsError(try LocalInstallManifest.propertyList(metadata: metadata, ipaURL: credentialURL))
        XCTAssertThrowsError(try LocalInstallManifest.installationURL(for: credentialURL))
    }

    func testBuildsItmsServicesInstallationURLForHTTPSManifest() throws {
        let manifestURL = try XCTUnwrap(URL(string: "https://device.example.test/manifest.plist"))
        let installationURL = try LocalInstallManifest.installationURL(for: manifestURL)
        let components = try XCTUnwrap(URLComponents(url: installationURL, resolvingAgainstBaseURL: false))

        XCTAssertEqual(components.scheme, "itms-services")
        XCTAssertEqual(components.queryItems?.first(where: { $0.name == "action" })?.value, "download-manifest")
        XCTAssertEqual(components.queryItems?.first(where: { $0.name == "url" })?.value, manifestURL.absoluteString)
    }

    func testCreatesExternalManifestSessionWithoutLocalServer() throws {
        let manifestURL = try XCTUnwrap(URL(string: "https://cdn.example.test/manifest.plist"))
        let session = try LocalInstallManifest.externalSession(for: manifestURL)

        XCTAssertNil(session.serverURL)
        XCTAssertEqual(session.manifestURL, manifestURL)
        XCTAssertEqual(
            URLComponents(url: session.installationURL, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "url" })?.value,
            manifestURL.absoluteString
        )
    }

    func testInstallerUsesExplicitExternalManifestFallbackWithoutStagingIPA() async throws {
        let installer = LocalHTTPSInstaller()
        let manifestURL = try XCTUnwrap(URL(string: "https://cdn.example.test/manifest.plist"))
        let missingIPA = URL(fileURLWithPath: "/not-present/signed.ipa")
        let session = try await installer.start(
            ipaURL: missingIPA,
            metadata: LocalInstallManifestMetadata(
                bundleIdentifier: "example.application",
                displayName: "Example",
                version: "1.0"
            ),
            advertisedHost: "localhost",
            customEntitlementsAvailable: false,
            externalManifestURL: manifestURL
        )

        XCTAssertNil(session.serverURL)
        XCTAssertEqual(session.manifestURL, manifestURL)
        let state = await installer.currentState()
        XCTAssertEqual(state, .externalManifest(
            manifestURL: manifestURL,
            installationURL: session.installationURL
        ))
    }

    func testValidatesLockdownPairingFile() throws {
        let pairing: [String: Any] = [
            "HostID": "host-id",
            "SystemBUID": "system-id",
            "HostCertificate": Data([1, 2, 3]),
            "HostPrivateKey": Data([4, 5, 6]),
            "DeviceID": "device-id"
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: pairing, format: .xml, options: 0)
        let record = try PairingFileValidator.validate(data)

        XCTAssertEqual(record.format, .lockdown)
        XCTAssertEqual(record.deviceIdentifier, "device-id")
        XCTAssertEqual(record.data, data)
    }

    func testLockdownPairingRecordExtractsDeviceMetadata() throws {
        let expectedUDID = "12345678-0123456789ABCDEF"
        let pairing: [String: Any] = [
            "HostID": "host-id",
            "SystemBUID": "system-id",
            "HostCertificate": Data([1]),
            "HostPrivateKey": Data([2]),
            "UniqueDeviceID": expectedUDID,
            "DeviceName": "Test iPhone",
            "ProductType": "iPhone17,1",
            "ProductVersion": "18.2"
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: pairing, format: .xml, options: 0)
        let metadata = try XCTUnwrap(PairingFileValidator.validate(data).deviceMetadata)

        XCTAssertEqual(metadata.udid, expectedUDID)
        XCTAssertEqual(metadata.name, "Test iPhone")
        XCTAssertEqual(metadata.model, "iPhone17,1")
        XCTAssertEqual(metadata.operatingSystemVersion, "18.2")
    }

    func testClassicPairingRecordExtractsUniqueDeviceIDAndUDIDAliases() throws {
        for (key, expected) in [
            ("UniqueDeviceID", "12345678-0123456789ABCDEF"),
            ("UDID", "12345678-0123456789ABCDEF")
        ] {
            let pairing: [String: Any] = [
                "HostID": "host-id",
                "SystemBUID": "system-id",
                "HostCertificate": Data([1]),
                "HostPrivateKey": Data([2]),
                key: expected
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: pairing, format: .xml, options: 0)
            XCTAssertEqual(try PairingFileValidator.validate(data).deviceIdentifier, expected)
        }
    }

    func testValidatesAndExtractsRemotePairingIdentity() throws {
        let key = Curve25519.Signing.PrivateKey()
        let pairing: [String: Any] = [
            "public_key": key.publicKey.rawRepresentation,
            "private_key": key.rawRepresentation,
            "identifier": "host-identifier",
            "alt_irk": Data(repeating: 3, count: 16),
            "peer_udid": "device-identifier"
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: pairing, format: .xml, options: 0)
        let record = try PairingFileValidator.validate(data)
        let identity = try PairingFileValidator.remotePairingIdentity(from: record)

        XCTAssertEqual(record.format, .remotePairing)
        XCTAssertEqual(record.deviceIdentifier, "device-identifier")
        XCTAssertEqual(record.deviceMetadata?.udid, "device-identifier")
        XCTAssertEqual(identity.identifier, "host-identifier")
        XCTAssertEqual(identity.publicKey, key.publicKey.rawRepresentation)
        XCTAssertEqual(identity.privateKey, key.rawRepresentation)
        XCTAssertEqual(identity.altIRK, Data(repeating: 3, count: 16))
        XCTAssertEqual(identity.peerUDID, "device-identifier")
    }

    func testRejectsMalformedPairingRecord() throws {
        let pairing: [String: Any] = ["HostID": "host-id", "SystemBUID": "system-id"]
        let data = try PropertyListSerialization.data(fromPropertyList: pairing, format: .xml, options: 0)
        XCTAssertThrowsError(try PairingFileValidator.validate(data))
    }

    func testTransportSelectionRoutesRemotePairingRecordsToRemoteSessions() throws {
        let key = Curve25519.Signing.PrivateKey()
        let pairing: [String: Any] = [
            "public_key": key.publicKey.rawRepresentation,
            "private_key": key.rawRepresentation,
            "identifier": "host-identifier"
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: pairing, format: .xml, options: 0)
        let record = try PairingFileValidator.validate(data)

        XCTAssertEqual(try PairingTransportSelector.select(for: record, targetOSVersion: "26.0"), .remotePairing)
    }

    func testClassicJITTransportExplainsMissingRemotePairingProvider() async throws {
        let key = Curve25519.Signing.PrivateKey()
        let pairing: [String: Any] = [
            "public_key": key.publicKey.rawRepresentation,
            "private_key": key.rawRepresentation,
            "identifier": "host-identifier"
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: pairing, format: .xml, options: 0)
        let record = try PairingFileValidator.validate(data)

        do {
            try await LockdownJITTransport().startDebugServer(
                bundleIdentifier: "com.example.app",
                pairingRecord: record,
                host: "127.0.0.1"
            )
            XCTFail("The classic JIT transport cannot run a Remote Pairing record.")
        } catch let error as LockdownJITTransport.JITTransportError {
            XCTAssertEqual(error, .remotePairingUnavailable)
        }
    }

    func testRemotePairingRecordAllowsOptionalAltIRK() throws {
        let key = Curve25519.Signing.PrivateKey()
        let pairing: [String: Any] = [
            "public_key": key.publicKey.rawRepresentation,
            "private_key": key.rawRepresentation,
            "identifier": "host-identifier"
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: pairing, format: .xml, options: 0)
        let record = try PairingFileValidator.validate(data)
        let identity = try PairingFileValidator.remotePairingIdentity(from: record)

        XCTAssertEqual(record.format, .remotePairing)
        XCTAssertNil(identity.altIRK)
    }

    func testRejectsMalformedRemotePairingKeyMaterial() throws {
        let pairing: [String: Any] = [
            "public_key": Data([1, 2]),
            "private_key": Data(repeating: 2, count: 32),
            "identifier": "host-identifier",
            "alt_irk": Data(repeating: 3, count: 16)
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: pairing, format: .xml, options: 0)
        XCTAssertThrowsError(try PairingFileValidator.validate(data))
    }

    func testRejectsMalformedOptionalRemotePairingAltIRK() throws {
        let key = Curve25519.Signing.PrivateKey()
        let pairing: [String: Any] = [
            "public_key": key.publicKey.rawRepresentation,
            "private_key": key.rawRepresentation,
            "identifier": "host-identifier",
            "alt_irk": Data([1, 2, 3])
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: pairing, format: .xml, options: 0)
        XCTAssertThrowsError(try PairingFileValidator.validate(data))
    }

    func testPairingStoreReadsValidatedRecordsWithAFileSizeBound() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KagiStore-PairingStore-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PairingFileStore(directory: directory)
        let pairing: [String: Any] = [
            "HostID": "host-id",
            "SystemBUID": "system-id",
            "HostCertificate": Data([1, 2, 3]),
            "HostPrivateKey": Data([4, 5, 6])
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: pairing, format: .xml, options: 0)
        let fileURL = try await store.importFile(data)

        let record = try await store.readRecord(from: fileURL)

        XCTAssertEqual(record.format, .lockdown)
        XCTAssertEqual(record.data, data)
    }

    func testProfileServicePostExtractsUDIDFromNestedApplePayload() throws {
        let plist: [String: Any] = [
            "REQUEST_TYPE": "GetProfile",
            "DEVICE_ATTRIBUTES": ["UDID": "00000000-1111111122222222"]
        ]
        let body = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        XCTAssertEqual(UDIDEnrollmentPayloadParser.udid(from: body), "00000000-1111111122222222")
    }

    func testProfileServicePostRejectsMissingOrMalformedUDID() throws {
        let missing = try PropertyListSerialization.data(
            fromPropertyList: ["DEVICE_ATTRIBUTES": ["PRODUCT": "iPhone"]], format: .xml, options: 0
        )
        let malformed = try PropertyListSerialization.data(
            fromPropertyList: ["UDID": "not-a-device-id"], format: .xml, options: 0
        )
        XCTAssertNil(UDIDEnrollmentPayloadParser.udid(from: missing))
        XCTAssertNil(UDIDEnrollmentPayloadParser.udid(from: malformed))
    }

    func testRoutesValidatedUDIDCallbackAndRejectsMalformedValues() throws {
        let router = URLSchemeRouter(applicationScheme: "kagistore")
        let callback = try XCTUnwrap(URL(string: "kagistore://udid?udid=000081300011223344556677"))
        XCTAssertEqual(router.route(for: callback), .captureUDID("00008130-0011223344556677"))

        let malformed = try XCTUnwrap(URL(string: "kagistore://udid?value=not-a-udid"))
        XCTAssertNil(router.route(for: malformed))
        let missing = try XCTUnwrap(URL(string: "kagistore://udid"))
        XCTAssertNil(router.route(for: missing))
    }

    func testRoutesKagiStoreInstallAndPairingLinks() throws {
        let router = URLSchemeRouter(applicationScheme: "kagistore")
        let installURL = try XCTUnwrap(URL(string: "kagistore://install?url=https%3A%2F%2Fexample.test%2Fapp.ipa"))
        XCTAssertEqual(router.route(for: installURL), .installIPA(try XCTUnwrap(URL(string: "https://example.test/app.ipa"))))

        let encoded = Data("pairing".utf8).base64EncodedString()
        let pairingURL = try XCTUnwrap(URL(string: "kagistore://pairingFile?data=\(encoded)"))
        XCTAssertEqual(router.route(for: pairingURL), .importPairingFile(Data("pairing".utf8)))
    }

    func testExpiryRenewalLinksRouteToOneAppOrAllExpiringProfiles() throws {
        let router = URLSchemeRouter(applicationScheme: "custom-brand")
        let specific = try XCTUnwrap(URL(string: "custom-brand://renew?bundleid=com.example.app"))
        let all = try XCTUnwrap(URL(string: "custom-brand://renew"))

        XCTAssertEqual(router.route(for: specific), .renewApp(bundleIdentifier: "com.example.app"))
        XCTAssertEqual(router.route(for: all), .renewExpiringProfiles)
        XCTAssertNil(router.route(for: try XCTUnwrap(URL(string: "custom-brand://renew?bundleid=not-valid"))))
    }

    func testPasswordProtectedCertificateHandoffUsesConfiguredScheme() throws {
        let archive = Data("encrypted identity".utf8)
        let link = try AppContainerBridge.certificateHandoffURL(
            data: archive,
            password: "handoff secret",
            applicationScheme: "custom-brand"
        )
        let router = URLSchemeRouter(applicationScheme: "custom-brand")
        let components = try XCTUnwrap(URLComponents(url: link, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.queryItems?.map(\.name), ["handoff"])
        XCTAssertFalse(link.absoluteString.contains("handoff secret"))
        XCTAssertFalse(link.absoluteString.contains(archive.base64EncodedString()))
        let route = router.route(for: link)
        XCTAssertEqual(route, .importCertificateHandoff(archive, password: "handoff secret"))
        XCTAssertNil(router.route(for: link), "A certificate handoff token must be consumed only once.")
    }

    func testRoutesLocalPairingTIPAAndCertificateBundleImports() throws {
        let router = URLSchemeRouter(applicationScheme: "kagistore")
        let pairingURL = URL(fileURLWithPath: "/tmp/device.rppairing")
        let tipaURL = URL(fileURLWithPath: "/tmp/app.tipa")
        let certificateBundleURL = URL(fileURLWithPath: "/tmp/identity.bscert")

        XCTAssertEqual(router.route(for: pairingURL), .importPairingFileFromURL(pairingURL))
        XCTAssertEqual(router.route(for: tipaURL), .installIPA(tipaURL))
        XCTAssertEqual(
            router.route(for: certificateBundleURL),
            .importCertificateBundleFromURL(certificateBundleURL)
        )
    }

    func testCertificateBundleHandoffRequiresBSCertFile() throws {
        let router = URLSchemeRouter(applicationScheme: "kagistore")
        let valid = try XCTUnwrap(URL(string: "kagistore://certificatebundle?url=https%3A%2F%2Fexample.test%2Fidentity.bscert"))
        let invalid = try XCTUnwrap(URL(string: "kagistore://certificatebundle?url=https%3A%2F%2Fexample.test%2Fidentity.zip"))

        XCTAssertEqual(
            router.route(for: valid),
            .importCertificateBundleFromURL(try XCTUnwrap(URL(string: "https://example.test/identity.bscert")))
        )
        XCTAssertNil(router.route(for: invalid))
    }

    func testBoundsInlineCredentialPayloadBeforeDecoding() {
        XCTAssertEqual(URLSchemeRouter.decodeBase64URL("QUJD", maximumSize: 3), Data("ABC".utf8))
        XCTAssertNil(URLSchemeRouter.decodeBase64URL("QUJD", maximumSize: 2))
        XCTAssertNil(URLSchemeRouter.decodeBase64URL("Q!UJD", maximumSize: 3))
    }

    func testBuildsAppContainerHandoffURL() throws {
        let archiveURL = try XCTUnwrap(URL(string: "https://example.test/app.ipa"))
        let handoff = try AppContainerBridge.handoffURL(for: archiveURL, variant: .second)
        let components = try XCTUnwrap(URLComponents(url: handoff, resolvingAgainstBaseURL: false))

        XCTAssertEqual(components.scheme, "livecontainer2")
        XCTAssertEqual(components.host, "install")
        XCTAssertEqual(components.queryItems?.first(where: { $0.name == "url" })?.value, archiveURL.absoluteString)
    }

    func testJITScriptIsEncodedIntoTheLaunchHandoff() throws {
        let source = "console.log('device');"
        let launchURL = try AppContainerBridge.jitLaunchURL(
            bundleIdentifier: "com.example.tool",
            scriptSource: source
        )
        let components = try XCTUnwrap(URLComponents(url: launchURL, resolvingAgainstBaseURL: false))
        let encoded = try XCTUnwrap(components.queryItems?.first(where: { $0.name == "jit-script" })?.value)
        let normalized = encoded.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let padded = normalized + String(repeating: "=", count: (4 - normalized.count % 4) % 4)
        XCTAssertEqual(String(data: try XCTUnwrap(Data(base64Encoded: padded)), encoding: .utf8), source)
    }

    func testJITlessContainerLaunchOmitsTheJITRequest() throws {
        let launchURL = try AppContainerBridge.launchURL(
            bundleIdentifier: "com.example.tool",
            requiresJIT: false,
            variant: .third
        )
        let components = try XCTUnwrap(URLComponents(url: launchURL, resolvingAgainstBaseURL: false))

        XCTAssertEqual(components.queryItems?.first(where: { $0.name == "bundle-name" })?.value, "com.example.tool")
        XCTAssertNil(components.queryItems?.first(where: { $0.name == "jit" }))
    }
}
