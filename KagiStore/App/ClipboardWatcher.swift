// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Observation
import UIKit

/// Detects likely web URLs without reading their contents until the user chooses to use them.
@MainActor @Observable
final class ClipboardWatcher {
    enum Payload: Equatable, Sendable {
        case pendingWebURL
        case repositoryFeed(URL)
        case ipaArchive(URL)
        case appStoreListing(URL)

        var title: String {
            switch self {
            case .pendingWebURL: "Review Clipboard Link"
            case .repositoryFeed: "Add repository"
            case .ipaArchive: "Download IPA"
            case .appStoreListing: "Open App Store listing"
            }
        }

        var symbol: String {
            switch self {
            case .pendingWebURL: "doc.on.clipboard"
            case .repositoryFeed: "antenna.radiowaves.left.and.right"
            case .ipaArchive: "arrow.down.circle"
            case .appStoreListing: "bag"
            }
        }
    }

    struct Suggestion: Equatable, Identifiable {
        let id = UUID()
        let payload: Payload
        let detectedAt: Date
    }

    private(set) var suggestion: Suggestion?
    private(set) var isWatching = false

    private let pasteboard: UIPasteboard
    private let defaults: UserDefaults
    private var pollTask: Task<Void, Never>?
    private var lastChangeCount: Int
    private var dismissalWindow: [String: Date] = [:]
    private let pollInterval: Duration = .seconds(2)

    init(pasteboard: UIPasteboard = .general, defaults: UserDefaults = .standard) {
        self.pasteboard = pasteboard
        self.defaults = defaults
        self.lastChangeCount = pasteboard.changeCount
    }

    var isEnabled: Bool {
        defaults.object(forKey: Self.enabledKey) as? Bool ?? true
    }

    static let enabledKey = "clipboardWatcherEnabled"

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
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: self?.pollInterval ?? .seconds(2))
                guard let self, !Task.isCancelled else { return }
                await self.poll()
            }
        }
    }

    func stop() {
        isWatching = false
        pollTask?.cancel()
        pollTask = nil
    }

    func dismiss() {
        if let suggestion {
            dismissalWindow[Self.cacheKey(for: suggestion.payload)] = .now
        }
        suggestion = nil
    }

    /// Uses UIKit's privacy-preserving pattern detector. This never reads clipboard text.
    func poll() async {
        guard isEnabled, pasteboard.changeCount != lastChangeCount else { return }
        lastChangeCount = pasteboard.changeCount
        guard await ClipboardPatternDetector.detectProbableWebURL(in: pasteboard) else { return }
        propose(.pendingWebURL)
    }

    /// Reads the URL only after the user explicitly taps the suggestion.
    func readSuggestedURL(for requested: Suggestion) -> Payload? {
        guard suggestion?.id == requested.id,
              requested.payload == .pendingWebURL,
              let raw = pasteboard.string,
              let payload = classify(raw.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }
        return payload
    }

    private func propose(_ payload: Payload) {
        let key = Self.cacheKey(for: payload)
        if let dismissed = dismissalWindow[key], Date.now.timeIntervalSince(dismissed) < 900 { return }
        suggestion = Suggestion(payload: payload, detectedAt: .now)
    }

    func classify(_ raw: String) -> Payload? {
        guard let kind = ClipboardURLClassifier.classify(raw) else { return nil }
        return switch kind {
        case .applicationArchive(let url): .ipaArchive(url)
        case .repositoryFeed(let url): .repositoryFeed(url)
        case .appStoreListing(let url): .appStoreListing(url)
        }
    }

    private static func cacheKey(for payload: Payload) -> String {
        switch payload {
        case .pendingWebURL: "pending-web-url"
        case .repositoryFeed(let url), .ipaArchive(let url), .appStoreListing(let url): url.absoluteString
        }
    }
}
