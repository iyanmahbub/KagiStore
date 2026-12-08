// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Observation
import UIKit

/// Watches the pasteboard for repository JSON or IPA URLs copied outside the app.
///
/// iOS shows its own paste notification on read, so the watcher only inspects the
/// advertised pasteboard types first and never reads the payload until the user taps
/// the surfaced suggestion.
@MainActor @Observable
final class ClipboardWatcher {
    /// The kind of actionable payload detected on the pasteboard.
    enum Payload: Equatable, Sendable {
        case repositoryFeed(URL)
        case ipaArchive(URL)
        case pairingFile(Data)

        var title: String {
            switch self {
            case .repositoryFeed: "Add repository"
            case .ipaArchive: "Download IPA"
            case .pairingFile: "Import pairing file"
            }
        }
        var symbol: String {
            switch self {
            case .repositoryFeed: "antenna.radiowaves.left.and.right"
            case .ipaArchive: "arrow.down.circle"
            case .pairingFile: "doc.badge.arrow.up"
            }
        }
    }

    /// Detection result offered as a banner action.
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
    /// Suppresses re-suggesting the same URL for a while after dismissal.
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
                self.poll()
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

    /// Inspects typed pasteboard values without reading arbitrary text.
    func poll() {
        guard isEnabled, pasteboard.changeCount != lastChangeCount else { return }
        lastChangeCount = pasteboard.changeCount

        if pasteboard.hasStrings, let string = pasteboard.string?.trimmingCharacters(in: .whitespacesAndNewlines),
           let payload = classify(string) {
            propose(payload)
        } else if pasteboard.hasURLs, let url = pasteboard.url, let payload = classify(url.absoluteString) {
            propose(payload)
        } else if pasteboard.contains(pasteboardTypes: [UTTypeSymbols.remotePairing]),
                  let data = pasteboard.data(forPasteboardType: UTTypeSymbols.remotePairing) {
            propose(.pairingFile(data))
        }
    }

    private func propose(_ payload: Payload) {
        let key = Self.cacheKey(for: payload)
        if let dismissed = dismissalWindow[key], Date.now.timeIntervalSince(dismissed) < 900 { return }
        suggestion = Suggestion(payload: payload, detectedAt: .now)
    }

    /// Conservative classification: only URLs with a known shape become suggestions.
    func classify(_ raw: String) -> Payload? {
        // Pairing records are large base64 blobs; never auto-classify them from text.
        guard raw.count < 2_048, let url = URL(string: raw), let scheme = url.scheme?.lowercased() else { return nil }
        guard scheme == "https" || scheme == "http" else { return nil }
        let pathExtension = url.pathExtension.lowercased()
        if pathExtension == "ipa" { return .ipaArchive(url) }
        if url.host?.lowercased() == "github.com" { return .repositoryFeed(url) }
        if pathExtension == "json" || pathExtension.isEmpty {
            return .repositoryFeed(url)
        }
        return nil
    }

    private static func cacheKey(for payload: Payload) -> String {
        switch payload {
        case .repositoryFeed(let url), .ipaArchive(let url): url.absoluteString
        case .pairingFile: "pairing"
        }
    }
}

/// Pasteboard type identifiers used by pairing-file handoff.
private enum UTTypeSymbols {
    static let remotePairing = "com.apple.mobiledevice.pairing-record"
}
