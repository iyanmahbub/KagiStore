//
//  SourceCatalogSearchService.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Runs catalog query work away from UI actors. Catalog values are immutable
/// and Sendable, so query cancellation or UI updates cannot mutate the index.
public actor SourceCatalogSearchService {
    public static let shared = SourceCatalogSearchService()

    public func search(
        catalog: SourceCatalog,
        query: String,
        category: AppCategory? = nil
    ) -> [SourceCatalog.Entry] {
        catalog.search(query, category: category)
    }
}
