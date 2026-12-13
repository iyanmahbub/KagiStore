// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import Storage

final class FileDigestServiceTests: XCTestCase {
    func testStreamingDigestMatchesKnownSHA256AndMD5Values() throws {
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("digest-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: fileURL) }
        try Data("abc".utf8).write(to: fileURL)

        let record = try FileDigestService.digest(at: fileURL, chunkSize: 1)
        XCTAssertEqual(record.byteCount, 3)
        XCTAssertEqual(
            record.sha256,
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
        XCTAssertEqual(record.md5, "900150983cd24fb0d6963f7d28e17f72")
    }
}
