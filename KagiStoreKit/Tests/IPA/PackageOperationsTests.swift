//
//  PackageOperationsTests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import XCTest
@testable import KagiStoreKit

final class PackageOperationsTests: XCTestCase {
    func testManifestBuildsNestedBundleGraphAndFindsDuplicateIdentifiers() throws {
        let url = try makePackage(nested: [
            ("Payload/Demo.app/PlugIns/Share.appex", "com.example.demo", "Share", makeMachO()),
            ("Payload/Demo.app/Frameworks/Demo.framework", "com.example.demo", "Demo", makeMachO(fileType: 6)),
        ])
        defer { try? FileManager.default.removeItem(at: url) }

        let manifest = try PackageAnalysisService.manifest(for: url)

        XCTAssertEqual(manifest.bundles.count, 3)
        XCTAssertTrue(
            manifest.bundles.contains {
                $0.path == "Payload/Demo.app/PlugIns/Share.appex"
                    && $0.parentPath == "Payload/Demo.app"
                    && $0.kind == .appExtension
            })
        XCTAssertTrue(manifest.bundles.contains { $0.kind == .framework })
        XCTAssertTrue(manifest.findings.contains { $0.id.hasPrefix("duplicate-bundle-id-") })
        XCTAssertFalse(manifest.exportJSON.contains("application-identifier-value"))
    }

    func testManifestReportsProfileKeysWithoutTreatingPlainPlistAsAuthenticated() throws {
        let profile = try PropertyListSerialization.data(
            fromPropertyList: [
                "UUID": UUID().uuidString,
                "ExpirationDate": Date(timeIntervalSince1970: 2_000_000_000),
                "Entitlements": ["application-identifier": "TEAM123456.com.example.demo", "get-task-allow": true],
                "ApplicationIdentifierPrefix": ["TEAM123456"],
            ], format: .xml, options: 0)
        let url = try makePackage(profile: profile)
        defer { try? FileManager.default.removeItem(at: url) }

        let manifest = try PackageAnalysisService.manifest(for: url)
        let app = try XCTUnwrap(manifest.bundles.first { $0.kind == .app })

        XCTAssertEqual(app.profileState, .parsed)
        XCTAssertEqual(app.profileSignatureVerified, false)
        XCTAssertTrue(app.entitlementKeys.contains("application-identifier"))
        XCTAssertFalse(manifest.exportJSON.contains("TEAM123456.com.example.demo"))
    }

    func testDependencyGraphResolvesRunpathAndReportsArchitectureMismatch() throws {
        let appExecutable = makeMachO(
            load: "@rpath/libThing.dylib", runPath: "@loader_path/Frameworks")
        let wrongArchitectureLibrary = makeMachO(cpuType: 0x0100_0007, fileType: 6)
        let url = try makePackage(
            executable: appExecutable,
            dylibs: [
                ("Payload/Demo.app/Frameworks/libThing.dylib", wrongArchitectureLibrary)
            ])
        defer { try? FileManager.default.removeItem(at: url) }

        let manifest = try PackageAnalysisService.manifest(for: url)

        XCTAssertTrue(
            manifest.runPaths.contains {
                $0.imagePath == "Payload/Demo.app/Demo" && $0.path == "@loader_path/Frameworks"
            })
        XCTAssertTrue(
            manifest.dependencies.contains {
                $0.loadPath == "@rpath/libThing.dylib"
                    && $0.resolution == .architectureMismatch
                    && $0.resolvedPath == "Payload/Demo.app/Frameworks/libThing.dylib"
            })
    }

    func testExecutablePathResolutionUsesNearestNestedAppBundle() throws {
        let url = try makePackage(
            nested: [
                (
                    "Payload/Demo.app/PlugIns/Share.appex", "com.example.share", "Share",
                    makeMachO(load: "@executable_path/Frameworks/libShare.dylib")
                )
            ],
            dylibs: [
                (
                    "Payload/Demo.app/PlugIns/Share.appex/Frameworks/libShare.dylib",
                    makeMachO(fileType: 6)
                )
            ])
        defer { try? FileManager.default.removeItem(at: url) }

        let manifest = try PackageAnalysisService.manifest(for: url)
        XCTAssertTrue(
            manifest.dependencies.contains {
                $0.sourceImagePath == "Payload/Demo.app/PlugIns/Share.appex/Share"
                    && $0.resolution == .bundled
                    && $0.resolvedPath == "Payload/Demo.app/PlugIns/Share.appex/Frameworks/libShare.dylib"
            })
    }

