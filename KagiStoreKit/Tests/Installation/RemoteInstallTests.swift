//
//  RemoteInstallTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class RemoteInstallTests: XCTestCase {

    // MARK: - Manifest parsing

    private func manifestData(
        packageURL: String = "https://example.com/KagiStore.ipa",
        bundleIdentifier: String = "app.kagistore.ios",
        version: String = "1.0.0",
        title: String = "KagiStore",
        packageKind: String = "software-package",
        itemCount: Int = 1,
        assetCount: Int = 1
    ) throws -> Data {
        var assets: [[String: Any]] = []
        for _ in 0..<assetCount {
            assets.append(["kind": packageKind, "url": packageURL])
        }
        let item: [String: Any] = [
            "assets": assets,
            "metadata": [
                "bundle-identifier": bundleIdentifier,
                "bundle-version": version,
                "kind": "software",
                "title": title,
            ],
        ]
        return try PropertyListSerialization.data(
            fromPropertyList: ["items": Array(repeating: item, count: itemCount)],
            format: .xml, options: 0)
    }

    func testParsesAWellFormedManifest() throws {
        let document = try OTAManifest.Document.parse(manifestData())
        XCTAssertEqual(document.bundleIdentifier, "app.kagistore.ios")
        XCTAssertEqual(document.versionString, "1.0.0")
        XCTAssertEqual(document.title, "KagiStore")
        XCTAssertEqual(document.packageURL.absoluteString, "https://example.com/KagiStore.ipa")
    }

    func testAcceptsATipaPackage() throws {
        let document = try OTAManifest.Document.parse(
            manifestData(packageURL: "https://example.com/KagiStore.tipa"))
        XCTAssertTrue(document.packageURL.lastPathComponent.hasSuffix(".tipa"))
    }

    func testRefusesAManifestThatPointsAtTheManifest() throws {
        // The exact defect this parser exists to catch: iOS downloads the
        // software-package asset, so a manifest naming itself installs nothing.
        XCTAssertThrowsError(
            try OTAManifest.Document.parse(
                manifestData(packageURL: "https://example.com/manifest.plist"))
        ) { error in
            XCTAssertEqual(
                error as? OTAManifest.Document.ParseError,
                .unsupportedPackageType("manifest.plist"))
        }
    }

    func testRefusesAPlainHTTPPackageURL() throws {
        XCTAssertThrowsError(
            try OTAManifest.Document.parse(
                manifestData(packageURL: "http://example.com/KagiStore.ipa"))
        ) { error in
            guard case .insecurePackageURL = error as? OTAManifest.Document.ParseError else {
                return XCTFail("expected insecurePackageURL, got \(error)")
            }
        }
    }

    func testRefusesCredentialsInsideThePackageURL() throws {
        XCTAssertThrowsError(
            try OTAManifest.Document.parse(
                manifestData(packageURL: "https://user:pass@example.com/KagiStore.ipa")))
    }

    func testRefusesAManifestWithNoPackageAsset() throws {
        XCTAssertEqual(
            try? OTAManifest.Document.parse(manifestData(packageKind: "display-image")),
            nil)
    }

    func testRefusesAmbiguousPackageAssets() throws {
        XCTAssertThrowsError(
            try OTAManifest.Document.parse(manifestData(assetCount: 2))
        ) { error in
            XCTAssertEqual(
                error as? OTAManifest.Document.ParseError, .ambiguousPackageAsset)
        }
    }

    func testRefusesANonBundleIdentifier() throws {
        XCTAssertThrowsError(
            try OTAManifest.Document.parse(manifestData(bundleIdentifier: "KagiStore")))
    }

    func testRefusesAnEmptyVersion() throws {
        XCTAssertThrowsError(try OTAManifest.Document.parse(manifestData(version: "  ")))
    }

    func testRefusesANonPropertyListPayload() {
        XCTAssertThrowsError(
            try OTAManifest.Document.parse(Data("{\"items\":[]}".utf8))
        ) { error in
            XCTAssertEqual(
                error as? OTAManifest.Document.ParseError, .notAPropertyList)
        }
    }

    func testRefusesAnOversizedDocument() {
        let oversized = Data(repeating: 0x20, count: OTAManifest.Document.maximumDocumentSize + 1)
        XCTAssertThrowsError(try OTAManifest.Document.parse(oversized)) { error in
            XCTAssertEqual(error as? OTAManifest.Document.ParseError, .tooLarge)
        }
    }

    func testTitleIsSanitisedForDisplay() throws {
        let document = try OTAManifest.Document.parse(
            manifestData(title: "Kagi\u{0007}Store\n" + String(repeating: "x", count: 200)))
        XCTAssertFalse(document.title.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) })
        XCTAssertLessThanOrEqual(document.title.count, 96)
    }

    func testValidateAcceptsTheMatchingPackage() throws {
        let document = try OTAManifest.Document.parse(manifestData())
        XCTAssertNoThrow(
            try document.validate(against: "app.kagistore.ios", version: "1.0.0"))
    }

    func testValidateRefusesADifferentBundleIdentifier() throws {
        let document = try OTAManifest.Document.parse(manifestData())
        XCTAssertThrowsError(
            try document.validate(against: "app.other.ios", version: "1.0.0")
        ) { error in
            XCTAssertEqual(
                error as? OTAManifest.Document.Mismatch,
                .bundleIdentifier(declared: "app.kagistore.ios", actual: "app.other.ios"))
        }
    }

    func testValidateRefusesADifferentVersion() throws {
        let document = try OTAManifest.Document.parse(manifestData())
        XCTAssertThrowsError(
            try document.validate(against: "app.kagistore.ios", version: "2.0.0")
        ) { error in
            XCTAssertEqual(
                error as? OTAManifest.Document.Mismatch,
                .version(declared: "1.0.0", actual: "2.0.0"))
        }
    }

    func testARoundTripThroughTheManifestWriterParsesBack() throws {
        let written = OTAManifest.make(
            bundleIdentifier: "app.kagistore.ios", title: "KagiStore",
            versionString: "1.0.0",
            packageURL: URL(string: "https://example.com/KagiStore.ipa")!)
        let parsed = try OTAManifest.Document.parse(written.plist())
        XCTAssertEqual(parsed.bundleIdentifier, "app.kagistore.ios")
        XCTAssertEqual(parsed.versionString, "1.0.0")
    }

    // MARK: - Link classification

    func testClassifiesAPackageLink() throws {
        XCTAssertEqual(
            try RemoteInstallLink.classify(
                URL(string: "https://example.com/KagiStore.ipa")!),
            .package(URL(string: "https://example.com/KagiStore.ipa")!))
    }

    func testClassifiesAManifestLink() throws {
        XCTAssertEqual(
            try RemoteInstallLink.classify(
                URL(string: "https://example.com/manifest.plist")!),
            .manifest(URL(string: "https://example.com/manifest.plist")!))
    }

    func testClassificationIgnoresQueryStringsWhenReadingTheExtension() throws {
        guard
            case .package = try RemoteInstallLink.classify(
                URL(string: "https://example.com/KagiStore.ipa?token=1")!)
        else {
            return XCTFail("expected a package link")
        }
    }

    func testRefusesANonHTTPSLink() {
        XCTAssertThrowsError(
            try RemoteInstallLink.classify(URL(string: "http://example.com/a.ipa")!)
        ) { error in
            XCTAssertEqual(error as? RemoteInstallError, .notHTTPS)
        }
    }

    func testRefusesCredentialBearingLinks() {
        XCTAssertThrowsError(
            try RemoteInstallLink.classify(
                URL(string: "https://user:secret@example.com/a.ipa")!)
        ) { error in
            XCTAssertEqual(error as? RemoteInstallError, .containsCredentials)
        }
    }

    func testRefusesAnUnsupportedFileType() {
        XCTAssertThrowsError(
            try RemoteInstallLink.classify(URL(string: "https://example.com/readme.txt")!)
        ) { error in
            XCTAssertEqual(error as? RemoteInstallError, .unsupportedFileType("txt"))
        }
    }

    // MARK: - Plan construction

    func testAPackageLinkCarriesNoDeclaredIdentity() async throws {
        let plan = try await RemoteInstallPlan.make(
            for: .package(URL(string: "https://example.com/KagiStore.ipa")!),
            loader: RemoteManifestLoader { _ in
                XCTFail("a package link must not fetch a manifest")
                return (Data(), 200)
            })
        XCTAssertNil(plan.expectedBundleIdentifier)
        XCTAssertNil(plan.expectedVersion)
        XCTAssertNil(plan.document)
        XCTAssertEqual(plan.displayName, "KagiStore.ipa")
    }

    func testAManifestLinkCarriesTheDeclaredIdentity() async throws {
        let data = try manifestData()
        let plan = try await RemoteInstallPlan.make(
            for: .manifest(URL(string: "https://example.com/manifest.plist")!),
            loader: RemoteManifestLoader { url in
                XCTAssertEqual(url.lastPathComponent, "manifest.plist")
                return (data, 200)
            })
        XCTAssertEqual(plan.packageURL.absoluteString, "https://example.com/KagiStore.ipa")
        XCTAssertEqual(plan.expectedBundleIdentifier, "app.kagistore.ios")
        XCTAssertEqual(plan.expectedVersion, "1.0.0")
        XCTAssertEqual(plan.displayName, "KagiStore")
        XCTAssertNotNil(plan.document)
    }

    func testLoaderRejectsAnHTTPErrorStatus() async {
        let loader = RemoteManifestLoader { _ in
            (
                try PropertyListSerialization.data(
                    fromPropertyList: ["items": []], format: .xml, options: 0), 404
            )
        }
        do {
            _ = try await loader.load(from: URL(string: "https://example.com/m.plist")!)
            XCTFail("a 404 body must not be treated as a manifest")
        } catch {
            XCTAssertEqual(error as? RemoteInstallError, .manifestStatus(404))
        }
    }

    func testLoaderRejectsAnOversizedResponseBeforeParsing() async {
        let loader = RemoteManifestLoader(maximumBytes: 32) { _ in
            (Data(repeating: 0x20, count: 64), 200)
        }
        do {
            _ = try await loader.load(from: URL(string: "https://example.com/m.plist")!)
            XCTFail("expected a size refusal")
        } catch {
            XCTAssertEqual(error as? RemoteInstallError, .manifestTooLarge)
        }
    }

    func testLoaderSurfacesATransportFailureAsUnavailable() async {
        struct Offline: Error {}
        let loader = RemoteManifestLoader { _ in throw Offline() }
        do {
            _ = try await loader.load(from: URL(string: "https://example.com/m.plist")!)
            XCTFail("expected an unavailable error")
        } catch {
            guard case .manifestUnavailable = error as? RemoteInstallError else {
                return XCTFail("expected manifestUnavailable, got \(error)")
            }
        }
    }

    func testLoaderPropagatesAParseFailure() async {
        let loader = RemoteManifestLoader { _ in (Data("not a plist".utf8), 200) }
        do {
            _ = try await loader.load(from: URL(string: "https://example.com/m.plist")!)
            XCTFail("expected a parse failure")
        } catch {
            XCTAssertEqual(
                error as? OTAManifest.Document.ParseError, .notAPropertyList)
        }
    }

    func testEveryRefusalHasAUserFacingMessage() {
        let errors: [RemoteInstallError] = [
            .notHTTPS, .containsCredentials, .unsupportedFileType("zip"),
            .manifestUnavailable("offline"), .manifestStatus(500), .manifestTooLarge,
        ]
        for error in errors {
            XCTAssertFalse(error.message.isEmpty, "\(error) has no message")
        }
    }
}
