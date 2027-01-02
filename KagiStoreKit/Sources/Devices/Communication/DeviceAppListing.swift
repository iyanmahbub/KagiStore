//
//  DeviceAppListing.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Why a device listing could not be obtained.
///
/// An unavailable listing is a value, not an empty array. The distinction is the
/// whole point of this type: "the device has no apps" and "nobody asked the
/// device" look identical if a failed listing is reported as `[]`.
public enum DeviceListingUnavailability: String, Codable, Sendable, Hashable, CaseIterable {
    /// This build ships no wire implementation for the transport the listing
    /// would need.
    case noSupportedTransport
    /// A transport exists but the session was never authenticated.
    case unauthenticated
    /// No pairing record can open a session with this device.
    case pairingRequired
    /// The saved credential is no longer accepted by the device.
    case staleSession
    /// The session did not negotiate the listing capability.
    case capabilityNotNegotiated
    /// The device did not answer before the deadline.
    case timedOut
    /// The operation was cancelled on request.
    case cancelled
    /// The device answered and refused.
    case deviceRejected

    public var title: String {
        switch self {
        case .noSupportedTransport: return "Listing is not available in this build"
        case .unauthenticated: return "No authenticated session"
        case .pairingRequired: return "A pairing record is needed"
        case .staleSession: return "The session is no longer valid"
        case .capabilityNotNegotiated: return "The device did not agree to list apps"
        case .timedOut: return "The device did not answer in time"
        case .cancelled: return "The listing was cancelled"
        case .deviceRejected: return "The device refused the request"
        }
    }

    /// Why the app cannot say what is on the device — never that something is missing.
    public var explanation: String {
        switch self {
        case .noSupportedTransport:
            return "KagiStore has no implementation of the authenticated device transport an "
                + "app listing requires, so it cannot see what is installed. That is not "
                + "evidence that an app is missing."
        case .unauthenticated:
            return "No authenticated session was established, so the device was not asked. "
                + "Installed apps are unknown, not absent."
        case .pairingRequired:
            return "No pairing record can open a session with this device, so nothing was "
                + "listed. Installed apps are unknown, not absent."
        case .staleSession:
            return "The saved credential is no longer accepted. The listing was not taken, "
                + "so installed apps are unknown, not absent."
        case .capabilityNotNegotiated:
            return "The session did not negotiate the app-listing capability, so no listing "
                + "was taken. Installed apps are unknown, not absent."
        case .timedOut:
            return "The device did not answer before the deadline. No listing was taken, so "
                + "installed apps are unknown, not absent."
        case .cancelled:
            return "The listing was cancelled before it finished. Installed apps are unknown, "
                + "not absent."
        case .deviceRejected:
            return "The device refused the listing request. Installed apps are unknown, not "
                + "absent."
        }
    }

    /// What to do about it.
    public var recovery: String {
        switch self {
        case .noSupportedTransport:
            return "Use the signed-package export or the OTA handoff; check the device's own "
                + "app list to confirm what is installed."
        case .unauthenticated, .pairingRequired:
            return "Import a pairing record from a supported host, then try again."
        case .staleSession:
            return "Pair the device again and replace the saved record, then try again."
        case .capabilityNotNegotiated:
            return "Update the device session, or confirm presence on the device itself."
        case .timedOut, .cancelled, .deviceRejected:
            return "Reconnect to the device and try the listing again."
        }
    }

    /// The unavailability that matches a link error.
    public static func unavailability(for error: DeviceLinkError) -> DeviceListingUnavailability {
        switch error {
        case .transportUnavailable: return .noSupportedTransport
        case .pairingRequired: return .pairingRequired
        case .stalePairing: return .staleSession
        case .unauthenticated: return .unauthenticated
        case .unsupportedCapability: return .capabilityNotNegotiated
        case .deviceRejected: return .deviceRejected
        case .timedOut: return .timedOut
        case .cancelled: return .cancelled
        }
    }
}

/// Whether a listing is everything the device has, or only part of it.
///
/// A transport may only claim `incomplete` when it can genuinely tell: a page it
/// retrieved in full is `complete`; a page it knows it truncated says so. Absence
/// may only be concluded from a complete listing.
public enum DeviceListingCompleteness: Codable, Sendable, Hashable {
    case complete
    case incomplete(reason: String)

