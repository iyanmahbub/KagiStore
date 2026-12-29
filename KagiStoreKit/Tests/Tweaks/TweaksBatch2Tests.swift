//
//  TweaksBatch2Tests.swift
//  KagiStoreKitTests
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import XCTest

@testable import KagiStoreKit

/// A clone rewrites every identifier, or it is not a clone.
final class IPACustomizationPlanTests: XCTestCase {
    private let facts = IPASourceFacts(
        bundleIdentifier: "com.example.app",
        displayName: "Example",
        version: "1.2",
        minimumOSVersion: "16.0",
        infoPlistPath: "Payload/Example.app/Info.plist",
        nestedBundles: [
            .init(
                identifier: "com.example.app.Widget",
                plistPath: "Payload/Example.app/PlugIns/Widget.appex/Info.plist",
                minimumOSVersion: "17.0")
        ])

    func testACloneRewritesTheAppAndItsExtension() throws {
        let plan = try IPACustomizationPlan.make(
            customization: .init(bundleIdentifier: "com.copy.app", isClone: true), facts: facts)
        XCTAssertEqual(plan.signedBundleIdentifier, "com.copy.app")
        XCTAssertTrue(plan.rewritesIdentifiers)
        XCTAssertEqual(
            plan.edits.filter { $0.key == "CFBundleIdentifier" }.map(\.value),
            ["com.copy.app", "com.copy.app.Widget"])
        XCTAssertEqual(plan.exportFileName, "Example 1.2.ipa")
    }

    func testAnUnprefixedExtensionIsWarnedAboutNotRewritten() throws {
        let facts = IPASourceFacts(
            bundleIdentifier: "com.example.app", version: "1.0",
            nestedBundles: [
                .init(identifier: "com.other.thing", plistPath: "Payload/A.app/PlugIns/T.appex/Info.plist")
            ])
        let plan = try IPACustomizationPlan.make(
            customization: .init(bundleIdentifier: "com.copy.app", isClone: true), facts: facts)
        XCTAssertEqual(plan.warnings, [.extensionNotRewritable(identifier: "com.other.thing")])
        XCTAssertFalse(plan.edits.contains { $0.bundleIdentifier == "com.other.thing" })
    }

    func testLoweringTheMinimumWarnsWhenTheExtensionDeclaresMore() throws {
        let plan = try IPACustomizationPlan.make(
            customization: .init(minimumOSVersion: "15.0"), facts: facts)
        XCTAssertTrue(
            plan.warnings.contains {
                if case .loweredBelowBuildFloor = $0 { return true }
                return false
            })
        XCTAssertTrue(
            plan.edits.contains {
                $0.key == "MinimumOSVersion" && $0.value == "15.0"
                    && $0.plistPath.contains("Widget")
            })
    }

    func testAnEmptySheetIsNotAPlan() {
        XCTAssertThrowsError(
            try IPACustomizationPlan.make(customization: .init(), facts: facts)
        ) { error in
            XCTAssertEqual(error as? IPACustomizationPlan.Failure, .noChanges)
        }
    }

    func testBadValuesAreRefused() {
        XCTAssertThrowsError(
            try IPACustomizationPlan.make(customization: .init(version: "1..2"), facts: facts))
        XCTAssertThrowsError(
            try IPACustomizationPlan.make(customization: .init(minimumOSVersion: "x"), facts: facts))
        XCTAssertThrowsError(
            try IPACustomizationPlan.make(
                customization: .init(bundleIdentifier: "not valid"), facts: facts))
        XCTAssertThrowsError(
            try IPACustomizationPlan.make(customization: .init(displayName: "  "), facts: facts))
    }

    func testExportNamesAreStandardised() {
        XCTAssertEqual(
            IPACustomizationPlan.exportFileName(appName: "My App", version: "2.0"),
            "My App 2.0.ipa")
        XCTAssertEqual(
            IPACustomizationPlan.exportFileName(appName: "A/B:C", version: "1"),
            "A-B-C 1.ipa")
        XCTAssertEqual(
            IPACustomizationPlan.exportFileName(appName: "  spaced  name ", version: "1.0"),
            "spaced name 1.0.ipa")
    }
}

/// The vault resolves its runtime before anything is injected.
final class TweakVaultTests: XCTestCase {
    private func tweak(_ name: String, _ kind: TweakPackage.Kind, elleKit: Bool = false)
        -> TweakPackage
    {
        TweakPackage(
            name: name, kind: kind, payloadPath: "/tweaks/\(name).\(kind.rawValue)",
            isElleKit: elleKit)
    }

    func testWithoutTheRuntimeTheDylibsAreNotPlanned() {
        let vault = TweakVault(packages: [tweak("A", .dylib), tweak("B", .framework)])
        let plan = TweakInjectionPlanner.plan(vault: vault)
        XCTAssertTrue(plan.steps.isEmpty)
        XCTAssertEqual(plan.problems, [.runtimeMissing])
        XCTAssertFalse(plan.isReady)
    }

