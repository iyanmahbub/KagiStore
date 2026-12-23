//
//  SourcesScopeQuery.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Search scope over repository identity without indexing URL credentials,
/// query parameters, or fragments that may contain feed access tokens.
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
        contains(sourceName)
            || contains(feedURL?.host ?? "")
            || contains(feedURL?.path ?? "")
    }
}