    public var isComplete: Bool {
        if case .complete = self { return true }
        return false
    }

    public var detail: String {
        switch self {
        case .complete: return "Complete listing"
        case .incomplete(let reason):
            return "Incomplete listing: " + reason
        }
    }
}

/// Where a listing came from and when.
///
/// Identity, a timestamp and a completeness verdict travel with the apps so a
/// consumer can refuse a stale page, a page belonging to another device, or a
/// page that cannot support an absence claim. The session identifier is an
/// opaque, non-secret handle; no pairing payload, token or account name is stored.
public struct DeviceListingProvenance: Codable, Sendable, Hashable {
    /// The authenticated device identity the session was opened with.
    public let deviceUDID: String
    /// Opaque session handle, when the transport has one.
    public let sessionIdentifier: String?
    /// When the device answered.
    public let retrievedAt: Date
    public let completeness: DeviceListingCompleteness

    public init(
        deviceUDID: String,
        sessionIdentifier: String? = nil,
        retrievedAt: Date = Date(),
        completeness: DeviceListingCompleteness = .complete
    ) {
        self.deviceUDID = deviceUDID
        self.sessionIdentifier = sessionIdentifier
        self.retrievedAt = retrievedAt
        self.completeness = completeness
    }
}

/// One retrieved listing page.
public struct DeviceListingPage: Sendable, Equatable {
    public let provenance: DeviceListingProvenance
    public let apps: [DeviceAppRecord]

    public init(provenance: DeviceListingProvenance, apps: [DeviceAppRecord]) {
        self.provenance = provenance
        self.apps = apps
    }

    public var deviceUDID: String { provenance.deviceUDID }
    public var retrievedAt: Date { provenance.retrievedAt }
    public var isComplete: Bool { provenance.completeness.isComplete }
}

/// The result of asking a device what it has installed.
///
/// Exactly one of these is true: a page was retrieved, or it was not. There is no
/// case that means "the device has no apps" unless the device said so.
public enum DeviceAppListing: Sendable, Equatable {
    /// The device answered with a page, which may be complete or partial.
    case listed(DeviceListingPage)
    /// The device was not listed, with the reason and when the attempt was made.
    case unavailable(
        DeviceListingUnavailability, deviceUDID: String?, at: Date)

    /// How long a listing may be treated as current.
    public static let defaultMaximumAge: TimeInterval = 300

    public var page: DeviceListingPage? {
        if case .listed(let page) = self { return page }
        return nil
    }

    /// The apps, or none when nothing was listed.
    public var apps: [DeviceAppRecord] { page?.apps ?? [] }

    public var unavailability: DeviceListingUnavailability? {
        if case .unavailable(let reason, _, _) = self { return reason }
        return nil
    }

    public var attemptDate: Date {
        switch self {
        case .listed(let page): return page.retrievedAt
        case .unavailable(_, _, let at): return at
        }
    }

    public var deviceUDID: String? {
        switch self {
        case .listed(let page): return page.deviceUDID
        case .unavailable(_, let deviceUDID, _): return deviceUDID
        }
    }

    /// A one-line status for a screen or a log. Secret-free by construction.
    public var summary: String {
        switch self {
        case .listed(let page):
            let count = page.apps.count
            return "\(count) app\(count == 1 ? "" : "s") listed on \(page.deviceUDID) "
                + "(\(page.provenance.completeness.detail.lowercased()))"
        case .unavailable(let reason, _, _):
            return reason.title
        }
    }
}

/// What a caller will accept as a usable listing.
public struct DeviceListingExpectation: Sendable, Equatable {
    /// The device the caller believes it is talking to, when it knows.
    public let deviceUDID: String?
    /// The session the caller started, when it tracks one.
    public let sessionIdentifier: String?
    /// How old a page may be and still describe the device.
    public let maximumAge: TimeInterval

    public init(
        deviceUDID: String? = nil,
        sessionIdentifier: String? = nil,
        maximumAge: TimeInterval = DeviceAppListing.defaultMaximumAge
    ) {
        self.deviceUDID = deviceUDID
        self.sessionIdentifier = sessionIdentifier
        self.maximumAge = maximumAge
    }
}

