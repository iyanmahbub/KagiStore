// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// A portal App ID with its expiration date and optional installed-bundle match.
public struct AppleIDAppIDRecord: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let identifier: String
    public let name: String
    public let expirationDate: Date?

    public init(id: String, identifier: String, name: String, expirationDate: Date?) {
        self.id = id
        self.identifier = identifier
        self.name = name
        self.expirationDate = expirationDate
    }
}

/// A locally known app bundle used to associate portal identifiers with installed apps/extensions.
public struct AppleIDInstalledBundle: Sendable, Equatable {
    public let bundleIdentifier: String
    public let displayName: String

    public init(bundleIdentifier: String, displayName: String) {
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
    }
}

public struct AppleIDAppIDInventoryItem: Sendable, Equatable, Identifiable {
    public let record: AppleIDAppIDRecord
    public let owner: AppleIDInstalledBundle?

    public var id: String { record.id }
    public var isUnused: Bool { owner == nil }

    public func daysUntilExpiry(at date: Date = .now, calendar: Calendar = .current) -> Int? {
        guard let expiry = record.expirationDate else { return nil }
        let start = calendar.startOfDay(for: date)
        let end = calendar.startOfDay(for: expiry)
        return max(0, calendar.dateComponents([.day], from: start, to: end).day ?? 0)
    }
}

/// Pure mapping and sorting logic for the Free Apple ID App ID tracker.
public enum AppleIDAppIDInventory {
    public static func map(
        _ records: [AppleIDAppIDRecord],
        to installedBundles: [AppleIDInstalledBundle],
        now: Date = .now
    ) -> [AppleIDAppIDInventoryItem] {
        let sortedBundles = installedBundles.sorted {
            if $0.bundleIdentifier.count != $1.bundleIdentifier.count {
                return $0.bundleIdentifier.count > $1.bundleIdentifier.count
            }
            return $0.bundleIdentifier < $1.bundleIdentifier
        }
        return records.map { record in
            let owner = sortedBundles.first { bundle in
                record.identifier == bundle.bundleIdentifier
                    || record.identifier.hasPrefix(bundle.bundleIdentifier + ".")
            }
            return AppleIDAppIDInventoryItem(record: record, owner: owner)
        }.sorted { lhs, rhs in
            switch (lhs.record.expirationDate, rhs.record.expirationDate) {
            case let (left?, right?) where left != right: return left < right
            case (_?, nil): return true
            case (nil, _?): return false
            default:
                if lhs.isUnused != rhs.isUnused { return !lhs.isUnused }
                return lhs.record.identifier.localizedStandardCompare(rhs.record.identifier) == .orderedAscending
            }
        }
    }

    /// Converts Developer Portal dictionaries without making assumptions about missing optional fields.
    public static func parsePortalRecords(_ values: [[String: Any]]) -> [AppleIDAppIDRecord] {
        values.compactMap { value in
            guard let identifier = value["identifier"] as? String, !identifier.isEmpty else { return nil }
            let id = (value["appIdId"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? identifier
            return AppleIDAppIDRecord(
                id: id,
                identifier: identifier,
                name: (value["name"] as? String) ?? identifier,
                expirationDate: parseDate(value["expirationDate"])
            )
        }
    }

    private static func parseDate(_ value: Any?) -> Date? {
        if let number = value as? NSNumber { return Date(timeIntervalSince1970: number.doubleValue) }
        guard let raw = value as? String else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: raw) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: raw) { return date }
        let dateOnly = DateFormatter()
        dateOnly.locale = Locale(identifier: "en_US_POSIX")
        dateOnly.timeZone = TimeZone(secondsFromGMT: 0)
        dateOnly.dateFormat = "yyyy-MM-dd"
        return dateOnly.date(from: raw)
    }
}
