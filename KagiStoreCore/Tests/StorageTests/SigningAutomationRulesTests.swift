// Copyright (c) KagiStore. All rights reserved.

import Foundation
import XCTest
@testable import Storage

final class SigningAutomationRulesTests: XCTestCase {
    private let ready = SigningAutomationContext(hasSigningIdentity: true, isEncrypted: false)

    // MARK: - Rules

    func testEveryRuleIsOffByDefault() throws {
        let defaults = try isolatedDefaults()

        let rules = SigningAutomationRules.stored(in: defaults)

        XCTAssertEqual(rules, SigningAutomationRules())
        XCTAssertFalse(rules.autoSign)
        XCTAssertFalse(rules.installAfterSigning)
        XCTAssertFalse(rules.deleteAfterSigning)
        XCTAssertFalse(rules.deleteAfterInstalling)
    }

    func testRulesReadTheKeysUsedByTheSettingsToggles() throws {
        let defaults = try isolatedDefaults()
        defaults.set(true, forKey: SigningAutomationRules.Key.autoSign)
        defaults.set(true, forKey: SigningAutomationRules.Key.deleteAfterInstalling)

        let rules = SigningAutomationRules.stored(in: defaults)

        XCTAssertEqual(rules, SigningAutomationRules(autoSign: true, deleteAfterInstalling: true))
    }

    func testRuleKeysAreDistinct() {
        let keys = [
            SigningAutomationRules.Key.autoSign,
            SigningAutomationRules.Key.installAfterSigning,
            SigningAutomationRules.Key.deleteAfterSigning,
            SigningAutomationRules.Key.deleteAfterInstalling
        ]
        XCTAssertEqual(Set(keys).count, keys.count)
    }

    func testBothDeletionRulesTogetherRemoveEveryArchive() {
        XCTAssertFalse(SigningAutomationRules(deleteAfterSigning: true).removesEveryArchive)
        XCTAssertFalse(SigningAutomationRules(deleteAfterInstalling: true).removesEveryArchive)
        XCTAssertTrue(
            SigningAutomationRules(deleteAfterSigning: true, deleteAfterInstalling: true).removesEveryArchive
        )
    }

    // MARK: - Planner

    func testNothingHappensWhenEveryRuleIsOff() {
        let rules = SigningAutomationRules()

        for stage in [SigningAutomationStage.imported, .signed, .installed] {
            XCTAssertEqual(SigningAutomationPlanner.actions(after: stage, rules: rules, context: ready), [])
        }
    }

    func testAutoSignRunsOnImportOnlyWithAUsableIdentity() {
        let rules = SigningAutomationRules(autoSign: true)

        XCTAssertEqual(SigningAutomationPlanner.actions(after: .imported, rules: rules, context: ready), [.sign])
        XCTAssertEqual(
            SigningAutomationPlanner.actions(
                after: .imported,
                rules: rules,
                context: SigningAutomationContext(hasSigningIdentity: false)
            ),
            []
        )
    }

    func testAutoSignSkipsEncryptedArchives() {
        let rules = SigningAutomationRules(autoSign: true)
        let encrypted = SigningAutomationContext(hasSigningIdentity: true, isEncrypted: true)

        XCTAssertEqual(SigningAutomationPlanner.actions(after: .imported, rules: rules, context: encrypted), [])
    }

    func testSigningTriggersInstallBeforeSourceDeletion() {
        let rules = SigningAutomationRules(installAfterSigning: true, deleteAfterSigning: true)

        XCTAssertEqual(
            SigningAutomationPlanner.actions(after: .signed, rules: rules),
            [.install, .deleteSourceArchive]
        )
    }

    func testSigningAloneNeverDeletesTheSignedArchive() {
        let rules = SigningAutomationRules(deleteAfterInstalling: true)

        XCTAssertEqual(SigningAutomationPlanner.actions(after: .signed, rules: rules), [])
    }

