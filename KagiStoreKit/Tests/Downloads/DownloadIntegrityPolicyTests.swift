//
//  DownloadIntegrityPolicyTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest
@testable import KagiStoreKit

final class DownloadIntegrityPolicyTests: XCTestCase {
    private func request(
        checksum: String?,
        provenance: Bool = false,
        channel: String? = nil,
        bundleIdentifier: String? = nil
    ) -> DownloadRequest {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
        return DownloadRequest(
            url: URL(string: "https://example.test/app.ipa")!,
            destination: root.appendingPathComponent("app.ipa"),
            expectedChecksum: checksum,
            sourceProvenance: provenance
                ? LibraryEntry.SourceProvenance(
                    feedID: URL(string: "https://example.test/feed.json")!,
                    appRecordID: "com.example.app", version: "1.0",
                    linkID: "sha256:" + String(repeating: "a", count: 64))
                : nil,
            releaseChannel: channel,
            expectedBundleIdentifier: bundleIdentifier)
    }

    func testSourceBackedRequestWithoutDigestIsRefused() {
        let verdict = DownloadIntegrityPolicy.standard.verdict(
            for: request(checksum: nil, provenance: true))
        guard case .refused(.digestMissing) = verdict else {
            return XCTFail("a source row with no digest must not be admitted")
        }
        XCTAssertFalse(verdict.willBeVerified)
    }

    func testReleaseChannelAloneRequiresADigest() {
        let verdict = DownloadIntegrityPolicy.standard.verdict(
            for: request(checksum: nil, channel: "beta"))
        guard case .refused(.digestMissing) = verdict else {
            return XCTFail("a release channel makes an upstream claim")
        }
    }

    func testPlainUserDownloadProceedsUnverifiedRatherThanFalselyVerified() {
        let verdict = DownloadIntegrityPolicy.standard.verdict(for: request(checksum: nil))
        guard case .admitted(let checksum) = verdict else {
            return XCTFail("a direct download may proceed")
        }
        XCTAssertNil(checksum)
        XCTAssertFalse(verdict.willBeVerified)
    }

    func testDigestIsNormalisedToLowercase() {
        let upper = String(repeating: "A", count: 64)
        guard
            case .admitted(let checksum) = DownloadIntegrityPolicy.standard.verdict(
                for: request(checksum: upper))
        else { return XCTFail("an upper-case digest is still a digest") }
        XCTAssertEqual(checksum, String(repeating: "a", count: 64))
    }

    func testWrongLengthIsRefusedEvenForAPlainDownload() {
        guard
            case .refused(.digestMalformed) = DownloadIntegrityPolicy.standard.verdict(
                for: request(checksum: String(repeating: "a", count: 40)))
        else { return XCTFail("a 40-character digest cannot match a SHA-256") }
    }

    func testNonHexadecimalIsRefused() {
        let notHex = String(repeating: "z", count: 64)
        guard
            case .refused(.digestMalformed) = DownloadIntegrityPolicy.standard.verdict(
                for: request(checksum: notHex))
        else { return XCTFail("letters outside a–f are not a SHA-256") }
    }

    func testSurroundingWhitespaceIsToleratedForAValidDigest() {
        let padded = " " + String(repeating: "b", count: 64) + "\n"
        guard
            case .admitted(let checksum) = DownloadIntegrityPolicy.standard.verdict(
                for: request(checksum: padded))
        else { return XCTFail("padded but valid") }
        XCTAssertEqual(checksum, String(repeating: "b", count: 64))
    }

    func testRequirementFollowsProvenanceNotTheCaller() {
        XCTAssertEqual(
            DownloadIntegrityPolicy.requirement(for: request(checksum: nil, provenance: true)),
            .digestRequired)
        XCTAssertEqual(
            DownloadIntegrityPolicy.requirement(
                for: request(checksum: nil, bundleIdentifier: "com.example.app")),
            .digestRequired)
        XCTAssertEqual(
            DownloadIntegrityPolicy.requirement(for: request(checksum: nil)),
            .digestOptional)
    }

    func testEveryRefusalNamesAWayForward() {
        XCTAssertFalse(DownloadIntegrityPolicy.Refusal.digestMissing.remedy.isEmpty)
        XCTAssertFalse(DownloadIntegrityPolicy.Refusal.digestMalformed("short").remedy.isEmpty)
        XCTAssertTrue(
            DownloadIntegrityPolicy.Refusal.digestMalformed("short").remedy.contains("64"))
    }

    func testRefusalDetailNamesTheMissingDigestRatherThanThePackage() {
        XCTAssertTrue(DownloadIntegrityPolicy.Refusal.digestMissing.detail.contains("SHA-256"))
        XCTAssertTrue(
            DownloadIntegrityPolicy.Refusal.digestMalformed("short").detail.contains("SHA-256"))
    }
}
