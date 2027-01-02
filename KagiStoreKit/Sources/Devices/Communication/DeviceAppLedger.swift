//
//  DeviceAppLedger.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Durable, device-scoped history of apps observed in authenticated device listings.
///
/// A Library entry describes a package and its lifecycle in KagiStore. This
/// ledger separately records what each individual device reported, so reading
/// one phone never overwrites the history of another. Absence is recorded only
/// from a complete listing; partial listings can add positive observations but
/// cannot remove them.
public struct DeviceAppLedger: Codable, Sendable, Equatable {
    public struct App: Codable, Sendable, Equatable, Identifiable {
        public let bundleIdentifier: String
        public var name: String
        public var versionString: String?
        public var buildVersion: String?
        public let firstSeenAt: Date
        public var lastSeenAt: Date
        public var isPresent: Bool

        public var id: String { bundleIdentifier }
    }

    public struct Device: Codable, Sendable, Equatable, Identifiable {
        public let deviceUDID: String
        public var lastObservedAt: Date
        public var lastListingWasComplete: Bool
        public var apps: [App]

        public var id: String { deviceUDID }
    }

    /// A flattened app observation suitable for a Library detail screen.
    public struct Installation: Sendable, Equatable, Identifiable {
        public let deviceUDID: String
        public let bundleIdentifier: String
        public let name: String
        public let versionString: String?
        public let buildVersion: String?
        public let firstSeenAt: Date
        public let lastSeenAt: Date
        public let isPresent: Bool
        public let lastListingWasComplete: Bool

        public var id: String { deviceUDID }
    }

    public enum LedgerError: Error, Equatable, Sendable {
        case invalidDeviceIdentifier
        case listingTooLarge
        case invalidPersistedStructure
    }

    public static let currentSchemaVersion = 1
    public static let maximumDevices = 32
    public static let maximumAppsPerDevice = 10_000

    public private(set) var schemaVersion: Int
    public private(set) var devices: [Device]

    public init() {
        schemaVersion = Self.currentSchemaVersion
        devices = []
    }

    /// Applies one accepted listing. The caller must already have checked
    /// device/session identity and listing freshness.
    @discardableResult
    public mutating func apply(page: DeviceListingPage) throws -> Bool {
        let identifier = page.deviceUDID.trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
        guard !identifier.isEmpty, identifier.count <= 256 else {
            throw LedgerError.invalidDeviceIdentifier
        }
        guard page.apps.count <= Self.maximumAppsPerDevice else {
            throw LedgerError.listingTooLarge
        }

        if let existing = devices.first(where: { $0.deviceUDID == identifier }),
            page.retrievedAt <= existing.lastObservedAt
        {
            return false
        }

        var observed: [String: DeviceAppRecord] = [:]
        for app in page.apps where app.isSideloaded {
            let bundleID = app.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = app.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !bundleID.isEmpty, bundleID.count <= 255, bundleID.contains("."),
                !name.isEmpty, name.count <= 512
            else { continue }
            if observed[bundleID] == nil { observed[bundleID] = app }
        }

        let previous = devices.first(where: { $0.deviceUDID == identifier })
        var appRecords = Dictionary(
            uniqueKeysWithValues: (previous?.apps ?? []).map { ($0.bundleIdentifier, $0) })
        if page.isComplete {
            for key in Array(appRecords.keys) {
                appRecords[key]?.isPresent = false
            }
        }

        for (bundleID, source) in observed {
            let name = source.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawVersion = source.versionString.trimmingCharacters(in: .whitespacesAndNewlines)
            let version = rawVersion.isEmpty ? nil : String(rawVersion.prefix(128))
            if var old = appRecords[bundleID] {
                old.name = name
                if let version { old.versionString = version }
                if let buildVersion = source.buildVersion, !buildVersion.isEmpty {
                    old.buildVersion = String(buildVersion.prefix(128))
                }
                old.lastSeenAt = max(old.lastSeenAt, page.retrievedAt)
                old.isPresent = true
                appRecords[bundleID] = old
            } else {
                appRecords[bundleID] = App(
                    bundleIdentifier: bundleID,
                    name: name,
                    versionString: version,
                    buildVersion: source.buildVersion.map { String($0.prefix(128)) },
                    firstSeenAt: page.retrievedAt,
                    lastSeenAt: page.retrievedAt,
                    isPresent: true)
            }
        }

        guard appRecords.count <= Self.maximumAppsPerDevice else {
            throw LedgerError.listingTooLarge
        }

        let updated = Device(
            deviceUDID: identifier,
            lastObservedAt: page.retrievedAt,
            lastListingWasComplete: page.isComplete,
            apps: appRecords.values.sorted {
                $0.bundleIdentifier.localizedStandardCompare($1.bundleIdentifier) == .orderedAscending
            })
        if let index = devices.firstIndex(where: { $0.deviceUDID == identifier }) {
            devices[index] = updated
        } else {
            devices.append(updated)
        }
        devices.sort { $0.lastObservedAt > $1.lastObservedAt }
        if devices.count > Self.maximumDevices {
            devices = Array(devices.prefix(Self.maximumDevices))
        }
        return previous != updated
    }

