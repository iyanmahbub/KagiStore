//
//  RecentSearchesStore.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Most-recent search terms, persisted in UserDefaults and capped so
/// the list stays useful.
final class RecentSearchesStore: ObservableObject {
    static let defaultLimit = 10

    @Published private(set) var terms: [String]

    private let defaults: UserDefaults
    private let storageKey: String
    private let limit: Int

    init(
        defaults: UserDefaults = .standard,
        storageKey: String = "recentSearches",
        limit: Int = RecentSearchesStore.defaultLimit
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
        self.limit = max(1, limit)
        let stored = defaults.stringArray(forKey: storageKey) ?? []
        var seen = Set<String>()
        self.terms = Array(
            stored.compactMap { raw in
                let term = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !term.isEmpty, seen.insert(term.lowercased()).inserted else { return nil }
                return term
            }.prefix(self.limit))
        if self.terms != stored {
            defaults.set(self.terms, forKey: storageKey)
        }
    }

    /// Records a term at the front, de-duplicated and trimmed.
    func record(_ raw: String) {
        let term = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        terms.removeAll { $0.caseInsensitiveCompare(term) == .orderedSame }
        terms.insert(term, at: 0)
        if terms.count > limit {
            terms = Array(terms.prefix(limit))
        }
        defaults.set(terms, forKey: storageKey)
    }

    func remove(_ term: String) {
        terms.removeAll { $0.caseInsensitiveCompare(term) == .orderedSame }
        defaults.set(terms, forKey: storageKey)
    }

    func clear() {
        terms.removeAll()
        defaults.removeObject(forKey: storageKey)
    }
}