/// Why a listing was refused.
public struct DeviceListingRejection: Error, Sendable, Equatable, Hashable {
    public enum Reason: String, Sendable, Hashable, CaseIterable {
        case unavailable
        case wrongDevice
        case sessionMismatch
        case stale
    }

    public let reason: Reason
    public let detail: String

    public init(reason: Reason, detail: String) {
        self.reason = reason
        self.detail = detail
    }
}

extension DeviceAppListing {
    /// The page this call may use, or the reason it may not.
    ///
    /// A page from another device, from a different session, or older than the
    /// caller's window is refused here rather than quietly applied.
    public func accepted(
        expectation: DeviceListingExpectation = DeviceListingExpectation(),
        now: Date = Date()
    ) -> Result<DeviceListingPage, DeviceListingRejection> {
        guard case .listed(let page) = self else {
            let reason = unavailability ?? .noSupportedTransport
            return .failure(
                DeviceListingRejection(reason: .unavailable, detail: reason.title))
        }
        if let expected = expectation.deviceUDID?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !expected.isEmpty,
            expected.lowercased()
                != page.deviceUDID
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        {
            return .failure(
                DeviceListingRejection(
                    reason: .wrongDevice,
                    detail: "The listing belongs to a different device."))
        }
        if let session = expectation.sessionIdentifier,
            let listed = page.provenance.sessionIdentifier,
            session != listed
        {
            return .failure(
                DeviceListingRejection(
                    reason: .sessionMismatch,
                    detail: "The listing belongs to a different session."))
        }
        if now.timeIntervalSince(page.retrievedAt) > expectation.maximumAge {
            return .failure(
                DeviceListingRejection(
                    reason: .stale,
                    detail: "The listing is older than the accepted window."))
        }
        return .success(page)
    }
}

/// What may be said about one app on the device.
public enum AppPresence: Sendable, Equatable, Hashable {
    /// A listing names the app. The version is present when the device gave one.
    case present(version: String?)
    /// A complete, current, authenticated listing does not name the app.
    case absent
    /// Nothing trustworthy says either way.
    case unknown(AppPresenceUnknown)

    public var title: String {
        switch self {
        case .present: return "Present"
        case .absent: return "Absent"
        case .unknown: return "Unknown"
        }
    }

    /// What the screen may say underneath the title.
    public var detail: String {
        switch self {
        case .present(let version):
            return version.map { "The device listed this app at version \($0)." }
                ?? "The device listed this app without a version."
        case .absent:
            return "A complete, current listing from this device does not include the app."
        case .unknown(let reason):
            return reason.explanation
        }
    }

    public var isPresent: Bool {
        if case .present = self { return true }
        return false
    }
}

/// Why presence is unknown.
public enum AppPresenceUnknown: String, Sendable, Equatable, Hashable, CaseIterable {
    case neverListed
    case listingUnavailable
    case listingIncomplete
    case listingStale
    case deviceMismatch
    /// The device was listed in an earlier launch and the record survived, but
    /// the app rows themselves did not. That is history, not current presence.
    case historyOnly

    public var explanation: String {
        switch self {
        case .neverListed:
            return "No device listing has been taken, so nothing is known about presence."
        case .historyOnly:
            return "The last successful listing was in an earlier launch and the app rows "
                + "were not kept, so presence is history until the device answers again."
        case .listingUnavailable:
            return "The last listing attempt did not produce a listing, so presence is unknown."
        case .listingIncomplete:
            return "The listing was incomplete, so a missing row does not mean a missing app."
        case .listingStale:
            return "The last listing is older than the accepted window and is treated as "
                + "history, not as current presence."
        case .deviceMismatch:
            return "The last listing belonged to a different device, so it says nothing about "
                + "this one."
        }
    }
}

/// How far a presence answer may be trusted.
///
/// The Library and the installation screen both show the *answer* together with
/// its currency, so a good listing from twenty minutes ago reads as history
/// instead of masquerading as the device's current state.
public enum DevicePresenceFreshness: String, Sendable, Equatable, Hashable, CaseIterable {
    /// A complete listing inside the accepted window backs the answer.
    case current
    /// The answer comes from an accepted listing that is no longer current. It
    /// says what was true when the device answered, not what is true now.
    case historical

