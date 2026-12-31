//
//  DebPackageMetadataTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//

import XCTest
@testable import KagiStoreKit

final class DebPackageMetadataTests: XCTestCase {
    func testParsesControlFieldsAndMultilineDependencies() throws {
        let metadata = try DebPackageMetadata.parse(
            control: """
                Package: tweak-alpha
                Version: 2:1.4.0-3
                Architecture: iphoneos-arm64
                Depends: ellekit (>= 1.0), libsubstrate | mobilesubstrate
                 , firmware (>= 16.0)
                Pre-Depends: bootstrap
                Conflicts: old-tweak
                Provides: virtual-tweak

                """)
        XCTAssertEqual(metadata.package, "tweak-alpha")
        XCTAssertEqual(metadata.version, "2:1.4.0-3")
        XCTAssertEqual(metadata.architecture, "iphoneos-arm64")
        XCTAssertEqual(metadata.depends.count, 3)
        XCTAssertEqual(metadata.depends[0].alternatives[0].constraint?.relation, .greaterThanOrEqual)
        XCTAssertEqual(metadata.depends[1].alternatives.map(\.package), ["libsubstrate", "mobilesubstrate"])
        XCTAssertEqual(metadata.preDepends.first?.alternatives.first?.package, "bootstrap")
        XCTAssertEqual(metadata.conflicts.first?.alternatives.first?.package, "old-tweak")
        XCTAssertTrue(metadata.provides.contains("virtual-tweak"))
    }

    func testRejectsMalformedControlAndDependencyExpressions() {
        XCTAssertThrowsError(try DebPackageMetadata.parse(control: "Package: no-version"))
        XCTAssertThrowsError(
            try DebPackageMetadata.parse(
                control: """
                    Package: tweak
                    Version: 1
                    Depends: alpha (>=)
                    """))
        XCTAssertThrowsError(
            try DebPackageMetadata.parse(
                control: """
                    Package: ../escape
                    Version: 1
                    """))
    }

    func testRejectsUnsupportedArchitectureAndBuildProfileQualifiers() {
        XCTAssertThrowsError(
            try DebPackageMetadata.parse(
                control: """
                    Package: tweak
                    Version: 1
                    Depends: runtime [linux-any]
                    """))
        XCTAssertThrowsError(
            try DebPackageMetadata.parse(
                control: """
                    Package: tweak
                    Version: 1
                    Depends: runtime <stage1>
                    """))
    }

    func testDebianVersionOrderingHandlesEpochRevisionAndTilde() {
        XCTAssertEqual(DebianVersion.compare("2:1.0-1", "1:99.0-9"), 1)
        XCTAssertEqual(DebianVersion.compare("1.0~beta1", "1.0"), -1)
        XCTAssertEqual(DebianVersion.compare("1.0-2", "1.0-10"), -1)
        XCTAssertEqual(DebianVersion.compare("1.01", "1.1"), 0)
    }

    func testResolverOrdersSelectedDependenciesBeforeDependents() throws {
        let base = try DebPackageMetadata.parse(
            control: """
                Package: base-runtime
                Version: 1.2
                """)
        let tweak = try DebPackageMetadata.parse(
            control: """
                Package: sample-tweak
                Version: 3.0
                Depends: base-runtime (>= 1.1)
                """)
        let result = DebDependencyResolver.resolve([tweak, base])
        XCTAssertTrue(result.canProceed, "\(result.findings)")
        XCTAssertEqual(result.installationOrder, ["base-runtime", "sample-tweak"])
    }

    func testResolverReportsMissingDependenciesAndVersionMismatch() throws {
        let tweak = try DebPackageMetadata.parse(
            control: """
                Package: sample-tweak
                Version: 1
                Depends: runtime (>= 2.0)
                """)
        let runtime = try DebPackageMetadata.parse(
            control: """
                Package: runtime
                Version: 1.9
                """)
        let result = DebDependencyResolver.resolve([tweak, runtime])
        XCTAssertFalse(result.canProceed)
        XCTAssertEqual(result.findings.map(\.kind), [.missingDependency])
    }

    func testResolverRecognizesUnversionedVirtualProvides() throws {
        let provider = try DebPackageMetadata.parse(
            control: """
                Package: runtime-provider
                Version: 1
                Provides: tweak-runtime
                """)
        let consumer = try DebPackageMetadata.parse(
            control: """
                Package: consumer
                Version: 1
                Depends: tweak-runtime
                """)
        let result = DebDependencyResolver.resolve([consumer, provider])
        XCTAssertTrue(result.canProceed, "\(result.findings)")
        XCTAssertEqual(result.installationOrder, ["runtime-provider", "consumer"])
    }

    func testResolverReportsConflictsAndCycles() throws {
        let first = try DebPackageMetadata.parse(
            control: """
                Package: first
                Version: 1
                Depends: second
                Conflicts: third
                """)
        let second = try DebPackageMetadata.parse(
            control: """
                Package: second
                Version: 1
                Depends: first
                """)
        let third = try DebPackageMetadata.parse(
            control: """
                Package: third
                Version: 1
                """)
        let result = DebDependencyResolver.resolve([first, second, third])
        XCTAssertEqual(Set(result.findings.map(\.kind)), [.conflict, .dependencyCycle])
    }
}
