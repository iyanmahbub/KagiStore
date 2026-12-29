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

@MainActor
private enum ClipboardPatternDetector {
    /// Asks the pasteboard *whether* it looks like a web address, which the
    /// system answers without handing over the contents. Still a pasteboard
    /// call, so it happens only for a person who turned auto-detect on.
    static func detectProbableWebURL(on pasteboard: UIPasteboard) async -> Bool {
        await withCheckedContinuation { continuation in
            pasteboard.detectPatterns(for: [.probableWebURL]) { result in
                switch result {
                case .success(let patterns):
                    continuation.resume(returning: patterns.contains(.probableWebURL))
                case .failure:
                    continuation.resume(returning: false)
                }
            }
        }
    }
}

/// Watches the clipboard for a store link, for people who asked it to.
///
/// Off by default, and off means *off*: with auto-detect disabled nothing in
/// this type touches `UIPasteboard` — not on launch, not on foreground, not to
/// ask whether the content merely looks like a URL. That matters because iOS
/// shows a paste banner for the read, and a banner on every launch is a worse
/// experience than never being offered a link. When it is on, detection runs one
/// cheap pattern probe and, only if that says "web address", reads the string
/// once, classifies it, and offers a pill.
///
/// The pasteboard is also never the *action*: the pill offers, and the person
/// decides. Anything typed by hand — the sheets' own paste buttons — goes
/// through the same classifier, so a pasted link behaves identically whether it
/// arrived automatically or on demand.
@MainActor @Observable
final class ClipboardWatcher {
    struct Suggestion: Equatable, Identifiable {
        let id = UUID()
        let link: ClipboardLink
        let detectedAt: Date?

        init(link: ClipboardLink, detectedAt: Date? = .now) {
            self.link = link
            self.detectedAt = detectedAt
        }

        /// The headline the pill shows, in the store's voice.
        var title: String {
            switch link {
            case .package: return "Copied link detected"
            case .repository: return "Copied repository detected"
            case .deepLink: return "Copied KagiStore link detected"
            }
        }

        /// What the primary button does.
        var actionTitle: String {
            switch link {
            case .package: return "Import or Sign"
            case .repository: return "Add Source"
            case .deepLink: return "Open"
            }
        }
    }

    private(set) var suggestion: Suggestion?
    private(set) var isWatching = false

    /// The opt-in flag. Named for what it does, and stored where the Settings
    /// toggle and this watcher agree on it.
    static let autoDetectKey = "kagi.clipboard.autoDetect"
    /// Pre-2026 key, migrated once so a person's earlier choice survives.
    static let legacyEnabledKey = "clipboardWatcherEnabled"
    private static let autoDetectMigrationKey = "clipboardWatcher.autoDetectKeyMigrated.v1"
    private static let promptedKeysKey = "clipboardWatcherPromptedLinkKeys.v2"
    static let legacyPromptedIPAURLKeysKey = "clipboardWatcherPromptedIPAURLKeys.v1"
    static let legacyLastPromptedIPAURLKey = "clipboardWatcherLastPromptedIPAURL"

    private let defaults: UserDefaults
    private let detectProbableWebURL: @MainActor () async -> Bool
    private let readClipboardText: @MainActor () -> String?
    private let clipboardChangeCount: @MainActor () -> Int
    private var lastInspectedChangeCount: Int?
    private var promptedKeys: [String]

    private static let maximumRememberedKeys = 64

    init(pasteboard: UIPasteboard = .general, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.detectProbableWebURL = {
            await ClipboardPatternDetector.detectProbableWebURL(on: pasteboard)
        }
        self.readClipboardText = { pasteboard.string }
        self.clipboardChangeCount = { pasteboard.changeCount }
        self.promptedKeys = Self.savedPromptedKeys(from: defaults)
        migrateToAutoDetectKeyIfNeeded()
    }

    /// Injection seams make it possible to verify that no read happens while
    /// auto-detect is off, and that detection precedes any pasteboard read.
    init(
        defaults: UserDefaults = .standard,
        detectProbableWebURL: @escaping @MainActor () async -> Bool = { true },
        readClipboardText: @escaping @MainActor () -> String?,
        clipboardChangeCount: @escaping @MainActor () -> Int = { 0 }
    ) {
        self.defaults = defaults
        self.detectProbableWebURL = detectProbableWebURL
        self.readClipboardText = readClipboardText
        self.clipboardChangeCount = clipboardChangeCount
        self.promptedKeys = Self.savedPromptedKeys(from: defaults)
        migrateToAutoDetectKeyIfNeeded()
    }

