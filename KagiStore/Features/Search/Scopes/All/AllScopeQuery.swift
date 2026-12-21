//
//  AllScopeQuery.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Search scope over any field.
struct AllScopeQuery {
    let term: String

    init(_ term: String) {
        self.term = term
    }

    private func contains(_ value: String) -> Bool {
        guard !term.isEmpty else { return true }
        return value.range(of: term, options: [.caseInsensitive]) != nil
    }

    func matches(appName: String, sourceName: String, certificateName: String) -> Bool {
        contains(appName) || contains(sourceName) || contains(certificateName)
    }
}
