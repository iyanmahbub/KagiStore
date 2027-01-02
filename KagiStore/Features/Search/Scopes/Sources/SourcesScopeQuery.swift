//
//  SourcesScopeQuery.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Search scope over repository identity. Only the display name and host are
/// indexed: credentials, paths, query parameters, and fragments may contain
/// feed access tokens and are deliberately excluded.
struct SourcesScopeQuery {
    let term: String

    init(_ term: String) {
        self.term = term
    }

    private func contains(_ value: String) -> Bool {
        guard !term.isEmpty else { return true }
        return value.range(of: term, options: [.caseInsensitive]) != nil
    }

    func matches(sourceName: String, feedURL: URL? = nil) -> Bool {
        contains(sourceName) || contains(feedURL?.host ?? "")
    }
}