    public var label: String {
        switch self {
        case .current: return "Current"
        case .historical: return "Last known"
        }
    }
}

/// One app's presence, with the currency of the listing behind it.
public struct DevicePresenceAnswer: Sendable, Equatable, Hashable {
    public let presence: AppPresence
    public let freshness: DevicePresenceFreshness
    /// When the listing behind this answer was retrieved, when there is one.
    public let listedAt: Date?
    /// The device the listing came from, when there is one.
    public let deviceUDID: String?

    public init(
        presence: AppPresence,
        freshness: DevicePresenceFreshness,
        listedAt: Date? = nil,
        deviceUDID: String? = nil
    ) {
        self.presence = presence
        self.freshness = freshness
        self.listedAt = listedAt
        self.deviceUDID = deviceUDID
    }

    public var isCurrent: Bool { freshness == .current }
    /// Present / Absent / Unknown.
    public var title: String { presence.title }
    /// `nil` for a current answer, so rows only badge history when it is history.
    public var qualifier: String? { isCurrent ? nil : freshness.label }
    public var symbol: String {
        switch presence {
        case .present: return "checkmark.circle.fill"
        case .absent: return "minus.circle"
        case .unknown: return "questionmark.circle"
        }
    }

    /// What the screen may say underneath the title.
    public var detail: String {
        guard !isCurrent else { return presence.detail }
        let when = listedAt.map { " at " + $0.formatted(date: .abbreviated, time: .shortened) } ?? ""
        return "Last known" + when + ": " + presence.detail
            + " This is history, not the device's current state."
    }
}

/// What survives a restart about the last successful listing.
///
/// The app rows are deliberately not persisted, so after a restart the screens
/// may say *that* the device was listed, when, on which device, and how many apps
/// the device reported — as history, never as current presence.
public struct DeviceListingHistory: Sendable, Equatable, Hashable {
    public let deviceUDID: String?
    public let listedAt: Date
    public let appCount: Int
    public let completeness: String?

    public init(deviceUDID: String?, listedAt: Date, appCount: Int, completeness: String? = nil) {
        self.deviceUDID = deviceUDID
        self.listedAt = listedAt
        self.appCount = appCount
        self.completeness = completeness
    }

    public init?(page: DeviceListingPage) {
        self.init(
            deviceUDID: page.deviceUDID,
            listedAt: page.retrievedAt,
            appCount: page.apps.count,
            completeness: page.provenance.completeness.detail)
    }

    /// A short, secret-free sentence for a screen.
    public var summary: String {
        let when = listedAt.formatted(date: .abbreviated, time: .shortened)
        let device = deviceUDID.map { " on \($0)" } ?? ""
        let count = appCount == 1 ? "1 app" : "\(appCount) apps"
        return "Last known listing: \(count)\(device) at \(when) — history from an earlier "
            + "listing, not the device's current state."
    }
}

/// What applying a listing did.
public enum DeviceListingApply: Sendable, Equatable {
    /// The page was accepted and is now the current snapshot.
    case applied(page: DeviceListingPage)
    /// The same page arrived again; nothing changed.
    case ignoredDuplicate(at: Date)
    /// An older page arrived after a newer one; nothing changed.
    case ignoredOutOfOrder(at: Date, acceptedAt: Date)
    /// No listing was produced.
    case unavailable(DeviceListingUnavailability)
    /// A page was refused: wrong device, wrong session or too old.
    case rejected(DeviceListingRejection)

    public var acceptedPage: DeviceListingPage? {
        if case .applied(let page) = self { return page }
        return nil
    }
}

/// The device presence the app currently stands behind.
///
/// One snapshot per app, filled by one listing fetch and read by both the Library
/// and the installation queue, so the two can never reconcile different pages.
public struct DevicePresenceSnapshot: Sendable, Equatable {
    /// The last accepted page.
    public private(set) var page: DeviceListingPage?
    /// When the last attempt was made, successful or not.
    public private(set) var lastAttemptAt: Date?
    /// Why the most recent attempt failed, when it did.
    public private(set) var lastUnavailability: DeviceListingUnavailability?
    /// Why a page was refused, when one was.
    public private(set) var lastRejection: DeviceListingRejection?
    /// What a restart may still say about the last successful listing.
    ///
    /// Set from every accepted page, and restored from the saved record when the
    /// app rows themselves did not survive. It is never a substitute for a page.
    public private(set) var history: DeviceListingHistory?

