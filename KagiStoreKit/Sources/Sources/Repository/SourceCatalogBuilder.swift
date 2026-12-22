//
//  SourceCatalogBuilder.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
/// Serializes the CPU work of merging parsed feeds away from SwiftUI's main
/// actor. A catalog is an immutable Sendable snapshot after construction.
public actor SourceCatalogBuilder {
    public static let shared = SourceCatalogBuilder()

    public init() {}

    public func build(sources: [AppSource]) -> SourceCatalog {
        SourceCatalog(sources: sources)
    }
}
