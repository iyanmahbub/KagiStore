//
//  DeveloperPortalService.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// An App ID as the portal shows it.
public struct PortalAppID: Sendable, Equatable, Identifiable {
    public let resourceID: String
    public let identifier: String
    public let name: String
    public let platform: String

    public var id: String { resourceID }

    public init(resourceID: String, identifier: String, name: String, platform: String) {
        self.resourceID = resourceID
        self.identifier = identifier
        self.name = name
        self.platform = platform
    }
}

/// A registered device.
public struct PortalDevice: Sendable, Equatable, Identifiable {
    public let resourceID: String
    public let name: String
    public let udid: String
    public let platform: String
    public let status: String?

    public var id: String { resourceID }

    public init(
        resourceID: String, name: String, udid: String, platform: String, status: String? = nil
    ) {
        self.resourceID = resourceID
        self.name = name
        self.udid = udid
        self.platform = platform
        self.status = status
    }
}

/// An App Group identifier, `group.com.example.shared`.
public struct PortalAppGroupIdentifier: Sendable, Equatable, Hashable {
    public let value: String

    public init?(_ value: String) {
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard normalized.hasPrefix("group.") else { return nil }
        let body = String(normalized.dropFirst("group.".count))
        guard BundleIdentifierPolicy.isValid(body) else { return nil }
        self.value = normalized
    }
}

/// What a free Apple ID is allowed to hold, and when the next slot frees.
///
/// A free account may register ten App IDs per seven days. The window is
/// rolling: a slot is consumed when the App ID is created and released seven
/// days later, so the useful answer is not "10 used" but "10 used, the next one
/// frees on Tuesday at 14:05".
///
/// Apple's API does not report when an App ID was created, so the dates come
/// from what *this install* recorded. App IDs that appear in the portal but not
/// in the ledger are reported as `unrecorded` rather than being counted with an
/// invented date — a wrong countdown is worse than an honest gap.
public struct AppIDSlotLedger: Codable, Sendable, Equatable {
    /// One App ID this install created.
    public struct Registration: Codable, Sendable, Equatable, Identifiable {
        public let identifier: String
        public let resourceID: String
        public let createdAt: Date

        public var id: String { identifier }

        public init(identifier: String, resourceID: String, createdAt: Date) {
            self.identifier = identifier
            self.resourceID = resourceID
            self.createdAt = createdAt
        }
    }

    /// Slots a free account holds.
    public static let freeSlotLimit = 10
    /// How long one slot is consumed.
    public static let freeSlotLifetime: TimeInterval = 7 * 24 * 60 * 60

    public private(set) var registrations: [Registration]

    public init(registrations: [Registration] = []) {
        self.registrations = registrations
    }

    /// Records a creation. Recording the same identifier twice keeps the
    /// earliest date: later re-registrations do not reset the window.
    public mutating func record(_ appID: PortalAppID, at date: Date) {
        if let index = registrations.firstIndex(where: {
            $0.identifier.caseInsensitiveCompare(appID.identifier) == .orderedSame
        }) {
            let existing = registrations[index]
            if date < existing.createdAt {
                registrations[index] = Registration(
                    identifier: existing.identifier, resourceID: appID.resourceID,
                    createdAt: date)
            }
            return
        }
        registrations.append(
            Registration(
                identifier: appID.identifier, resourceID: appID.resourceID, createdAt: date))
    }

    /// Drops a registration after a deletion, or after the slot was released.
    public mutating func forget(identifier: String) {
        registrations.removeAll {
            $0.identifier.caseInsensitiveCompare(identifier) == .orderedSame
        }
    }

    /// Drops every registration whose slot has already been released.
    public mutating func prune(now: Date = Date(), lifetime: TimeInterval = Self.freeSlotLifetime) {
        registrations.removeAll { now.timeIntervalSince($0.createdAt) >= lifetime }
    }
}

/// The slot arithmetic, as a value the screen can show.
public struct AppIDSlotReport: Sendable, Equatable {
    /// One consumed slot.
    public struct Slot: Sendable, Equatable, Identifiable {
        public let identifier: String
        public let createdAt: Date
        public let expiresAt: Date

        public var id: String { identifier }

        /// Whole seconds until the slot is released; never negative.
        public func remaining(at now: Date) -> TimeInterval {
            max(0, expiresAt.timeIntervalSince(now))
        }