    func testComparisonSeparatesWholePackageAndInspectedExecutableBytes() throws {
        let leftURL = try makePackage(version: "1.0", resource: "one")
        let rightURL = try makePackage(version: "2.0", resource: "two")
        defer {
            try? FileManager.default.removeItem(at: leftURL)
            try? FileManager.default.removeItem(at: rightURL)
        }
        let inspector = IPAInspectionService()
        let leftReport = try inspector.inspect(leftURL)
        let rightReport = try inspector.inspect(rightURL)
        let leftProvenance = LibraryEntry.SourceProvenance(
            feedID: URL(string: "https://one.example/feed.json")!,
            appRecordID: "com.example.demo", version: "1.0", linkID: "release-a")
        let rightProvenance = LibraryEntry.SourceProvenance(
            feedID: URL(string: "https://user:secret@two.example/feed.json?token=private")!,
            appRecordID: "com.example.demo", version: "2.0", linkID: "release-b")

        let comparison = try PackageComparisonService.compare(
            .init(report: leftReport, packageURL: leftURL, sourceProvenance: leftProvenance),
            .init(
                report: rightReport, packageURL: rightURL,
                provenance: "https://user:secret@two.example/feed.json?token=private",
                sourceProvenance: rightProvenance))

        XCTAssertFalse(comparison.packageBytesIdentical)
        XCTAssertEqual(
            comparison.executableComparison,
            .inspectedExecutableImagesMatchButPackageBytesDiffer)
        XCTAssertTrue(comparison.provenanceConflict)
        XCTAssertTrue(comparison.metadataDifferences.contains { $0.field == "Version" })
        XCTAssertFalse(comparison.exportJSON.contains("private"))
        XCTAssertFalse(comparison.exportJSON.contains("secret"))
    }

    func testComparisonFindsExecutableByteChangeAndRejectsStaleInspection() throws {
        let leftURL = try makePackage()
        let changedURL = try makePackage(executable: makeMachO(load: "/usr/lib/libchanged.dylib"))
        defer {
            try? FileManager.default.removeItem(at: leftURL)
            try? FileManager.default.removeItem(at: changedURL)
        }
        let inspector = IPAInspectionService()
        let leftReport = try inspector.inspect(leftURL)
        let changedReport = try inspector.inspect(changedURL)
        let comparison = try PackageComparisonService.compare(
            .init(report: leftReport, packageURL: leftURL),
            .init(report: changedReport, packageURL: changedURL))
        XCTAssertEqual(comparison.executableComparison, .inspectedExecutableImagesDiffer)
        XCTAssertEqual(comparison.changedExecutablePaths, ["Payload/Demo.app/Demo"])

        try Data("mutated after inspection".utf8).write(to: changedURL)
        XCTAssertThrowsError(
            try PackageComparisonService.compare(
                .init(report: leftReport, packageURL: leftURL),
                .init(report: changedReport, packageURL: changedURL))
        ) { error in
            XCTAssertEqual(
                error as? PackageComparisonService.ComparisonError,
                .packageChangedSinceInspection)
        }
    }

    func testComparisonIdenticalPackageBytesAndDeterministicExport() throws {
        let left = try makePackage()
        let right = FileManager.default.temporaryDirectory
            .appendingPathComponent("package-operations-copy-\(UUID().uuidString).ipa")
        try FileManager.default.copyItem(at: left, to: right)
        defer {
            try? FileManager.default.removeItem(at: left)
            try? FileManager.default.removeItem(at: right)
        }

        let first = try comparePackages(left, right)
        let second = try comparePackages(left, right)

        XCTAssertTrue(first.packageBytesIdentical)
        XCTAssertEqual(first.executableComparison, .identicalPackageBytes)
        XCTAssertTrue(first.componentDifferences.isEmpty)
        XCTAssertEqual(first.exportJSON, second.exportJSON)
    }

    func testComparisonReportsVersionOnlyChangeAndBundleSummary() throws {
        let left = try makePackage(version: "1.0")
        let right = try makePackage(version: "2.0")
        defer {
            try? FileManager.default.removeItem(at: left)
            try? FileManager.default.removeItem(at: right)
        }

        let comparison = try comparePackages(left, right)

        XCTAssertTrue(comparison.metadataDifferences.contains { $0.field == "Version" })
        let appChange = try XCTUnwrap(
            comparison.componentDifferences.first {
                $0.category == "App bundle" && $0.path == "Payload/Demo.app"
            })
        XCTAssertEqual(appChange.change, .changed)
        XCTAssertTrue(appChange.leftSummary?.contains("version 1.0") == true)
        XCTAssertTrue(appChange.rightSummary?.contains("version 2.0") == true)
    }