    func testWithTheRuntimeTheOrderIsPreserved() {
        let vault = TweakVault(packages: [
            tweak("ElleKit", .dylib, elleKit: true), tweak("A", .dylib), tweak("B", .bundle),
        ])
        let plan = TweakInjectionPlanner.plan(vault: vault)
        XCTAssertTrue(plan.isReady)
        XCTAssertEqual(plan.steps.map(\.name), ["ElleKit", "A", "B"])
        XCTAssertTrue(plan.requiresRuntime)
    }

    func testAnExtensionPayloadIsRefusedAndADebIsNotInjected() {
        let vault = TweakVault(packages: [
            tweak("ElleKit", .dylib, elleKit: true), tweak("Widget", .appex),
            tweak("Legacy", .deb),
        ])
        let plan = TweakInjectionPlanner.plan(vault: vault)
        XCTAssertFalse(plan.isReady)
        XCTAssertEqual(plan.problems, [.extensionPayloadRefused(name: "Widget")])
        XCTAssertEqual(plan.steps.map(\.kind), [.dylib, .deb])
    }

    func testDisabledTweaksAreIgnoredAndReorderingWorks() {
        var vault = TweakVault(packages: [
            tweak("ElleKit", .dylib, elleKit: true), tweak("A", .dylib), tweak("B", .dylib),
        ])
        vault.setEnabled(false, for: vault.packages[1].id)
        XCTAssertEqual(TweakInjectionPlanner.plan(vault: vault).steps.map(\.name), ["ElleKit", "B"])
        vault.move(from: 2, to: 0)
        XCTAssertEqual(vault.packages.first?.name, "B")
    }

    func testDuplicatePathsAreSkippedRatherThanInjectedTwice() {
        let first = tweak("A", .dylib)
        var second = tweak("A2", .dylib)
        second.payloadPath = first.payloadPath
        let vault = TweakVault(packages: [tweak("ElleKit", .dylib, elleKit: true), first, second])
        let plan = TweakInjectionPlanner.plan(vault: vault)
        XCTAssertEqual(plan.steps.map(\.name), ["ElleKit", "A"])
        XCTAssertEqual(plan.problems, [.duplicatePath(first.payloadPath)])
        XCTAssertTrue(plan.isReady, "a skipped duplicate is not a blocker")
    }
}

/// A preset that a profile does not grant is refused before signing.
final class EntitlementsAndEscapeGateTests: XCTestCase {
    func testOnlyPresetsTheProfileGrantsAreApplied() {
        let preset = EntitlementsPresetCatalog.preset(id: "increased-memory-limit")!
        XCTAssertTrue(preset.requiresPaidAccount)
        XCTAssertEqual(
            preset.entitlements["com.apple.developer.kernel.increased-memory-limit"], .bool(true))
        XCTAssertEqual(
            PresetValue.strings(["a", "b"]).isSatisfied(by: ["a", "b", "c"]), true)
        XCTAssertEqual(PresetValue.strings(["a"]).isSatisfied(by: ["b"]), false)
        XCTAssertEqual(PresetValue.bool(true).isSatisfied(by: false), false)
        XCTAssertEqual(PresetValue.bool(true).isSatisfied(by: nil), false)
    }

    func testEveryPresetExplainsItself() {
        XCTAssertFalse(EntitlementsPresetCatalog.all.isEmpty)
        for preset in EntitlementsPresetCatalog.all {
            XCTAssertFalse(preset.title.isEmpty)
            XCTAssertFalse(preset.summary.isEmpty)
            XCTAssertFalse(preset.entitlements.isEmpty)
        }
        XCTAssertNil(EntitlementsPresetCatalog.preset(id: "nope"))
    }

    func testTheGateInstallsCleanPackagesAndRefusesUnderTheRefusePolicy() {
        let clean = EscapeScanGate.decide(reports: [], entitlements: [:])
        XCTAssertEqual(clean, .install)
        XCTAssertTrue(clean.canInstall)

        let refused = EscapeScanGate.decide(
            reports: [], entitlements: ["get-task-allow": true], policy: .refuse)
        XCTAssertFalse(refused.canInstall)
        XCTAssertEqual(refused.warnings.first?.kind, .elevatedEntitlement)
        XCTAssertTrue(EscapeScanGate.blocksUnattendedInstall(refused))

        let warned = EscapeScanGate.decide(
            reports: [], entitlements: ["platform-application": true], policy: .warn)
        XCTAssertTrue(warned.canInstall)
        XCTAssertEqual(warned.warnings.count, 1)
        XCTAssertTrue(EscapeScanGate.blocksUnattendedInstall(warned))
    }

    func testAnEncryptedBinaryIsAWarningEvenWithoutAFinding() {
        let report = EscapeBinaryReport(
            path: "Payload/A.app/A", kind: .app, findings: [], encrypted: true, fingerprints: [])
        let decision = EscapeScanGate.decide(reports: [report], policy: .warn)
        XCTAssertEqual(decision.warnings.map(\.kind), [.encryptedBinary])
        XCTAssertTrue(decision.summary.contains("1 finding"), decision.summary)
    }
}