    public init(
        page: DeviceListingPage? = nil,
        lastAttemptAt: Date? = nil,
        lastUnavailability: DeviceListingUnavailability? = nil,
        lastRejection: DeviceListingRejection? = nil,
        history: DeviceListingHistory? = nil
    ) {
        self.page = page
        self.lastAttemptAt = lastAttemptAt
        self.lastUnavailability = lastUnavailability
        self.lastRejection = lastRejection
        self.history = history ?? page.flatMap { DeviceListingHistory(page: $0) }
    }

    public static let empty = DevicePresenceSnapshot()

    /// The device of the last accepted page.
    public var deviceUDID: String? { page?.deviceUDID }
    /// When the last accepted page was retrieved.
    public var lastSuccessfulAt: Date? { page?.retrievedAt }

    /// Applies one listing, keeping duplicate and out-of-order pages out.
    @discardableResult
    public mutating func apply(
        _ listing: DeviceAppListing,
        expectation: DeviceListingExpectation = DeviceListingExpectation(),
        now: Date = Date()
    ) -> DeviceListingApply {
        lastAttemptAt = max(lastAttemptAt ?? now, now)
        switch listing {
        case .unavailable(let reason, _, _):
            lastUnavailability = reason
            lastRejection = nil
            return .unavailable(reason)
        case .listed(let incoming):
            if let current = page {
                if incoming.retrievedAt == current.retrievedAt {
                    return .ignoredDuplicate(at: incoming.retrievedAt)
                }
                if incoming.retrievedAt < current.retrievedAt {
                    return .ignoredOutOfOrder(
                        at: incoming.retrievedAt, acceptedAt: current.retrievedAt)
                }
            }
            switch listing.accepted(expectation: expectation, now: now) {
            case .failure(let rejection):
                lastRejection = rejection
                return .rejected(rejection)
            case .success(let accepted):
                page = accepted
                history = DeviceListingHistory(page: accepted)
                lastUnavailability = nil
                lastRejection = nil
                return .applied(page: accepted)
            }
        }
    }

    /// What may be said about one app.
    public func presence(
        of bundleIdentifier: String,
        now: Date = Date(),
        maximumAge: TimeInterval = DeviceAppListing.defaultMaximumAge
    ) -> AppPresence {
        if lastRejection?.reason == .wrongDevice {
            return .unknown(.deviceMismatch)
        }
        if lastUnavailability != nil,
            page == nil || (lastAttemptAt ?? .distantPast) > (page?.retrievedAt ?? .distantPast)
        {
            return .unknown(.listingUnavailable)
        }
        guard let page else {
            return history == nil ? .unknown(.neverListed) : .unknown(.historyOnly)
        }
        if now.timeIntervalSince(page.retrievedAt) > maximumAge {
            return .unknown(.listingStale)
        }
        let identifier = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !identifier.isEmpty else { return .unknown(.neverListed) }
        guard
            let record = page.apps.first(where: {
                $0.isSideloaded
                    && $0.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
                        == identifier
            })
        else {
            return page.isComplete ? .absent : .unknown(.listingIncomplete)
        }
        let version = record.versionString.trimmingCharacters(in: .whitespacesAndNewlines)
        return .present(version: version.isEmpty ? nil : version)
    }

    /// What the last accepted page said about one app, ignoring how old it is.
    ///
    /// This is the historical answer, and only the historical answer: a page that
    /// is too old, or whose attempt has since failed, still remembers what the
    /// device said. `nil` means the page cannot speak about this app at all —
    /// either there is no page, or it was partial and does not name the app.
    public func lastKnownPresence(of bundleIdentifier: String) -> AppPresence? {
        guard let page else { return nil }
        let identifier = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !identifier.isEmpty else { return nil }
        guard
            let record = page.apps.first(where: {
                $0.isSideloaded
                    && $0.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
                        == identifier
            })
        else {
            // A partial page can name an app it saw, but cannot say one is gone.
            return page.isComplete ? .absent : nil
        }
        let version = record.versionString.trimmingCharacters(in: .whitespacesAndNewlines)
        return .present(version: version.isEmpty ? nil : version)
    }

