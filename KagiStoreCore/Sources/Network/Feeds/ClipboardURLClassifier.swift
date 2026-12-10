// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Actionable URL categories recognized by the clipboard suggestion surface.
public enum ClipboardURLKind: Equatable, Sendable {
    case applicationArchive(URL)
    case repositoryFeed(URL)
    case appStoreListing(URL)
}

/// Classifies a narrow set of HTTPS links without interpreting arbitrary clipboard text.
public enum ClipboardURLClassifier {
    private static let appStoreHosts: Set<String> = ["apps.apple.com", "itunes.apple.com"]

    public static func classify(_ rawValue: String) -> ClipboardURLKind? {
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count < 2_048,
              let components = URLComponents(string: value),
              let scheme = components.scheme?.lowercased(),
              scheme == "https",
              let host = components.host?.lowercased(),
              !host.isEmpty,
              let url = components.url else { return nil }
        if appStoreHosts.contains(host) { return .appStoreListing(url) }
        if url.pathExtension.lowercased() == "ipa" { return .applicationArchive(url) }
        if host == "github.com" || url.pathExtension.lowercased() == "json" {
            return .repositoryFeed(url)
        }
        return nil
    }
}
