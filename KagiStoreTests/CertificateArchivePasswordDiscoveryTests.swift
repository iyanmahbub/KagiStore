// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import KagiStore

final class CertificateArchivePasswordDiscoveryTests: XCTestCase {
    func testFindsP12PasswordFromNamedSidecar() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let passwordFile = directory.appendingPathComponent("password.txt")
        try Data("  P12 Password: `secret-123`\n".utf8).write(to: passwordFile)
        let unrelated = directory.appendingPathComponent("notes.txt")
        try Data("password: do-not-use-this".utf8).write(to: unrelated)

        XCTAssertEqual(CertificateArchivePasswordDiscovery.discover(in: [unrelated, passwordFile]), "secret-123")
    }

    func testDoesNotTreatUnrelatedTextAsPassword() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let notes = directory.appendingPathComponent("notes.txt")
        try Data("password: ordinary text".utf8).write(to: notes)

        XCTAssertNil(CertificateArchivePasswordDiscovery.discover(in: [notes]))
    }
}