    func testComparisonDetectsAddedRemovedExtensionsAndBundleIdentifierChanges() throws {
        let baseline = try makePackage()
        let added = try makePackage(nested: [
            ("Payload/Demo.app/PlugIns/Share.appex", "com.example.share", "Share", nil)
        ])
        let changedID = try makePackage(nested: [
            ("Payload/Demo.app/PlugIns/Share.appex", "com.example.share.v2", "Share", nil)
        ])
        defer {
            try? FileManager.default.removeItem(at: baseline)
            try? FileManager.default.removeItem(at: added)
            try? FileManager.default.removeItem(at: changedID)
        }

        let addition = try comparePackages(baseline, added)
        XCTAssertTrue(
            addition.componentDifferences.contains {
                $0.category == "Extension" && $0.change == .added
                    && $0.path == "Payload/Demo.app/PlugIns/Share.appex"
            })
        let removal = try comparePackages(added, baseline)
        XCTAssertTrue(
            removal.componentDifferences.contains {
                $0.category == "Extension" && $0.change == .removed
            })
        let identifierChange = try comparePackages(added, changedID)
        XCTAssertTrue(
            identifierChange.componentDifferences.contains {
                $0.category == "Extension" && $0.change == .changed
                    && $0.rightSummary?.contains("com.example.share.v2") == true
            })
    }

    func testComparisonDetectsAddedFrameworksAndChangedProfileEntitlementKeys() throws {
        let baseline = try makePackage()
        let framework = try makePackage(nested: [
            ("Payload/Demo.app/Frameworks/Extra.framework", "com.example.extra", "Extra", nil)
        ])
        func profile(extraKeys: [String]) throws -> Data {
            var entitlements: [String: Any] = [
                "application-identifier": "TEAM123456.com.example.demo"
            ]
            for key in extraKeys { entitlements[key] = true }
            return try PropertyListSerialization.data(
                fromPropertyList: [
                    "UUID": UUID().uuidString,
                    "ExpirationDate": Date(timeIntervalSince1970: 2_000_000_000),
                    "Entitlements": entitlements,
                    "ApplicationIdentifierPrefix": ["TEAM123456"],
                ], format: .xml, options: 0)
        }
        let leftProfile = try makePackage(profile: profile(extraKeys: []))
        let rightProfile = try makePackage(profile: profile(extraKeys: ["com.apple.developer.networking.wifi-info"]))
        defer {
            try? FileManager.default.removeItem(at: baseline)
            try? FileManager.default.removeItem(at: framework)
            try? FileManager.default.removeItem(at: leftProfile)
            try? FileManager.default.removeItem(at: rightProfile)
        }

        let frameworkComparison = try comparePackages(baseline, framework)
        XCTAssertTrue(
            frameworkComparison.componentDifferences.contains {
                $0.category == "Framework" && $0.change == .added
            })
        let profileComparison = try comparePackages(leftProfile, rightProfile)
        XCTAssertTrue(
            profileComparison.componentDifferences.contains {
                $0.category == "App bundle" && $0.change == .changed
                    && $0.rightSummary?.contains("com.apple.developer.networking.wifi-info") == true
            })
    }

    func testComparisonHighlightsConflictingIdentifiersAndChangedArchitectures() throws {
        let ordinary = try makePackage()
        let duplicateIdentifier = try makePackage(nested: [
            ("Payload/Demo.app/PlugIns/Share.appex", "com.example.demo", "Share", nil)
        ])
        let differentArchitecture = try makePackage(executable: makeMachO(cpuType: 0x0100_0007))
        defer {
            try? FileManager.default.removeItem(at: ordinary)
            try? FileManager.default.removeItem(at: duplicateIdentifier)
            try? FileManager.default.removeItem(at: differentArchitecture)
        }

        let collision = try comparePackages(ordinary, duplicateIdentifier)
        XCTAssertTrue(
            collision.identifierCollisions.contains {
                $0.side == "Right" && $0.bundleIdentifier == "com.example.demo"
                    && $0.bundlePaths.count == 2
            })
        let architecture = try comparePackages(ordinary, differentArchitecture)
        XCTAssertTrue(architecture.metadataDifferences.contains { $0.field == "Architectures" })
        XCTAssertTrue(
            architecture.componentDifferences.contains {
                $0.category == "App bundle" && $0.change == .changed
            })
    }

    func testComparisonReportsAddedRemovedAndUnresolvedDependencies() throws {
        let noDependency = try makePackage()
        let unresolved = try makePackage(
            executable: makeMachO(
                load: "@rpath/libMissing.dylib", runPath: "@loader_path/Frameworks"))
        defer {
            try? FileManager.default.removeItem(at: noDependency)
            try? FileManager.default.removeItem(at: unresolved)
        }

        let added = try comparePackages(noDependency, unresolved)
        XCTAssertTrue(
            added.componentDifferences.contains {
                $0.category == "Static dependency" && $0.change == .added
                    && $0.rightSummary?.contains("unresolved") == true
            })
        XCTAssertTrue(
            added.componentDifferences.contains {
                $0.category == "Run path" && $0.change == .added
            })
        let removed = try comparePackages(unresolved, noDependency)
        XCTAssertTrue(
            removed.componentDifferences.contains {
                $0.category == "Static dependency" && $0.change == .removed
            })
        let report = try IPAInspectionService().inspect(unresolved)
        let manifest = try PackageAnalysisService.manifest(for: unresolved, report: report)
        let graph = PackageGraph(manifest: manifest)
        XCTAssertTrue(
            graph.dependencyObservations.contains {
                $0.loadPath == "@rpath/libMissing.dylib" && $0.resolution == .unresolved
            })
        XCTAssertFalse(
            graph.edges.contains {
                $0.relationship == .staticDependency && $0.targetPath.contains("libMissing")
            })
    }

