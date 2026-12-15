// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Observation
import UIKit

/// Offers a one-time, user-confirmed import when a direct IPA URL is on the clipboard.
@MainActor @Observable
final class ClipboardWatcher {
    enum Payload: Equatable, Sendable {
        case ipaArchive(URL)
    }

    struct Suggestion: Equatable, Identifiable {
        let id = UUID()
        let payload: Payload
        let detectedAt: Date
    }

    private(set) var suggestion: Suggestion?
    private(set) var isWatching = false

    private let defaults: UserDefaults
    private let readClipboardURL: @MainActor () -> URL?
    private var promptTracker: ClipboardIPAPromptTracker

    static let enabledKey = "clipboardWatcherEnabled"
    private static let optInMigrationKey = "clipboardWatcher.optInDefault.migrated"
    static let promptedIPAURLKeysKey = "clipboardWatcherPromptedIPAURLKeys.v1"
    static let legacyLastPromptedIPAURLKey = "clipboardWatcherLastPromptedIPAURL"

    init(pasteboard: UIPasteboard = .general, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.readClipboardURL = { pasteboard.url }
        self.promptTracker = ClipboardIPAPromptTracker(
            promptedURLKeys: Self.savedPromptedURLKeys(from: defaults)
        )
    }

    /// Injection seam for deterministic app-level tests; production reads only UIPasteboard's URL item.
    init(defaults: UserDefaults = .standard, readClipboardURL: @escaping @MainActor () -> URL?) {
        self.defaults = defaults
        self.readClipboardURL = readClipboardURL
        self.promptTracker = ClipboardIPAPromptTracker(
            promptedURLKeys: Self.savedPromptedURLKeys(from: defaults)
        )
    }

    private static func savedPromptedURLKeys(from defaults: UserDefaults) -> [String] {
        if let keys = defaults.stringArray(forKey: promptedIPAURLKeysKey) {
            return keys
        }
        return defaults.string(forKey: legacyLastPromptedIPAURLKey).map { [$0] } ?? []
    }

    var isEnabled: Bool {
        defaults.object(forKey: Self.enabledKey) as? Bool ?? false
    }

    /// Migrates the former default-on behavior to opt-in once, preserving later user choices.
    func migrateToOptInDefaultIfNeeded() {
        guard !defaults.bool(forKey: Self.optInMigrationKey) else { return }
        defaults.set(false, forKey: Self.enabledKey)
        defaults.set(true, forKey: Self.optInMigrationKey)
    }

    func setEnabled(_ enabled: Bool) {
        defaults.set(enabled, forKey: Self.enabledKey)
        if enabled {
            start()
        } else {
            stop()
        }
    }

    func start() {
        guard isEnabled else { return }
        isWatching = true
    }

    func stop() {
        isWatching = false
        suggestion = nil
    }

    /// Checks only on foreground activation, and never downloads until the user accepts the banner.
    func inspectOnForeground() {
        guard isEnabled, isWatching,
              let clipboardURL = readClipboardURL(),
              let url = promptTracker.nextPromptURL(for: clipboardURL.absoluteString) else {
            return
        }
        defaults.set(promptTracker.promptedURLKeys, forKey: Self.promptedIPAURLKeysKey)
        suggestion = Suggestion(payload: .ipaArchive(url), detectedAt: .now)
    }

    func dismiss() {
        suggestion = nil
    }

    /// Returns the URL that was offered; it does not re-read the pasteboard or initiate a download.
    func readSuggestedURL(for requested: Suggestion) -> Payload? {
        guard suggestion?.id == requested.id,
              case .ipaArchive(let url) = requested.payload else {
            return nil
        }
        return .ipaArchive(url)
    }
}