    /// Records a positive observation backed by KagiStore's own verified
    /// install receipt. Unlike a Browse page, this never makes absence claims
    /// about any other app on the device.
    @discardableResult
    public mutating func recordVerifiedInstallation(
        _ record: DeviceAppRecord,
        deviceUDID: String,
        at date: Date = Date()
    ) throws -> Bool {
        let identifier = deviceUDID.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let bundleID = record.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = record.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !identifier.isEmpty, identifier.count <= 256,
            !bundleID.isEmpty, bundleID.count <= 255, bundleID.contains("."),
            !name.isEmpty, name.count <= 512
        else { throw LedgerError.invalidDeviceIdentifier }

        let current = devices.first(where: { $0.deviceUDID == identifier })
        var apps = Dictionary(
            uniqueKeysWithValues: (current?.apps ?? []).map { ($0.bundleIdentifier, $0) })
        let rawVersion = record.versionString.trimmingCharacters(in: .whitespacesAndNewlines)
        let version = rawVersion.isEmpty ? nil : String(rawVersion.prefix(128))
        let build = record.buildVersion.map { String($0.prefix(128)) }
        if var previous = apps[bundleID] {
            previous.name = name
            if let version { previous.versionString = version }
            if let build { previous.buildVersion = build }
            previous.lastSeenAt = max(previous.lastSeenAt, date)
            previous.isPresent = true
            apps[bundleID] = previous
        } else {
            apps[bundleID] = App(
                bundleIdentifier: bundleID,
                name: name,
                versionString: version,
                buildVersion: build,
                firstSeenAt: date,
                lastSeenAt: date,
                isPresent: true)
        }
        guard apps.count <= Self.maximumAppsPerDevice else {
            throw LedgerError.listingTooLarge
        }
        let updated = Device(
            deviceUDID: identifier,
            lastObservedAt: max(current?.lastObservedAt ?? date, date),
            lastListingWasComplete: current?.lastListingWasComplete ?? false,
            apps: apps.values.sorted {
                $0.bundleIdentifier.localizedStandardCompare($1.bundleIdentifier) == .orderedAscending
            })
        if let index = devices.firstIndex(where: { $0.deviceUDID == identifier }) {
            devices[index] = updated
        } else {
            devices.append(updated)
        }
        devices.sort { $0.lastObservedAt > $1.lastObservedAt }
        if devices.count > Self.maximumDevices {
            devices = Array(devices.prefix(Self.maximumDevices))
        }
        return current != updated
    }

    /// All known device observations for one exact bundle identifier.
    public func installations(for bundleIdentifier: String) -> [Installation] {
        let identifier = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !identifier.isEmpty else { return [] }
        return devices.compactMap { device in
            guard let app = device.apps.first(where: { $0.bundleIdentifier == identifier }) else {
                return nil
            }
            return Installation(
                deviceUDID: device.deviceUDID,
                bundleIdentifier: app.bundleIdentifier,
                name: app.name,
                versionString: app.versionString,
                buildVersion: app.buildVersion,
                firstSeenAt: app.firstSeenAt,
                lastSeenAt: app.lastSeenAt,
                isPresent: app.isPresent,
                lastListingWasComplete: device.lastListingWasComplete)
        }
    }

    /// Rejects corrupt or oversized persisted data before it is exposed.
    public var isStructurallyValid: Bool {
        guard schemaVersion == Self.currentSchemaVersion,
            devices.count <= Self.maximumDevices,
            Set(devices.map(\.deviceUDID)).count == devices.count
        else { return false }
        return devices.allSatisfy { device in
            !device.deviceUDID.isEmpty
                && device.deviceUDID == device.deviceUDID.uppercased()
                && device.deviceUDID.count <= 256
                && device.apps.count <= Self.maximumAppsPerDevice
                && Set(device.apps.map(\.bundleIdentifier)).count == device.apps.count
                && device.apps.allSatisfy {
                    !$0.bundleIdentifier.isEmpty && $0.bundleIdentifier.contains(".")
                        && $0.bundleIdentifier.count <= 255
                        && !$0.name.isEmpty && $0.name.count <= 512
                        && ($0.versionString?.count ?? 0) <= 128
                        && ($0.buildVersion?.count ?? 0) <= 128
                        && $0.firstSeenAt <= $0.lastSeenAt
                        && $0.lastSeenAt <= device.lastObservedAt
                }
        }
    }
}
