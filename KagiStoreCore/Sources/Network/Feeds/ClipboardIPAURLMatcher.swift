// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// A direct IPA URL plus a stable key that ignores transient query and fragment data.
public struct ClipboardIPAURLMatch: Equatable, Sendable {
    public let url: URL
    public let deduplicationKey: String

    public init(url: URL, deduplicationKey: String) {
        self.url = url
        self.deduplicationKey = deduplicationKey
    }
}

/// Matches HTTPS clipboard URLs whose path ends in `.ipa`, independent of URL query or fragment.
public enum ClipboardIPAURLMatcher {
    public static func match(_ rawValue: String) -> ClipboardIPAURLMatch? {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count < 2_048,
              var components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              let host = components.host,
              !host.isEmpty,
              components.path.lowercased().hasSuffix(".ipa"),
              let url = components.url else {
            return nil
        }

        components.scheme = components.scheme?.lowercased()
        components.host = host.lowercased()
        components.query = nil
        components.fragment = nil
        guard let key = components.string else { return nil }
        return ClipboardIPAURLMatch(url: url, deduplicationKey: key)
    }
}

/// Suppresses repeat prompts for the most recently offered IPA URL.
public struct ClipboardIPAPromptTracker: Equatable, Sendable {
    public private(set) var lastPromptedURLKey: String?

    public init(lastPromptedURLKey: String? = nil) {
        self.lastPromptedURLKey = lastPromptedURLKey
    }

    /// Returns the original download URL once per canonical URL, preserving signed query parameters.
    public mutating func nextPromptURL(for rawValue: String) -> URL? {
        guard let match = ClipboardIPAURLMatcher.match(rawValue),
              match.deduplicationKey != lastPromptedURLKey else {
            return nil
        }
        lastPromptedURLKey = match.deduplicationKey
        return match.url
    }
}
