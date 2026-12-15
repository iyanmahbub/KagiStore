// Copyright (c) KagiStore. All rights reserved.

import XCTest
import Foundation
@testable import KagiStore

@MainActor
final class ClipboardWatcherTests: XCTestCase {
    func testForegroundInspectionPromptsOnlyForIPAAndRequiresExplicitImportTap() throws {
        let defaults = try makeDefaults()
        var clipboardURL = URL(string: "https://downloads.example/guide.pdf")
        let watcher = ClipboardWatcher(defaults: defaults) { clipboardURL }
        watcher.start()

        watcher.inspectOnForeground()
        XCTAssertNil(watcher.suggestion)

        let archiveURL = try XCTUnwrap(URL(string: "https://downloads.example/App.IPA?token=abc#download"))
        clipboardURL = archiveURL
        watcher.inspectOnForeground()
        let suggestion = try XCTUnwrap(watcher.suggestion)
        guard case .ipaArchive(let offeredURL) = suggestion.payload else {
            return XCTFail("Expected an opt-in IPA import suggestion")
        }
        XCTAssertEqual(offeredURL, archiveURL)
        XCTAssertEqual(watcher.readSuggestedURL(for: suggestion), Optional(.ipaArchive(offeredURL)))
        XCTAssertNotNil(watcher.suggestion, "Inspection alone must not consume the prompt or start a download")
    }

    func testDismissedIPAURLDoesNotPromptAgainAfterRestartOrQueryChanges() throws {
        let defaults = try makeDefaults()
        var clipboardURL = try XCTUnwrap(URL(string: "https://downloads.example/App.ipa?token=first"))
        let firstWatcher = ClipboardWatcher(defaults: defaults) { clipboardURL }
        firstWatcher.start()
        firstWatcher.inspectOnForeground()
        XCTAssertNotNil(firstWatcher.suggestion)
        firstWatcher.dismiss()

        clipboardURL = try XCTUnwrap(URL(string: "https://downloads.example/Other.ipa"))
        firstWatcher.inspectOnForeground()
        XCTAssertNotNil(firstWatcher.suggestion)
        firstWatcher.dismiss()

        let refreshedURL = try XCTUnwrap(URL(string: "https://downloads.example/App.ipa?token=rotated"))
        let restartedWatcher = ClipboardWatcher(defaults: defaults) { refreshedURL }
        restartedWatcher.start()
        restartedWatcher.inspectOnForeground()

        XCTAssertNil(restartedWatcher.suggestion)
    }

    func testClipboardSuggestionsAreOptInByDefault() throws {
        let defaults = try makeDefaults(enabled: nil)
        let watcher = ClipboardWatcher(defaults: defaults) { nil }

        XCTAssertFalse(watcher.isEnabled)
        watcher.start()
        watcher.inspectOnForeground()
        XCTAssertNil(watcher.suggestion)
    }

    func testMigrationDisablesPreviousDefaultOnButPreservesLaterOptIn() throws {
        let defaults = try makeDefaults()
        let watcher = ClipboardWatcher(defaults: defaults) { nil }

        watcher.migrateToOptInDefaultIfNeeded()
        XCTAssertFalse(watcher.isEnabled)

        watcher.setEnabled(true)
        watcher.migrateToOptInDefaultIfNeeded()
        XCTAssertTrue(watcher.isEnabled)
    }

    private func makeDefaults(enabled: Bool? = true) throws -> UserDefaults {
        let suiteName = "ClipboardWatcherTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        if let enabled {
            defaults.set(enabled, forKey: ClipboardWatcher.enabledKey)
        }
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        return defaults
    }
}