    func testGraphBuildsDistinctContainmentAndResolvedStaticEdges() throws {
        let package = try makePackage(
            executable: makeMachO(load: "@rpath/libThing.dylib", runPath: "@loader_path/Frameworks"),
            nested: [("Payload/Demo.app/PlugIns/Share.appex", "com.example.share", "Share", nil)],
            dylibs: [("Payload/Demo.app/Frameworks/libThing.dylib", makeMachO(fileType: 6))])
        defer { try? FileManager.default.removeItem(at: package) }
        let report = try IPAInspectionService().inspect(package)
        let manifest = try PackageAnalysisService.manifest(for: package, report: report)
        let graph = PackageGraph(manifest: manifest)

        XCTAssertTrue(graph.nodes.contains { $0.kind == .appExtension })
        XCTAssertTrue(
            graph.edges.contains {
                $0.relationship == .archiveContainment
                    && $0.sourcePath == "Payload/Demo.app"
                    && $0.targetPath == "Payload/Demo.app/PlugIns/Share.appex"
            })
        XCTAssertTrue(
            graph.edges.contains {
                $0.relationship == .staticDependency
                    && $0.targetPath == "Payload/Demo.app/Frameworks/libThing.dylib"
            })
        let repeatedGraph = PackageGraph(manifest: manifest)
        XCTAssertEqual(graph.nodes, repeatedGraph.nodes)
        XCTAssertEqual(graph.edges, repeatedGraph.edges)
        let nodePaths = Set(graph.nodes.map(\.path))
        XCTAssertTrue(
            graph.edges.allSatisfy {
                nodePaths.contains($0.sourcePath) && nodePaths.contains($0.targetPath)
            })
        XCTAssertNotEqual(PackageGraph.Relationship.archiveContainment, .staticDependency)
    }

    func testAmbiguousDependencyIsObservedWithoutInventingAResolvedEdge() throws {
        let package = try makePackage(
            executable: makeMachO(
                load: "@rpath/libDual.dylib",
                runPath: "@loader_path/Frameworks",
                additionalRunPaths: ["@loader_path/PlugIns/Share.appex/Frameworks"]),
            nested: [("Payload/Demo.app/PlugIns/Share.appex", "com.example.share", "Share", nil)],
            dylibs: [
                ("Payload/Demo.app/Frameworks/libDual.dylib", makeMachO(fileType: 6)),
                ("Payload/Demo.app/PlugIns/Share.appex/Frameworks/libDual.dylib", makeMachO(fileType: 6)),
            ])
        defer { try? FileManager.default.removeItem(at: package) }
        let report = try IPAInspectionService().inspect(package)
        let manifest = try PackageAnalysisService.manifest(for: package, report: report)
        let graph = PackageGraph(manifest: manifest)

        XCTAssertTrue(
            graph.dependencyObservations.contains {
                $0.loadPath == "@rpath/libDual.dylib" && $0.resolution == .ambiguous
            })
        XCTAssertFalse(
            graph.edges.contains {
                $0.relationship == .staticDependency && $0.label.contains("libDual.dylib")
            })
    }

    func testMissingMalformedAndLargeBundleMetadataRemainExplicitlyIncomplete() throws {
        let missing = try makePackage(omitRootInfo: true)
        let malformed = try makePackage(malformedRootInfo: true)
        let manyBundles = try makePackage(
            nested: (0..<515).map { index in
                ("Payload/Demo.app/PlugIns/Ext\(index).appex", "com.example.ext\(index)", "Ext\(index)", nil)
            })
        defer {
            try? FileManager.default.removeItem(at: missing)
            try? FileManager.default.removeItem(at: malformed)
            try? FileManager.default.removeItem(at: manyBundles)
        }

        let missingManifest = try PackageAnalysisService.manifest(for: missing)
        let malformedManifest = try PackageAnalysisService.manifest(for: malformed)
        let boundedManifest = try PackageAnalysisService.manifest(for: manyBundles)
        XCTAssertTrue(missingManifest.findings.contains { $0.id.hasPrefix("bundle-info-") })
        XCTAssertTrue(PackageGraph(manifest: missingManifest).analysisIncomplete)
        XCTAssertTrue(malformedManifest.findings.contains { $0.id.hasPrefix("bundle-info-") })
        XCTAssertTrue(boundedManifest.nodeLimitReached)
        XCTAssertTrue(PackageGraph(manifest: boundedManifest).analysisIncomplete)
        XCTAssertLessThanOrEqual(PackageGraph(manifest: boundedManifest).nodes.count, 1_024)

        let invalid = FileManager.default.temporaryDirectory
            .appendingPathComponent("malformed-package-\(UUID().uuidString).ipa")
        try Data("not a ZIP".utf8).write(to: invalid)
        defer { try? FileManager.default.removeItem(at: invalid) }
        XCTAssertThrowsError(try PackageAnalysisService.manifest(for: invalid))
    }