        /// `3 days, 4 hours`, for the countdown row.
        public func remainingDescription(at now: Date) -> String {
            let seconds = Int(remaining(at: now))
            let days = seconds / 86_400
            let hours = (seconds % 86_400) / 3_600
            if days > 0 { return "\(days)d \(hours)h" }
            let minutes = (seconds % 3_600) / 60
            return hours > 0 ? "\(hours)h \(minutes)m" : "\(minutes)m"
        }
    }

    public let capacity: Int
    /// Slots still consumed, soonest release first.
    public let occupied: [Slot]
    /// App IDs the portal lists that this install has no creation date for.
    public let unrecorded: [String]
    /// The instant the report was made.
    public let at: Date

    public var free: Int {
        max(0, capacity - occupied.count)
    }

    /// When the next slot frees, if any slot is consumed.
    public var earliestRelease: Date? {
        occupied.first?.expiresAt
    }

    public var canCreateAppID: Bool {
        free > 0
    }

    public var summary: String {
        if free == 0 {
            guard let earliest = earliestRelease else {
                return "No App ID slots are free."
            }
            return "No App ID slots are free; the next frees in "
                + "\(AppIDSlotReport.Slot.duration(from: at, to: earliest))."
        }
        if unrecorded.isEmpty {
            return "\(free) of \(capacity) App ID slots are free."
        }
        return "\(free) of \(capacity) App ID slots are free; \(unrecorded.count) App IDs have "
            + "no recorded creation date, so the count may be low."
    }
}

extension AppIDSlotReport.Slot {
    /// `2d 3h` between two instants.
    static func duration(from start: Date, to end: Date) -> String {
        let seconds = Int(max(0, end.timeIntervalSince(start)))
        let days = seconds / 86_400
        let hours = (seconds % 86_400) / 3_600
        let minutes = (seconds % 3_600) / 60
        if days > 0 { return "\(days)d \(hours)h" }
        return hours > 0 ? "\(hours)h \(minutes)m" : "\(minutes)m"
    }
}

/// The seven-day slot arithmetic, without a network.
public enum AppIDSlotBudget {
    public static func evaluate(
        appIDs: [PortalAppID],
        ledger: AppIDSlotLedger,
        at now: Date = Date(),
        capacity: Int = AppIDSlotLedger.freeSlotLimit,
        lifetime: TimeInterval = AppIDSlotLedger.freeSlotLifetime
    ) -> AppIDSlotReport {
        let listed = Set(appIDs.map { $0.identifier.lowercased() })
        var slots: [AppIDSlotReport.Slot] = []
        for registration in ledger.registrations {
            let expiresAt = registration.createdAt.addingTimeInterval(lifetime)
            // A registration the portal no longer lists has been deleted: its
            // slot is free again even though seven days have not passed.
            guard listed.contains(registration.identifier.lowercased()) else { continue }
            guard expiresAt > now else { continue }
            slots.append(
                AppIDSlotReport.Slot(
                    identifier: registration.identifier,
                    createdAt: registration.createdAt,
                    expiresAt: expiresAt))
        }
        let recorded = Set(slots.map { $0.identifier.lowercased() })
        let unrecorded = appIDs.map(\.identifier)
            .filter { !recorded.contains($0.lowercased()) }
            .sorted()
        return AppIDSlotReport(
            capacity: max(0, capacity),
            occupied: slots.sorted {
                $0.expiresAt == $1.expiresAt
                    ? $0.identifier < $1.identifier : $0.expiresAt < $1.expiresAt
            },
            unrecorded: unrecorded,
            at: now)
    }
}

/// An operation that only a Developer Portal *session* can perform.
///
/// Apple's documented API key can register App IDs and devices; it cannot
/// create App Group identifiers, and it does not hand out provisioning profiles
/// for arbitrary bundles. Those operations belong to the portal's own
/// endpoints, which need the Apple ID session this store already keeps for
/// signing. Modelling them as requests keeps the shape honest: the caller can
/// see exactly what would be sent, and today it is told there is no session
/// bound to send it with, instead of the UI offering a button that cannot work.
public struct PortalOperation: Sendable, Equatable {
    public enum Purpose: String, Sendable, Equatable, CaseIterable {
        case listAppGroups
        case createAppGroup
        case deleteAppGroup
        case downloadProfile
    }

    public let purpose: Purpose
    public let method: String
    public let path: String
    public let body: [String: String]?

    public init(purpose: Purpose, method: String, path: String, body: [String: String]? = nil) {
        self.purpose = purpose
        self.method = method
        self.path = path
        self.body = body
    }
}

/// Why the portal-session operations are not available here.
public enum AppGroupSupport: Sendable, Equatable {
    /// No portal session is bound to this service.
    case requiresDeveloperPortalSession
    /// The operation exists, but this build has no transport for it.
    case unsupported(String)