    /// Presence together with how current it is.
    ///
    /// The current answer wins when there is one. When the current answer is
    /// unknown but an accepted page still remembers the app, the answer is
    /// returned as `.historical`: it is what the device said last, and the screen
    /// says so instead of silently showing it as the truth.
    public func presenceAnswer(
        of bundleIdentifier: String,
        now: Date = Date(),
        maximumAge: TimeInterval = DeviceAppListing.defaultMaximumAge
    ) -> DevicePresenceAnswer {
        let current = presence(of: bundleIdentifier, now: now, maximumAge: maximumAge)
        switch current {
        case .present, .absent:
            return DevicePresenceAnswer(
                presence: current, freshness: .current,
                listedAt: page?.retrievedAt, deviceUDID: page?.deviceUDID)
        case .unknown:
            guard let known = lastKnownPresence(of: bundleIdentifier) else {
                return DevicePresenceAnswer(
                    presence: current, freshness: .current,
                    listedAt: nil, deviceUDID: page?.deviceUDID)
            }
            return DevicePresenceAnswer(
                presence: known, freshness: .historical,
                listedAt: page?.retrievedAt, deviceUDID: page?.deviceUDID)
        }
    }

    /// One secret-free line about the most recent refresh attempt.
    ///
    /// The successful-listing time and the attempt time are different facts: a
    /// refresh that failed this minute leaves the last success where it was, and
    /// the screens say both.
    public func refreshStatus(
        now: Date = Date(),
        maximumAge: TimeInterval = DeviceAppListing.defaultMaximumAge
    ) -> String {
        guard let lastAttemptAt else { return "No refresh has been attempted yet." }
        let when = lastAttemptAt.formatted(date: .abbreviated, time: .shortened)
        if let lastUnavailability {
            return "Last refresh \(when): no listing — "
                + lastUnavailability.title.lowercased() + "."
        }
        if let lastRejection {
            return "Last refresh \(when): a listing was refused — "
                + lastRejection.detail.lowercased()
        }
        guard let page else {
            return "Last refresh \(when): no listing was taken."
        }
        let count = page.apps.count == 1 ? "1 app" : "\(page.apps.count) apps"
        let currency =
            now.timeIntervalSince(page.retrievedAt) > maximumAge
            ? "older than the accepted window, so it is history"
            : "current"
        return "Last refresh \(when): \(count) — "
            + page.provenance.completeness.detail.lowercased() + ", \(currency)."
    }

    /// Whether the snapshot still stands behind a current page.
    ///
    /// Mirrors the conditions `presence(of:)` uses, so the currency a screen shows
    /// and the presence it shows can never disagree.
    public func hasCurrentListing(
        now: Date = Date(),
        maximumAge: TimeInterval = DeviceAppListing.defaultMaximumAge
    ) -> Bool {
        guard lastRejection?.reason != .wrongDevice else { return false }
        if lastUnavailability != nil,
            (lastAttemptAt ?? .distantPast) > (page?.retrievedAt ?? .distantPast)
        {
            return false
        }
        guard let page else { return false }
        return now.timeIntervalSince(page.retrievedAt) <= maximumAge
    }

    /// Whether the answers the screens show are current or the last known ones.
    public func refreshCurrencyLabel(
        now: Date = Date(),
        maximumAge: TimeInterval = DeviceAppListing.defaultMaximumAge
    ) -> String {
        if hasCurrentListing(now: now, maximumAge: maximumAge) {
            return DevicePresenceFreshness.current.label
        }
        return history == nil ? "Nothing known yet" : DevicePresenceFreshness.historical.label
    }

    /// Whether a complete, current listing permits an absence claim.
    public func canClaimAbsence(
        now: Date = Date(),
        maximumAge: TimeInterval = DeviceAppListing.defaultMaximumAge
    ) -> Bool {
        guard let page else { return false }
        guard page.isComplete else { return false }
        guard lastRejection == nil else { return false }
        if lastUnavailability != nil,
            (lastAttemptAt ?? .distantPast) > page.retrievedAt
        {
            return false
        }
        return now.timeIntervalSince(page.retrievedAt) <= maximumAge
    }

