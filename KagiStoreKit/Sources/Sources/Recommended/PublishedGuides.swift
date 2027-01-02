//
//  PublishedGuides.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// A page on the published site that explains one part of the app.
///
/// The in-app guide rows and the site share one list, so a row that says "read
/// the loopback guide" opens the page that exists. A path that the site stopped
/// serving is a dead end in a settings screen, which is the worst place to find
/// one.
public enum PublishedGuide: String, CaseIterable, Sendable, Hashable {
    case overview
    case install
    case loopback
    case shortcuts
    case help
    case terms

    /// File name on the site. The overview is the site root.
    public var fileName: String {
        self == .overview ? "index.html" : "\(rawValue).html"
    }

    /// The name shown on a settings row.
    public var title: String {
        switch self {
        case .overview: return "Overview"
        case .install: return "Installation steps"
        case .loopback: return "Connection and loopback"
        case .shortcuts: return "Shortcuts and links"
        case .help: return "Help and error numbers"
        case .terms: return "Terms and privacy"
        }
    }

    /// One line under the row, in the app's voice.
    public var detail: String {
        switch self {
        case .overview: return "What the app does, and the three ways to install it."
        case .install: return "The four steps, with every command written out."
        case .loopback: return "Keeping the local bridge up over Wi-Fi, data or a hotspot."
        case .shortcuts: return "Every link an action can open, with the phrase to say."
        case .help: return "Each error number, what it means and the smallest fix."
        case .terms: return "The licence, what the app is responsible for, and privacy."
        }
    }
}

/// Absolute addresses for the published guides.
public enum PublishedGuides {
    /// The published site's base address, with no trailing slash.
    public static let siteBaseURLString = RecommendedSources.siteBaseURLString

    /// The page for one guide, or `nil` when the base address cannot form a URL.
    public static func url(for guide: PublishedGuide) -> URL? {
        URL(string: siteBaseURLString + "/" + guide.fileName)
    }

    /// The pages a settings screen offers, in the order they are most useful.
    public static let settingsRows: [PublishedGuide] = [.install, .loopback, .shortcuts, .help]

    public static var helpURL: URL? { url(for: .help) }
    public static var shortcutsURL: URL? { url(for: .shortcuts) }
    public static var installURL: URL? { url(for: .install) }
    public static var loopbackURL: URL? { url(for: .loopback) }
}