    func testInstallingDeletesTheSignedArchiveOnlyWhenRequested() {
        XCTAssertEqual(
            SigningAutomationPlanner.actions(
                after: .installed,
                rules: SigningAutomationRules(deleteAfterInstalling: true)
            ),
            [.deleteSignedArchive]
        )
        XCTAssertEqual(
            SigningAutomationPlanner.actions(
                after: .installed,
                rules: SigningAutomationRules(deleteAfterSigning: true)
            ),
            []
        )
    }

    func testEachRuleOnlyAffectsItsOwnStage() {
        let everything = SigningAutomationRules(
            autoSign: true,
            installAfterSigning: true,
            deleteAfterSigning: true,
            deleteAfterInstalling: true
        )

        XCTAssertEqual(SigningAutomationPlanner.actions(after: .imported, rules: everything, context: ready), [.sign])
        XCTAssertEqual(
            SigningAutomationPlanner.actions(after: .signed, rules: everything, context: ready),
            [.install, .deleteSourceArchive]
        )
        XCTAssertEqual(
            SigningAutomationPlanner.actions(after: .installed, rules: everything, context: ready),
            [.deleteSignedArchive]
        )
    }

    // MARK: - Cleanup policy

    func testOnlyFilesInsideOwnedDirectoriesAreRemovable() throws {
        let root = try temporaryDirectory()
        let owned = root.appendingPathComponent("ImportedIPAs", isDirectory: true)
        let outside = root.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: owned, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let inside = owned.appendingPathComponent("App.ipa")
        let picked = outside.appendingPathComponent("Picked.ipa")
        try Data("a".utf8).write(to: inside)
        try Data("b".utf8).write(to: picked)

        let removable = ArchiveCleanupPolicy.removable([inside, picked], within: [owned])

        XCTAssertEqual(removable.map(\.lastPathComponent), ["App.ipa"])
    }

    func testSiblingDirectoriesWithASharedPrefixAreNotInsideTheOwnedDirectory() throws {
        let root = try temporaryDirectory()
        let owned = root.appendingPathComponent("ImportedIPAs", isDirectory: true)
        let sibling = root.appendingPathComponent("ImportedIPAs-old", isDirectory: true)
        try FileManager.default.createDirectory(at: owned, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        let lookalike = sibling.appendingPathComponent("App.ipa")
        try Data("a".utf8).write(to: lookalike)

        XCTAssertEqual(ArchiveCleanupPolicy.removable([lookalike], within: [owned]), [])
    }

    func testParentTraversalCannotEscapeTheOwnedDirectory() throws {
        let root = try temporaryDirectory()
        let owned = root.appendingPathComponent("ImportedIPAs", isDirectory: true)
        try FileManager.default.createDirectory(at: owned, withIntermediateDirectories: true)
        let escaping = owned.appendingPathComponent("../Secrets.p12")

        XCTAssertEqual(ArchiveCleanupPolicy.removable([escaping], within: [owned]), [])
    }

    func testSymbolicLinksPointingOutsideAreNotRemovable() throws {
        let root = try temporaryDirectory()
        let owned = root.appendingPathComponent("SignedIPAs", isDirectory: true)
        let outside = root.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: owned, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let target = outside.appendingPathComponent("Precious.ipa")
        try Data("keep".utf8).write(to: target)
        let link = owned.appendingPathComponent("Link.ipa")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        XCTAssertEqual(ArchiveCleanupPolicy.removable([link], within: [owned]), [])
    }

    func testTheOwnedDirectoryItselfIsNeverRemovable() throws {
        let root = try temporaryDirectory()
        let owned = root.appendingPathComponent("ImportedIPAs", isDirectory: true)
        try FileManager.default.createDirectory(at: owned, withIntermediateDirectories: true)

        XCTAssertEqual(ArchiveCleanupPolicy.removable([owned], within: [owned]), [])
    }

    // MARK: - Helpers

    private func isolatedDefaults() throws -> UserDefaults {
        let name = "SigningAutomationRulesTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
        return defaults
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("AutomationRulesTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
}
