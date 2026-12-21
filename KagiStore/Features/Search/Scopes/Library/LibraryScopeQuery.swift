//
//  LibraryScopeQuery.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Search scope over library entry name.
struct LibraryScopeQuery {
    let term: String

    init(_ term: String) {
        self.term = term
    }

    private func contains(_ value: String) -> Bool {
        guard !term.isEmpty else { return true }
        return value.range(of: term, options: [.caseInsensitive]) != nil
    }

    func matches(entryName: String) -> Bool {
        contains(entryName)
    }
}
