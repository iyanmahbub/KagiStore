//
//  TestFixtures.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest

/// The certificate fixture the signing, archive and CMS tests all sign with.
///
/// The same file reaches the tests by three routes, because the kit's tests are
/// built twice:
///
/// * SwiftPM processes `Tests/Certificates/Fixtures` into a resource bundle and
///   exposes it as `Bundle.module`;
/// * the Xcode project copies the single fixture into the test bundle's root,
///   where `Bundle.module` does not exist at all;
/// * a checkout has the file on disk next to the test sources.
///
/// The accessor is chosen at compile time because only one of the two build
/// systems defines `Bundle.module`; the on-disk location is always tried as
/// well, so a build system that changes how it copies resources is a missing
/// fixture rather than an unresolved symbol. Nothing here skips a test: a
/// fixture that cannot be found fails the case that asked for it, naming every
/// location that was tried.
enum TestFixtures {
    /// The password-protected PKCS#12 fixture, and the password it is sealed with.
    static let pkcs12Name = "modern-pbes2"
    static let pkcs12Password = "test-pass"

    /// Where the fixtures live inside the test target.
    static let certificateSubdirectory = "Certificates/Fixtures"

    /// The URL of the PKCS#12 fixture.
    ///
    /// - Parameter bundle: the bundle of the calling test case, used by the
    ///   Xcode target, which copies the fixture to its bundle root.
    static func pkcs12URL(
        in bundle: Bundle,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> URL {
        var candidates: [URL?] = []

        #if SWIFT_PACKAGE
            candidates.append(
                Bundle.module.url(
                    forResource: pkcs12Name,
                    withExtension: "p12",
                    subdirectory: certificateSubdirectory))
        #endif

        candidates.append(
            bundle.url(forResource: pkcs12Name, withExtension: "p12"))
        candidates.append(
            bundle.url(
                forResource: pkcs12Name,
                withExtension: "p12",
                subdirectory: certificateSubdirectory))
        // The test sources sit beside the fixtures in a checkout.
        candidates.append(
            URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent(certificateSubdirectory)
                .appendingPathComponent("\(pkcs12Name).p12"))

        let existing = candidates.compactMap { $0 }.filter {
            FileManager.default.fileExists(atPath: $0.path)
        }
        guard let found = existing.first else {
            let tried = candidates.compactMap { $0 }.map(\.path).joined(separator: "\n  ")
            XCTFail(
                "The \(pkcs12Name).p12 fixture is missing. Tried:\n  \(tried)",
                file: file, line: line)
            throw FixtureError.missing("\(pkcs12Name).p12")
        }
        return found
    }

    enum FixtureError: Error, CustomStringConvertible {
        case missing(String)

        var description: String {
            switch self {
            case .missing(let name): return "missing fixture: \(name)"
            }
        }
    }
}
