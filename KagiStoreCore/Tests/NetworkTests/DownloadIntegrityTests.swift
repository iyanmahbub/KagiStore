// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import KagiStoreNetwork

final class DownloadIntegrityTests: XCTestCase {
    func testNormalizesPrefixedSHA256Values() {
        let digest = String(repeating: "a", count: 64)
        XCTAssertEqual(DownloadIntegrity.normalizedSHA256(" SHA256:\(digest) "), digest)
        XCTAssertNil(DownloadIntegrity.normalizedSHA256("not-a-digest"))
    }

    func testVerifiesDownloadedFileAndRejectsMismatch() async throws {
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("download-integrity-\(UUID().uuidString)")
        try Data("abc".utf8).write(to: fileURL)
        defer { try? FileManager.default.removeItem(at: fileURL) }

        try await DownloadIntegrity.verify(
            expected: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
            fileURL: fileURL
        )
        do {
            try await DownloadIntegrity.verify(expected: String(repeating: "0", count: 64), fileURL: fileURL)
            XCTFail("A mismatched digest must fail verification.")
        } catch is DownloadIntegrityError {
            XCTAssertTrue(true)
        }
    }
}
