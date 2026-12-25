//
//  AppsScopeQuery.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import KagiStoreKit

/// Search scope over app identity and feed-published descriptive metadata.
struct AppsScopeQuery {
    let term: String

    init(_ term: String) {
        self.term = term
    }

    private func contains(_ value: String?) -> Bool {
        guard !term.isEmpty else { return true }
        return value?.range(of: term, options: [.caseInsensitive]) != nil
    }

    func matches(
        appName: String, bundleIdentifier: String,
        developerName: String? = nil, subtitle: String? = nil,
        category: AppCategory? = nil
    ) -> Bool {
        contains(appName) || contains(bundleIdentifier)
            || contains(developerName) || contains(subtitle)
            || (category?.matchesSearchTerm(term) ?? false)
    }
}
