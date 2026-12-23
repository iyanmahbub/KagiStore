//
//  StoreCollection.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// A user-curated collection of catalog app identifiers.
///
/// Collections store stable bundle identifiers rather than copied app
/// metadata, so a feed refresh updates each collection's displayed details.
public struct StoreCollection: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public var name: String
    public private(set) var bundleIdentifiers: [String]

    public init(
        id: UUID = UUID(),
        name: String,
        bundleIdentifiers: [String] = []
    ) {
        self.id = id
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var seen = Set<String>()
        self.bundleIdentifiers = bundleIdentifiers.filter {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && seen.insert($0).inserted
        }
    }

    /// Adds an app to the collection once. Returns false for blank or duplicate identifiers.
    @discardableResult
    public mutating func add(bundleIdentifier: String) -> Bool {
        guard !bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            !bundleIdentifiers.contains(bundleIdentifier)
        else { return false }
        bundleIdentifiers.append(bundleIdentifier)
        return true
    }

    /// Removes an app by its stable bundle identifier.
    @discardableResult
    public mutating func remove(bundleIdentifier: String) -> Bool {
        guard let index = bundleIdentifiers.firstIndex(of: bundleIdentifier) else { return false }
        bundleIdentifiers.remove(at: index)
        return true
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, bundleIdentifiers
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try container.decode(UUID.self, forKey: .id),
            name: try container.decode(String.self, forKey: .name),
            bundleIdentifiers: try container.decode([String].self, forKey: .bundleIdentifiers))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(bundleIdentifiers, forKey: .bundleIdentifiers)
    }
}