    func testComparisonMarksIncompleteManifestInsteadOfClaimingRemovedBundles() throws {
        let left = try makePackage()
        let right = try makePackage(version: "2.0")
        defer {
            try? FileManager.default.removeItem(at: left)
            try? FileManager.default.removeItem(at: right)
        }
        let report = try IPAInspectionService().inspect(left)
        let incomplete = PackageManifest(
            packageSHA256: report.packageSHA256, bundles: [], runPaths: [], dependencies: [],
            findings: [], nodeLimitReached: false, dependencyLimitReached: false)
        let rightReport = try IPAInspectionService().inspect(right)

        let result = try PackageComparisonService.compare(
            .init(report: report, packageURL: left, manifest: incomplete),
            .init(report: rightReport, packageURL: right))

        XCTAssertTrue(result.graphAnalysisIncomplete)
        XCTAssertTrue(result.componentDifferences.isEmpty)
    }

    func testComparisonCancellationBeforeWorkStartsThrowsCancellation() async throws {
        let left = try makePackage()
        let right = try makePackage(version: "2.0")
        defer {
            try? FileManager.default.removeItem(at: left)
            try? FileManager.default.removeItem(at: right)
        }
        let leftReport = try IPAInspectionService().inspect(left)
        let rightReport = try IPAInspectionService().inspect(right)
        // The task has to be held before it reads either package. A semaphore
        // cannot be waited on from an async context, so the hold is a gate the
        // task awaits and the test opens.
        let gate = ComparisonStartGate()
        let task = Task.detached {
            await gate.wait()
            return try PackageComparisonService.compare(
                .init(report: leftReport, packageURL: left),
                .init(report: rightReport, packageURL: right))
        }
        task.cancel()
        await gate.open()
        do {
            _ = try await task.value
            XCTFail("Cancelled comparison should stop before package analysis.")
        } catch is CancellationError {
            // Expected: cancellation is checked before reading package data.
        }
    }

    func testConflictAnalyzerConfirmsDuplicateMainAndExtensionBundleIdentifiersDeterministically() throws {
        let package = try makePackage(nested: [
            ("Payload/Demo.app/PlugIns/Share.appex", "com.example.demo", "Share", nil),
            ("Payload/Demo.app/Frameworks/Demo.framework", "com.example.demo", "Demo", nil),
        ])
        defer { try? FileManager.default.removeItem(at: package) }
        let report = try IPAInspectionService().inspect(package)
        let manifest = try PackageAnalysisService.manifest(for: package, report: report)
        let evidence = PackageConflictAnalyzer.PackageEvidence(report: report, manifest: manifest)

        let first = PackageConflictAnalyzer.analyze([evidence])
        let second = PackageConflictAnalyzer.analyze([evidence])
        let duplicates = first.filter { $0.kind == .duplicateBundleIdentifier }
        XCTAssertEqual(first, second)
        XCTAssertTrue(duplicates.contains { $0.severity == .critical && $0.certainty == .confirmed })
        XCTAssertTrue(duplicates.contains { $0.evidence.contains(where: { $0.contains("appExtension") }) })
        XCTAssertTrue(duplicates.allSatisfy { !$0.source.isEmpty && !$0.explanation.isEmpty && !$0.recommendedAction.isEmpty })
    }

