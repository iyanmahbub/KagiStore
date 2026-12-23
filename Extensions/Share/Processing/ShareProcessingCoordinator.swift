//
//  ShareProcessingCoordinator.swift
//  KagiStoreShare
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import KagiStoreKit

/// Validates staged share payloads and builds the handoff link the
/// host app claims. No extension APIs — the contract stays testable
/// outside the share UI; staging itself delegates to the kit's
/// `ShareStaging`.
enum ShareProcessingCoordinator {
    /// Copies a shared file into the app-group inbox and returns its
    /// ticket; nil when the group is unavailable or the copy fails.
    static func stage(
        fileAt url: URL,
        filename: String? = nil
    ) -> String? {
        try? ShareStaging.stage(fileAt: url, filename: filename)
    }

    /// Builds `kagistore://import?tickets=…&link=…`; returns nil
    /// when there is nothing to hand off.
    static func deepLink(
        tickets: [String],
        link: URL?
    ) -> URL? {
        guard !tickets.isEmpty || link != nil,
            let scheme = BrandingConfiguration.urlScheme
        else { return nil }
        var components = URLComponents()
        components.scheme = scheme
        components.host = "import"
        var query: [URLQueryItem] = []
        if !tickets.isEmpty {
            query.append(
                URLQueryItem(
                    name: "tickets",
                    value: tickets.joined(separator: ",")))
        }
        if let link {
            query.append(
                URLQueryItem(
                    name: "link",
                    value: link.absoluteString))
        }
        components.queryItems = query
        return components.url
    }

    /// Web links travel in the URL itself; everything else must have
    /// gone through the file inbox first.
    static func isWebLink(_ url: URL) -> Bool {
        let scheme = url.scheme?.lowercased()
        return scheme == "https" || scheme == "http"
    }
}
