// Copyright (c) KagiStore. All rights reserved.

import XCTest
import Foundation
@testable import KagiStore

@MainActor
final class ClipboardWatcherTests: XCTestCase {
    func testForegroundInspectionPromptsOnlyForIPAAndRequiresExplicitImportTap() async throws {
        let defaults = try makeDefaults()
        var clipboardURL = URL(string: "https://downloads.example/guide.pdf")
        let watcher = ClipboardWatcher(defaults: defaults) { clipboardURL }
        watcher.start()

        await watcher.inspectOnForeground()
        XCTAssertNil(watcher.suggestion)

        let archiveURL = try XCTUnwrap(URL(string: "https://downloads.example/App.IPA?token=abc#download"))
        clipboardURL = archiveURL
        await watcher.inspectOnForeground()
        let suggestion = try XCTUnwrap(watcher.suggestion)
        guard case .ipaArchive(let offeredURL) = suggestion.payload else {
            return XCTFail("Expected an opt-in IPA import suggestion")
        }
        XCTAssertEqual(offeredURL, archiveURL)
        XCTAssertEqual(watcher.readSuggestedURL(for: suggestion), Optional(.ipaArchive(offeredURL)))
        XCTAssertNotNil(watcher.suggestion, "Inspection alone must not consume the prompt or start a download")
    }

    func testDismissedIPAURLDoesNotPromptAgainAfterRestartOrQueryChanges() async throws {
        let defaults = try makeDefaults()
        var clipboardURL = try XCTUnwrap(URL(string: "https://downloads.example/App.ipa?token=first"))
        let firstWatcher = ClipboardWatcher(defaults: defaults) { clipboardURL }
        firstWatcher.start()
        await firstWatcher.inspectOnForeground()
        XCTAssertNotNil(firstWatcher.suggestion)
        firstWatcher.dismiss()

        clipboardURL = try XCTUnwrap(URL(string: "https://downloads.example/Other.ipa"))
        await firstWatcher.inspectOnForeground()
        XCTAssertNotNil(firstWatcher.suggestion)
        firstWatcher.dismiss()

        let refreshedURL = try XCTUnwrap(URL(string: "https://downloads.example/App.ipa?token=rotated"))
        let restartedWatcher = ClipboardWatcher(defaults: defaults) { refreshedURL }
        restartedWatcher.start()
        await restartedWatcher.inspectOnForeground()

        XCTAssertNil(restartedWatcher.suggestion)
    }

    func testClipboardSuggestionsAreOptInByDefault() async throws {
        let defaults = try makeDefaults(enabled: nil)
        var detectorCalled = false
        var readerCalled = false
        let watcher = ClipboardWatcher(
            defaults: defaults,
            detectProbableWebURL: { detectorCalled = true; return true },
            readClipboardURL: { readerCalled = true; return nil }
        )

        XCTAssertFalse(watcher.isEnabled)
        watcher.start()
        await watcher.inspectOnForeground()
        XCTAssertFalse(detectorCalled, "Disabled clipboard prompts must not inspect pasteboard patterns")
        XCTAssertFalse(readerCalled, "Disabled clipboard prompts must not read pasteboard values")
        XCTAssertNil(watcher.suggestion)
    }

    func testClipboardPatternDetectionPrecedesAnyURLRead() async throws {
        let defaults = try makeDefaults(enabled: true)
        var calls: [String] = []
        let archiveURL = try XCTUnwrap(URL(string: "https://downloads.example/App.ipa?download=true"))
        let watcher = ClipboardWatcher(
            defaults: defaults,
            detectProbableWebURL: { calls.append("detect"); return true },
            readClipboardURL: { calls.append("read"); return archiveURL }
        )
        watcher.start()

        await watcher.inspectOnForeground()

        XCTAssertEqual(calls, ["detect", "read"])
        XCTAssertNotNil(watcher.suggestion)
    }

    func testURLReadIsSkippedWhenNoProbableWebURLPatternExists() async throws {
        let defaults = try makeDefaults(enabled: true)
        var readerCalled = false
        let watcher = ClipboardWatcher(
            defaults: defaults,
            detectProbableWebURL: { false },
            readClipboardURL: { readerCalled = true; return nil }
        )
        watcher.start()

        await watcher.inspectOnForeground()

        XCTAssertFalse(readerCalled)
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