    private static func savedPromptedKeys(from defaults: UserDefaults) -> [String] {
        if let keys = defaults.stringArray(forKey: promptedKeysKey) {
            return keys
        }
        if let keys = defaults.stringArray(forKey: legacyPromptedIPAURLKeysKey) {
            return keys.map { "package:" + $0 }
        }
        return defaults.string(forKey: legacyLastPromptedIPAURLKey).map { ["package:" + $0] } ?? []
    }

    /// Carries the previous opt-in key across, once.
    ///
    /// The old key was written by an earlier build that shipped default-on and
    /// then migrated itself to off; a person who deliberately switched it back
    /// on keeps that choice instead of being reset to off.
    func migrateToAutoDetectKeyIfNeeded() {
        guard !defaults.bool(forKey: Self.autoDetectMigrationKey) else { return }
        if defaults.object(forKey: Self.autoDetectKey) == nil,
            let legacy = defaults.object(forKey: Self.legacyEnabledKey) as? Bool
        {
            defaults.set(legacy, forKey: Self.autoDetectKey)
        }
        defaults.set(true, forKey: Self.autoDetectMigrationKey)
    }

    /// Auto-detect is opt-in: absent means off.
    var isEnabled: Bool {
        defaults.object(forKey: Self.autoDetectKey) as? Bool ?? false
    }

    /// Kept for callers written against the old name.
    var autoDetectEnabled: Bool { isEnabled }

    func setAutoDetect(_ enabled: Bool) {
        defaults.set(enabled, forKey: Self.autoDetectKey)
        if enabled {
            start()
        } else {
            stop()
        }
    }

    /// Alias kept for the Settings screen's earlier binding.
    func setEnabled(_ enabled: Bool) { setAutoDetect(enabled) }

    func start() {
        guard isEnabled, !isWatching else { return }
        isWatching = true
    }

    /// Stops watching and forgets the last change count, so turning auto-detect
    /// back on inspects the clipboard afresh rather than trusting a stale count.
    func stop() {
        lastInspectedChangeCount = nil
        suggestion = nil
        isWatching = false
    }

    /// The one place the pasteboard is read for detection, and only when the
    /// person turned auto-detect on.
    func inspectOnForeground() async {
        guard isEnabled else {
            // Nothing to do, and nothing to read: this early return is what keeps
            // launch and foreground free of paste banners.
            return
        }
        guard isWatching else { start(); return }
        let changeCount = clipboardChangeCount()
        guard lastInspectedChangeCount != changeCount else { return }
        lastInspectedChangeCount = changeCount
        guard await detectProbableWebURL() else { return }
        guard let text = readClipboardText(), let link = ClipboardLink.classify(text) else { return }
        guard remember(link.deduplicationKey) else { return }
        suggestion = Suggestion(link: link)
    }

    /// Classifies text the person handed over explicitly — a paste button, a
    /// typed field — without consulting the pasteboard at all.
    @discardableResult
    func accept(_ text: String) -> Suggestion? {
        guard let link = ClipboardLink.classify(text) else {
            suggestion = nil
            return nil
        }
        remember(link.deduplicationKey)
        let accepted = Suggestion(link: link)
        suggestion = accepted
        return accepted
    }

    private func remember(_ key: String) -> Bool {
        guard !promptedKeys.contains(key) else { return false }
        promptedKeys.append(key)
        if promptedKeys.count > Self.maximumRememberedKeys {
            promptedKeys.removeFirst(promptedKeys.count - Self.maximumRememberedKeys)
        }
        defaults.set(promptedKeys, forKey: Self.promptedKeysKey)
        return true
    }

    func dismiss() {
        suggestion = nil
    }

    /// Returns the link the pill offered; it never re-reads the pasteboard.
    func readSuggestedLink(for requested: Suggestion) -> ClipboardLink? {
        guard suggestion?.id == requested.id else { return nil }
        return requested.link
    }
}