    func testConflictAnalyzerLabelsVersionsAndStaticDependencyDivergenceWithoutOverclaiming() throws {
        let bundled = try makePackage(
            version: "1.0",
            executable: makeMachO(load: "@rpath/libThing.dylib", runPath: "@loader_path/Frameworks"),
            dylibs: [("Payload/Demo.app/Frameworks/libThing.dylib", makeMachO(fileType: 6))])
        let unresolved = try makePackage(
            version: "2.0",
            executable: makeMachO(load: "@rpath/libThing.dylib", runPath: "@loader_path/Frameworks"))
        defer {
            try? FileManager.default.removeItem(at: bundled)
            try? FileManager.default.removeItem(at: unresolved)
        }
        let aReport = try IPAInspectionService().inspect(bundled)
        let bReport = try IPAInspectionService().inspect(unresolved)
        let a = PackageConflictAnalyzer.PackageEvidence(
            report: aReport, manifest: try PackageAnalysisService.manifest(for: bundled, report: aReport),
            displayLabel: "Version 1")
        let b = PackageConflictAnalyzer.PackageEvidence(
            report: bReport, manifest: try PackageAnalysisService.manifest(for: unresolved, report: bReport),
            displayLabel: "Version 2")
        let findings = PackageConflictAnalyzer.analyze([a, b])
        XCTAssertTrue(findings.contains { $0.kind == .versionDivergence && $0.certainty == .staticObservation })
        XCTAssertTrue(findings.contains { $0.kind == .duplicateBundleIdentifier && $0.packageIDs.count == 2 })
        XCTAssertTrue(findings.contains { $0.kind == .dependencyDivergence && $0.certainty == .staticObservation })
        XCTAssertFalse(findings.contains { $0.severity == .critical && $0.packageIDs.count == 2 })
    }

    func testConflictAnalyzerReportsDigestAndProvenanceInconsistencyAndUnknownMetadata() throws {
        let package = try makePackage()
        defer { try? FileManager.default.removeItem(at: package) }
        let report = try IPAInspectionService().inspect(package)
        let manifest = try PackageAnalysisService.manifest(for: package, report: report)
        let oldProvenance = LibraryEntry.SourceProvenance(
            feedID: URL(string: "https://catalog.example/feed.json")!, appRecordID: report.bundleIdentifier,
            version: report.version, linkID: "old")
        let currentProvenance = LibraryEntry.SourceProvenance(
            feedID: URL(string: "https://catalog.example/feed.json")!, appRecordID: report.bundleIdentifier,
            version: report.version, linkID: "current")
        let lineage = try XCTUnwrap(
            LibraryEntry.PackageLineage(
                operation: .replaced, packageSHA256: String(repeating: "a", count: 64),
                sourceProvenance: oldProvenance))
        var entry = LibraryEntry(
            bundleIdentifier: report.bundleIdentifier, name: report.displayName,
            versionString: report.version, origin: .file, packageLineage: [lineage])
        entry.sourceProvenance = currentProvenance
        let evidence = PackageConflictAnalyzer.PackageEvidence(
            entry: entry, report: report, manifest: manifest,
            verifiedFileSHA256: String(repeating: "b", count: 64))
        let findings = PackageConflictAnalyzer.analyze([evidence])
        XCTAssertTrue(findings.contains { $0.kind == .digestMismatch && $0.certainty == .confirmed })
        XCTAssertTrue(findings.contains { $0.kind == .provenanceMismatch })

        let unknown = PackageConflictAnalyzer.analyze([
            PackageConflictAnalyzer.PackageEvidence(entry: entry, report: report, manifest: nil)
        ])
        XCTAssertTrue(unknown.contains { $0.severity == .unknown && $0.certainty == .uncertain })
        XCTAssertFalse(unknown.contains { $0.kind == .duplicateBundleIdentifier && $0.certainty == .confirmed })
    }

    func testReplacementAssessmentBlocksIdentityMismatchAndRequiresReviewForChangedMetadata() throws {
        let currentURL = try makePackage(version: "1.0")
        let nextURL = try makePackage(version: "2.0")
        let wrongURL = try makePackage(version: "2.0", identifier: "com.other.app")
        defer {
            try? FileManager.default.removeItem(at: currentURL)
            try? FileManager.default.removeItem(at: nextURL)
            try? FileManager.default.removeItem(at: wrongURL)
        }
        func evidence(_ url: URL) throws -> PackageConflictAnalyzer.PackageEvidence {
            let report = try IPAInspectionService().inspect(url)
            return PackageConflictAnalyzer.PackageEvidence(
                report: report, manifest: try PackageAnalysisService.manifest(for: url, report: report),
                verifiedFileSHA256: report.packageSHA256)
        }
        let current = try evidence(currentURL)
        let candidate = try evidence(nextURL)
        let changed = PackageConflictAnalyzer.assessReplacement(
            current: current, candidate: candidate, integrityStatus: .valid)
        XCTAssertEqual(changed.state, .reviewRequired)
        XCTAssertTrue(changed.canContinueToConfirmation)

        let wrong = PackageConflictAnalyzer.assessReplacement(
            current: current, candidate: try evidence(wrongURL), integrityStatus: .valid)
        XCTAssertEqual(wrong.state, .blocked)
        XCTAssertFalse(wrong.canContinueToConfirmation)

        let unavailable = PackageConflictAnalyzer.assessReplacement(
            current: current, candidate: candidate, integrityStatus: .unavailable)
        XCTAssertEqual(unavailable.state, .blocked)
    }

