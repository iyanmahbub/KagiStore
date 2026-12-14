// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Signing
import XCTest

final class StandaloneCodeDirectoryTests: XCTestCase {
    func testPageHashesAndSpecialSlotDigests() throws {
        let builder = StandaloneCodeDirectory()
        let payload = Data(repeating: 0x41, count: 4_100)
        let info = Data("plist".utf8)
        let requirements = Data("requirements".utf8)
        let entitlements = Data("entitlements".utf8)
        let result = try builder.generate(
            executable: payload,
            identifier: "org.example.test",
            specialSlotContents: [1: info, 2: requirements, 5: entitlements]
        )
        XCTAssertEqual(try XCTUnwrap(result.bytes.readBE32(at: 24)), 5)
        XCTAssertEqual(try XCTUnwrap(result.bytes.readBE32(at: 28)), 2)
        let hashOffset = Int(try XCTUnwrap(result.bytes.readBE32(at: 16)))
        XCTAssertEqual(try XCTUnwrap(result.bytes.safeSlice((hashOffset - 32)..<hashOffset)), try NativeCodeSigner().sha256(info))
        XCTAssertEqual(try XCTUnwrap(result.bytes.safeSlice((hashOffset - 64)..<(hashOffset - 32))), try NativeCodeSigner().sha256(requirements))
        XCTAssertEqual(try XCTUnwrap(result.bytes.safeSlice((hashOffset - 160)..<(hashOffset - 128))), try NativeCodeSigner().sha256(entitlements))
        XCTAssertEqual(try XCTUnwrap(result.bytes.safeSlice(hashOffset..<(hashOffset + 32))), try NativeCodeSigner().sha256(Data(payload.prefix(4_096))))
        XCTAssertEqual(try XCTUnwrap(result.bytes.safeSlice((hashOffset + 32)..<(hashOffset + 64))), try NativeCodeSigner().sha256(payload.suffix(4)))
    }

    func testGenerateAcceptsExecutableDataWithNonzeroStartIndex() throws {
        let backing = Data([0xFF] + (0..<4_100).map { UInt8($0 % 251) } + [0xEE])
        let executable = backing[1..<(backing.endIndex - 1)]
        XCTAssertEqual(executable.startIndex, 1)

        let builder = StandaloneCodeDirectory()
        let sliced = try builder.generate(executable: executable, identifier: "org.example.sliced")
        let normalized = try builder.generate(executable: Data(executable), identifier: "org.example.sliced")

        XCTAssertEqual(sliced, normalized)
    }

    func testSuperBlobLayoutBoundsAndCorruption() throws {
        let builder = StandaloneCodeDirectory()
        let directory = try builder.generate(executable: Data("code".utf8), identifier: "org.example").bytes
        let requirements = Data([0xFA, 0xDE, 0x0C, 0x01, 0x00, 0x00, 0x00, 0x08])
        var blob = try builder.assembleSuperBlob(codeDirectory: directory, requirements: requirements)
        try StandaloneCodeDirectory.validateSuperBlob(blob)
        XCTAssertEqual(blob.readBE32(at: 0), 0xfade0cc0)
        XCTAssertEqual(blob.readBE32(at: 8), 2)
        blob[16] = 0xff
        XCTAssertThrowsError(try StandaloneCodeDirectory.validateSuperBlob(blob))
    }

    func testCDHashIsDeterministicAndVerified() throws {
        let builder = StandaloneCodeDirectory()
        let first = try builder.generate(executable: Data("stable".utf8), identifier: "org.example")
        let second = try builder.generate(executable: Data("stable".utf8), identifier: "org.example")
        XCTAssertEqual(first, second)
        let superBlob = try builder.assembleSuperBlob(codeDirectory: first.bytes)
        try StandaloneCodeDirectory.validateSuperBlob(superBlob, expectedCDHash: first.cdHash)
        XCTAssertThrowsError(try StandaloneCodeDirectory.validateSuperBlob(superBlob, expectedCDHash: Data(repeating: 0, count: 20)))
    }

    func testShortcutValidationExpiryAndStatusFormatting() throws {
        let coordinator = ShortcutActionCoordinator()
        let allowedURL = try XCTUnwrap(URL(string: "https://example.com/app.ipa"))
        XCTAssertEqual(try coordinator.validatedIPAURL(allowedURL).scheme, "https")
        for value in ["http://example.com/app.ipa", "file:///tmp/app.ipa", "ftp://example.com/app.ipa"] {
            let url = try XCTUnwrap(URL(string: value))
            XCTAssertThrowsError(try coordinator.validatedIPAURL(url))
        }
        let now = Date(timeIntervalSince1970: 10_000)
        XCTAssertEqual(coordinator.daysRemaining(until: now.addingTimeInterval(86_401), now: now), 2)
        XCTAssertEqual(coordinator.appStatus(bundleIdentifier: "org.demo", expirationDate: nil, isDeactivated: true, now: now),
                       "org.demo — expiry unavailable — deactivated")
    }
}

private extension Data {
    func readBE32(at offset: Int) -> UInt32? {
        let bytes = [UInt8](self)
        guard offset >= 0, offset <= bytes.count - 4 else { return nil }
        return (UInt32(bytes[offset]) << 24) | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8) | UInt32(bytes[offset + 3])
    }

    func safeSlice(_ range: Range<Int>) -> Data? {
        let bytes = [UInt8](self)
        guard range.lowerBound >= 0, range.upperBound >= range.lowerBound,
              range.upperBound <= bytes.count else { return nil }
        return Data(bytes[range])
    }
}
