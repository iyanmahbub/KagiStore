//
//  ClipboardWatcher.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import Observation
import UIKit
import KagiStoreKit

private enum ClipboardPatternCompletion {
    nonisolated static func make(
        continuation: CheckedContinuation<Bool, Never>
    ) -> @Sendable (Result<Set<UIPasteboard.DetectionPattern>, any Error>) -> Void {
        { result in
            switch result {
            case .success(let patterns):
                continuation.resume(returning: patterns.contains(.probableWebURL))
            case .failure:
                continuation.resume(returning: false)
            }
        }
    }
}

@MainActor
private enum ClipboardPatternDetector {
    static func detectProbableWebURL(on pasteboard: UIPasteboard) async -> Bool {
        await withCheckedContinuation { continuation in
            pasteboard.detectPatterns(
                for: [.probableWebURL],
                completionHandler: ClipboardPatternCompletion.make(continuation: continuation)
            )
        }
    }
}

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
    private let detectProbableWebURL: @MainActor () async -> Bool
    private let readClipboardURL: @MainActor () -> URL?
    private let clipboardChangeCount: @MainActor () -> Int
    private var lastInspectedChangeCount: Int?
    private var promptTracker: ClipboardIPAPromptTracker

    static let enabledKey = "clipboardWatcherEnabled"
    private static let optInMigrationKey = "clipboardWatcher.optInDefault.migrated"
    static let promptedIPAURLKeysKey = "clipboardWatcherPromptedIPAURLKeys.v1"
    static let legacyLastPromptedIPAURLKey = "clipboardWatcherLastPromptedIPAURL"

    init(pasteboard: UIPasteboard = .general, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.detectProbableWebURL = {
            await ClipboardPatternDetector.detectProbableWebURL(on: pasteboard)
        }
        self.readClipboardURL = { pasteboard.url }
        self.clipboardChangeCount = { pasteboard.changeCount }
        self.promptTracker = ClipboardIPAPromptTracker(
            promptedURLKeys: Self.savedPromptedURLKeys(from: defaults)
        )
    }

    /// Injection seams make it possible to verify that detection precedes any pasteboard read.
    init(
        defaults: UserDefaults = .standard,
        detectProbableWebURL: @escaping @MainActor () async -> Bool = { true },
        readClipboardURL: @escaping @MainActor () -> URL?,
        clipboardChangeCount: @escaping @MainActor () -> Int = { 0 }
    ) {
        self.defaults = defaults
        self.detectProbableWebURL = detectProbableWebURL
        self.readClipboardURL = readClipboardURL
        self.clipboardChangeCount = clipboardChangeCount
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
        guard isEnabled, !isWatching else { return }
        isWatching = true
    }

    func stop() {
        guard isWatching || suggestion != nil else { return }
        isWatching = false
        suggestion = nil
    }

    /// Detects URL-shaped content without reading pasteboard values; only opted-in sessions inspect a URL.
    func inspectOnForeground() async {
        guard isEnabled, isWatching else { return }
        let changeCount = clipboardChangeCount()
        guard lastInspectedChangeCount != changeCount else { return }
        lastInspectedChangeCount = changeCount
        guard await detectProbableWebURL() else { return }
        guard let clipboardURL = readClipboardURL(),
            let url = promptTracker.nextPromptURL(for: clipboardURL.absoluteString)
        else {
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
            case .ipaArchive(let url) = requested.payload
        else {
            return nil
        }
        return .ipaArchive(url)
    }
}