    /// A short, secret-free sentence for a screen footer.
    public var summary: String {
        if let page {
            let device = page.deviceUDID
            let when = page.retrievedAt.formatted(date: .numeric, time: .shortened)
            return "Last listing: \(when) on \(device) — \(page.provenance.completeness.detail.lowercased())."
        }
        if let lastUnavailability {
            return lastUnavailability.title + ". " + lastUnavailability.explanation
        }
        if let lastRejection {
            return "The last listing was refused: " + lastRejection.detail
        }
        return "No device listing has been taken yet."
    }
}

/// The persisted part of a presence snapshot.
///
/// Device identity, the last success and the last reason, and nothing about the
/// apps themselves. Written next to the Library index so a restart can explain
/// when presence was last known without pretending it is still current.
public struct DeviceListingRecord: Codable, Sendable, Equatable {
    public let deviceUDID: String?
    public let lastSuccessfulAt: Date?
    public let lastAttemptAt: Date?
    public let lastUnavailability: DeviceListingUnavailability?
    public let appCount: Int?
    public let completeness: String?
    public let schemaVersion: Int

    public static let currentSchemaVersion = 1

    public init(
        deviceUDID: String?,
        lastSuccessfulAt: Date?,
        lastAttemptAt: Date?,
        lastUnavailability: DeviceListingUnavailability?,
        appCount: Int?,
        completeness: String?,
        schemaVersion: Int = DeviceListingRecord.currentSchemaVersion
    ) {
        self.deviceUDID = deviceUDID
        self.lastSuccessfulAt = lastSuccessfulAt
        self.lastAttemptAt = lastAttemptAt
        self.lastUnavailability = lastUnavailability
        self.appCount = appCount
        self.completeness = completeness
        self.schemaVersion = schemaVersion
    }

    private enum CodingKeys: String, CodingKey {
        case deviceUDID, lastSuccessfulAt, lastAttemptAt, lastUnavailability, appCount,
            completeness, schemaVersion
    }

    /// Tolerant by design: a record written by an older build (or a newer one
    /// with more fields) still loads, and an unreadable record means "no history"
    /// rather than a broken Library.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        deviceUDID = try values.decodeIfPresent(String.self, forKey: .deviceUDID)
        lastSuccessfulAt = try values.decodeIfPresent(Date.self, forKey: .lastSuccessfulAt)
        lastAttemptAt = try values.decodeIfPresent(Date.self, forKey: .lastAttemptAt)
        lastUnavailability = try values.decodeIfPresent(
            DeviceListingUnavailability.self, forKey: .lastUnavailability)
        appCount = try values.decodeIfPresent(Int.self, forKey: .appCount)
        completeness = try values.decodeIfPresent(String.self, forKey: .completeness)
        schemaVersion = try values.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 0
    }

    /// The metadata for one snapshot. The app list is deliberately not stored.
    public init(snapshot: DevicePresenceSnapshot) {
        self.init(
            deviceUDID: snapshot.deviceUDID,
            lastSuccessfulAt: snapshot.lastSuccessfulAt,
            lastAttemptAt: snapshot.lastAttemptAt,
            lastUnavailability: snapshot.lastUnavailability,
            appCount: snapshot.page?.apps.count,
            completeness: snapshot.page?.provenance.completeness.detail)
    }

    /// What survives a restart about the last successful listing.
    public var history: DeviceListingHistory? {
        guard let lastSuccessfulAt else { return nil }
        return DeviceListingHistory(
            deviceUDID: deviceUDID, listedAt: lastSuccessfulAt,
            appCount: appCount ?? 0, completeness: completeness)
    }

    /// A snapshot that knows its history but holds no page: after a restart,
    /// presence is unknown until the device answers again.
    ///
    /// The record never invents a failure. A successful listing that did not
    /// survive as app rows becomes `.historyOnly`, not "the session went stale".
    public var restoredSnapshot: DevicePresenceSnapshot {
        DevicePresenceSnapshot(
            page: nil,
            lastAttemptAt: lastAttemptAt,
            lastUnavailability: lastUnavailability,
            lastRejection: nil,
            history: history)
    }
}