    func testConflictAnalyzerTreatsMalformedReportDigestAsUnknownNotConfirmedMismatch() throws {
        let package = try makePackage()
        defer { try? FileManager.default.removeItem(at: package) }
        let report = try IPAInspectionService().inspect(package)
        let manifest = try PackageAnalysisService.manifest(for: package, report: report)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(report)) as? [String: Any])
        object["packageSHA256"] = "not-a-digest"
        let malformedReport = try JSONDecoder().decode(
            IPAInspectionReport.self, from: JSONSerialization.data(withJSONObject: object))

        let findings = PackageConflictAnalyzer.analyze([
            PackageConflictAnalyzer.PackageEvidence(
                report: malformedReport, manifest: manifest,
                verifiedFileSHA256: report.packageSHA256)
        ])

        XCTAssertTrue(findings.contains { $0.kind == .metadataUnavailable && $0.certainty == .uncertain })
        XCTAssertFalse(findings.contains { $0.kind == .digestMismatch && $0.severity == .critical })
    }

    func testConflictAnalyzerBoundsPackageCountAndKeepsOutputStable() throws {
        let package = try makePackage()
        defer { try? FileManager.default.removeItem(at: package) }
        let report = try IPAInspectionService().inspect(package)
        let manifest = try PackageAnalysisService.manifest(for: package, report: report)
        let evidence = PackageConflictAnalyzer.PackageEvidence(report: report, manifest: manifest)
        let many = Array(repeating: evidence, count: 65)
        let first = PackageConflictAnalyzer.analyze(many)
        let second = PackageConflictAnalyzer.analyze(many)
        XCTAssertEqual(first, second)
        XCTAssertTrue(first.contains { $0.kind == .metadataUnavailable && $0.component == "Package set" })
    }

    func testBatchValidationKeepsPerItemFailuresAndReportsCancellation() async throws {
        let valid = try makePackage()
        let invalid = FileManager.default.temporaryDirectory
            .appendingPathComponent("invalid-\(UUID().uuidString).ipa")
        try Data("not a ZIP".utf8).write(to: invalid)
        defer {
            try? FileManager.default.removeItem(at: valid)
            try? FileManager.default.removeItem(at: invalid)
        }
        let progress = await MainActor.run { PackageOperationsProgress() }
        let result = await PackageBatchValidationService.validate(
            [.init(id: "good", url: valid), .init(id: "bad", url: invalid)],
            onItemResult: { item, _, _ in progress.ids.append(item.id) })
        XCTAssertEqual(result.items.map(\.id), ["good", "bad"])
        XCTAssertEqual(result.items[0].status, .valid)
        XCTAssertEqual(result.items[0].outcome, .succeeded)
        let goodReport = try IPAInspectionService().inspect(valid)
        XCTAssertEqual(
            result.items[0].packageSHA256, goodReport.packageSHA256.lowercased(),
            "Batch validation must bind its result to the package bytes for lifecycle evidence.")
        XCTAssertEqual(result.items[1].status, .unavailable)
        XCTAssertEqual(result.items[1].outcome, .failed)
        XCTAssertFalse(result.items[1].diagnostics.isEmpty)
        let progressIDs = await MainActor.run { progress.ids }
        XCTAssertEqual(progressIDs, ["good", "bad"])

        let cancelled = Task { @MainActor in
            await PackageBatchValidationService.validate(
                [.init(id: "one", url: valid), .init(id: "two", url: invalid)],
                using: { _ in
                    try? await Task.sleep(for: .seconds(5))
                    return IPAPackageIntegrityValidator.Result(
                        status: .valid, findings: [], inspection: nil, archiveMembersVerified: true)
                })
        }
        cancelled.cancel()
        let cancelledResult = await cancelled.value
        XCTAssertTrue(cancelledResult.cancelled)
        XCTAssertTrue(cancelledResult.items.isEmpty)
        XCTAssertEqual(cancelledResult.remainingItemCount, 2)
        XCTAssertEqual(cancelledResult.remainingItemIDs, ["one", "two"])
        let retried = await PackageBatchValidationService.validate([.init(id: "one", url: valid)])
        XCTAssertEqual(retried.succeeded.map(\.id), ["one"])
    }

    func testHealthReportKeepsUnverifiedEvidenceUnknownAndDoesNotClaimRuntimeCompatibility() throws {
        let url = try makePackage()
        defer { try? FileManager.default.removeItem(at: url) }
        let report = try IPAInspectionService().inspect(url)
        let manifest = try PackageAnalysisService.manifest(for: url, report: report)
        let health = PackageHealthReport.assess(report: report, manifest: manifest)
        XCTAssertFalse(health.runtimeCompatibilityClaimed)
        XCTAssertEqual(health.checks.first(where: { $0.category == .archiveIntegrity })?.state, .unknown)
        XCTAssertTrue(health.exportJSON.contains("runtimeCompatibilityClaimed"))
    }

    private func comparePackages(_ leftURL: URL, _ rightURL: URL) throws -> PackageComparison {
        let inspector = IPAInspectionService()
        let leftReport = try inspector.inspect(leftURL)
        let rightReport = try inspector.inspect(rightURL)
        let leftManifest = try PackageAnalysisService.manifest(for: leftURL, report: leftReport)
        let rightManifest = try PackageAnalysisService.manifest(for: rightURL, report: rightReport)
        return try PackageComparisonService.compare(
            .init(report: leftReport, packageURL: leftURL, manifest: leftManifest),
            .init(report: rightReport, packageURL: rightURL, manifest: rightManifest))
    }

    private func makePackage(
        version: String = "1.0",
        executable: Data? = nil,
        resource: String = "stable",
        nested: [(String, String, String, Data?)] = [],
        dylibs: [(String, Data)] = [],
        profile: Data? = nil,
        identifier: String = "com.example.demo",
        omitRootInfo: Bool = false,
        malformedRootInfo: Bool = false
    ) throws -> URL {
        var writer = ZipArchiveWriter()
        if !omitRootInfo {
            let rootInfo =
                malformedRootInfo
                ? Data("malformed plist".utf8)
                : try infoPlist(identifier: identifier, executable: "Demo", version: version)
            try writer.addFile(path: "Payload/Demo.app/Info.plist", data: rootInfo)
        }
        try writer.addFile(path: "Payload/Demo.app/Demo", data: executable ?? makeMachO())
        try writer.addFile(path: "Payload/Demo.app/Resources/readme.txt", data: Data(resource.utf8))
        if let profile {
            try writer.addFile(path: "Payload/Demo.app/embedded.mobileprovision", data: profile)
        }
        for (path, bytes) in dylibs { try writer.addFile(path: path, data: bytes) }
        for (path, identifier, executableName, bytes) in nested {
            try writer.addFile(
                path: path + "/Info.plist",
                data: try infoPlist(
                    identifier: identifier, executable: executableName))
            if let bytes { try writer.addFile(path: path + "/" + executableName, data: bytes) }
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("package-operations-\(UUID().uuidString).ipa")
        try writer.serialized().write(to: url)
        return url
    }

    private func infoPlist(
        identifier: String, executable: String, version: String = "1.0"
    ) throws -> Data {
        try PropertyListSerialization.data(
            fromPropertyList: [
                "CFBundleIdentifier": identifier,
                "CFBundleDisplayName": identifier,
                "CFBundleExecutable": executable,
                "CFBundleShortVersionString": version,
                "CFBundleVersion": "1",
                "MinimumOSVersion": "17.0",
            ], format: .xml, options: 0)
    }

    /// Minimal bounded 64-bit Mach-O fixture with selected load commands.
    private func makeMachO(
        load: String? = nil,
        runPath: String? = nil,
        additionalRunPaths: [String] = [],
        cpuType: UInt32 = 0x0100_000C,
        fileType: UInt32 = 2
    ) -> Data {
        var commands = Data()
        let allRunPaths = ([runPath].compactMap { $0 }) + additionalRunPaths
        for path in allRunPaths {
            commands.appendLoadCommand(0x8000_001C, string: path, nameOffset: 12)
        }
        if let load {
            commands.appendLoadCommand(0x0000_000C, string: load, nameOffset: 24)
        }
        var data = Data([0xCF, 0xFA, 0xED, 0xFE])
        data.appendLittleEndian(cpuType)
        data.appendLittleEndian(0)
        data.appendLittleEndian(fileType)
        data.appendLittleEndian(UInt32(allRunPaths.count + (load == nil ? 0 : 1)))
        data.appendLittleEndian(UInt32(commands.count))
        data.appendLittleEndian(0)
        data.appendLittleEndian(0)
        data.append(commands)
        return data
    }
}

@MainActor
private final class PackageOperationsProgress {
    var ids: [String] = []
}

private extension Data {
    mutating func appendLoadCommand(_ command: UInt32, string: String, nameOffset: UInt32) {
        var name = Data(string.utf8)
        name.append(0)
        let start = count
        let fixedSize = command == 0x0000_000C ? 24 : 12
        let size = ((fixedSize + name.count + 7) / 8) * 8
        appendLittleEndian(command)
        appendLittleEndian(UInt32(size))
        appendLittleEndian(nameOffset)
        if command == 0x0000_000C {
            appendLittleEndian(1)  // timestamp
            appendLittleEndian(0x0001_0000)  // current version
            appendLittleEndian(0)  // compatibility version
        }
        append(name)
        while count - start < size { append(0) }
    }

    mutating func appendLittleEndian(_ value: UInt32) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
    }

}

/// Holds a task at a point until the test lets it go, without blocking a thread.
private actor ComparisonStartGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func open() {
        isOpen = true
        for waiter in waiters {
            waiter.resume()
        }
        waiters.removeAll()
    }
}