    public var title: String {
        switch self {
        case .requiresDeveloperPortalSession:
            return "App Groups need a signed-in Developer Portal session"
        case .unsupported(let detail):
            return detail
        }
    }

    public var recovery: String {
        switch self {
        case .requiresDeveloperPortalSession:
            return
                "Sign in with the Apple ID that owns the team, then manage App Groups from the "
                + "portal session. The API key alone cannot create group identifiers."
        case .unsupported:
            return "Use the Developer Portal in a browser for this operation."
        }
    }
}

/// App IDs, devices, slots and profile exports for the signed-in team.
///
/// The service is an actor because the ledger is mutable state that must not be
/// written from two screens at once, and because every call here spends a
/// limited resource — a slot, or a device registration — that the UI must be
/// told about before it taps.
public actor DeveloperPortalService {
    private let api: AppStoreConnectAPI
    private var ledger: AppIDSlotLedger
    private let capacity: Int

    public init(
        api: AppStoreConnectAPI,
        ledger: AppIDSlotLedger = AppIDSlotLedger(),
        capacity: Int = AppIDSlotLedger.freeSlotLimit
    ) {
        self.api = api
        self.ledger = ledger
        self.capacity = capacity
    }

    /// Why an operation did not happen. Every case is shown as-is.
    public enum Failure: Error, LocalizedError, Equatable {
        /// The identifier is not a reverse-DNS bundle identifier.
        case invalidAppID(String)
        /// The same identifier is already registered.
        case duplicateAppID(String)
        /// No slot is free; the date is when the next one is.
        case noFreeSlot(earliestRelease: Date?)
        /// The device UDID or name is not usable.
        case invalidDevice(String)
        /// The portal-session operation has no session.
        case requiresDeveloperPortalSession(PortalOperation.Purpose)
        /// The API answered with an error this type does not model.
        case api(String)

        public var errorDescription: String? {
            switch self {
            case .invalidAppID(let identifier):
                return "\"\(identifier)\" is not a valid App ID identifier."
            case .duplicateAppID(let identifier):
                return "\(identifier) is already registered for this team."
            case .noFreeSlot(let earliest):
                guard let earliest else {
                    return "No App ID slot is free."
                }
                return
                    "No App ID slot is free; the next frees in "
                    + "\(AppIDSlotReport.Slot.duration(from: Date(), to: earliest))."
            case .invalidDevice(let detail):
                return "The device is not usable: \(detail)"
            case .requiresDeveloperPortalSession:
                return AppGroupSupport.requiresDeveloperPortalSession.title
            case .api(let detail):
                return detail
            }
        }
    }

    /// The ledger as it stands, for persistence by the caller.
    public var appIDLedger: AppIDSlotLedger { ledger }

    /// Lists App IDs, at most one page.
    public func appIDs(limit: Int = 200) async throws -> [PortalAppID] {
        do {
            return try await api.bundleIdentifiers(limit: limit).map(Self.portalAppID)
        } catch {
            throw Failure.api(error.localizedDescription)
        }
    }

    /// The slot report for the App IDs the portal lists now.
    public func slotReport(at now: Date = Date()) async throws -> AppIDSlotReport {
        let appIDs: [PortalAppID]
        do {
            appIDs = try await api.bundleIdentifiers(limit: 200).map(Self.portalAppID)
        } catch {
            throw Failure.api(error.localizedDescription)
        }
        return AppIDSlotBudget.evaluate(
            appIDs: appIDs, ledger: ledger, at: now, capacity: capacity)
    }

    /// Registers an App ID, spending one slot.
    ///
    /// The slot is checked before the request is made, so a full account is
    /// refused locally with the release date rather than by Apple with a
    /// generic error.
    @discardableResult
    public func createAppID(
        identifier: String, name: String, now: Date = Date()
    ) async throws -> PortalAppID {
        let normalized = identifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard BundleIdentifierPolicy.isValid(normalized) else {
            throw Failure.invalidAppID(identifier)
        }
        let report = try await slotReport(at: now)
        guard report.canCreateAppID else {
            throw Failure.noFreeSlot(earliestRelease: report.earliestRelease)
        }
        guard
            !report.unrecorded.contains(where: {
                $0.caseInsensitiveCompare(normalized) == .orderedSame
            })
        else {
            throw Failure.duplicateAppID(normalized)
        }
        do {
            let created = try await api.registerBundleIdentifier(identifier: normalized, name: name)
            let appID = Self.portalAppID(created)
            ledger.record(appID, at: now)
            return appID
        } catch {
            throw Failure.api(error.localizedDescription)
        }
    }

    /// Deletes an App ID and releases its slot immediately.
    public func deleteAppID(_ appID: PortalAppID) async throws {
        do {
            try await api.deleteBundleIdentifier(resourceID: appID.resourceID)
            ledger.forget(identifier: appID.identifier)
        } catch {
            throw Failure.api(error.localizedDescription)
        }
    }

    /// Lists registered devices.
    public func devices(limit: Int = 200) async throws -> [PortalDevice] {
        do {
            return try await api.devices(limit: limit).map(Self.portalDevice)
        } catch {
            throw Failure.api(error.localizedDescription)
        }
    }

    /// Registers a device, or returns the existing registration.
    @discardableResult
    public func registerDevice(udid: String, name: String) async throws -> PortalDevice {
        let normalizedUDID = udid.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalizedUDID.count >= 16, normalizedUDID.count <= 128,
            normalizedUDID.allSatisfy({ $0.isHexDigit && $0.isASCII || $0 == "-" }),
            !normalizedName.isEmpty
        else {
            throw Failure.invalidDevice(udid)
        }
        do {
            return Self.portalDevice(
                try await api.registerDevice(udid: normalizedUDID, name: normalizedName))
        } catch {
            throw Failure.api(error.localizedDescription)
        }
    }

    /// The operations App Groups need, and the support this build has for them.
    public func appGroupOperations(groupIdentifier: String? = nil) -> (AppGroupSupport, [PortalOperation]) {
        var operations: [PortalOperation] = [
            PortalOperation(
                purpose: .listAppGroups, method: "GET",
                path: "/services-account/v1/account/ios/identifiers/listAppGroup")
        ]
        if let groupIdentifier {
            operations.append(
                PortalOperation(
                    purpose: .createAppGroup, method: "POST",
                    path: "/services-account/v1/account/ios/identifiers/addAppGroup",
                    body: ["name": groupIdentifier, "identifier": groupIdentifier]))
            operations.append(
                PortalOperation(
                    purpose: .deleteAppGroup, method: "POST",
                    path: "/services-account/v1/account/ios/identifiers/deleteAppGroup",
                    body: ["identifier": groupIdentifier]))
        }
        return (.requiresDeveloperPortalSession, operations)
    }

    /// The profile-download request, and the support this build has for it.
    public func profileDownloadOperation(
        appID: PortalAppID
    ) -> (AppGroupSupport, PortalOperation) {
        (
            .requiresDeveloperPortalSession,
            PortalOperation(
                purpose: .downloadProfile, method: "GET",
                path: "/services-account/v1/account/ios/profile/downloadProfile",
                body: ["appIdId": appID.resourceID])
        )
    }

    /// Exports a `.mobileprovision` the caller already holds: parsed, checked,
    /// and named after the profile so two exports do not collide.
    public static func profileArtifact(_ data: Data) throws -> ProvisioningProfileExport {
        do {
            let profile = try ProvisioningProfile.parse(data)
            return ProvisioningProfileExport(profile: profile)
        } catch {
            throw Failure.api("The downloaded profile is not a provisioning profile.")
        }
    }

    private static func portalAppID(_ item: AppStoreConnectBundleID) -> PortalAppID {
        PortalAppID(
            resourceID: item.resourceID, identifier: item.identifier, name: item.name,
            platform: item.platform)
    }

    private static func portalDevice(_ item: AppStoreConnectDevice) -> PortalDevice {
        PortalDevice(
            resourceID: item.id, name: item.name, udid: item.udid, platform: item.platform,
            status: item.status)
    }
}

/// A provisioning profile exported to a file.
public struct ProvisioningProfileExport: Sendable {
    /// The parsed profile, so the caller can show its expiry and team.
    public let profile: ProvisioningProfile
    public let data: Data
    public let suggestedFileName: String

    public init(profile: ProvisioningProfile) {
        self.profile = profile
        self.data = profile.rawData
        let safeName = profile.name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        self.suggestedFileName = "\(safeName)_\(profile.uuid).mobileprovision"
    }

    /// Whether the profile is still usable, and whether it lists devices.
    public func summary(now: Date = Date()) -> String {
        let state = profile.isValid(now: now) ? "valid" : "expired"
        let devices =
            profile.provisionsAllDevices
            ? "all devices" : "\(profile.provisionedDevices?.count ?? 0) devices"
        return "\(profile.name) is \(state), covers \(devices), expires "
            + "\(profile.expirationDate.formatted(date: .abbreviated, time: .omitted))."
    }
}
