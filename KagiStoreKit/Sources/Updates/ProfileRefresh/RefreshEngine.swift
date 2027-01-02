//
//  RefreshEngine.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Renews provisioning profiles for library entries before they expire.
///
/// A refresh is deliberately cheaper than a re-sign: when the profile can
/// be renewed in place, only the embedded profile changes and the app's
/// bytes — and therefore its signature — stay untouched. When renewal is
/// impossible (expired profile, changed grant), the engine reports that a
/// full re-sign is required instead of pretending the refresh succeeded.
public actor RefreshEngine {
    public enum RefreshOutcome: Equatable, Sendable {
        /// Nothing needed attention.
        case upToDate
        /// The profile was renewed in place; carries the new expiry.
        case renewed(expiry: Date)
        /// The profile cannot be renewed; the app needs a full re-sign.
        case reSignRequired(reason: String)
        /// Renewal failed for an external reason.
        case failed(String)
    }

    /// The result of one refresh pass over the library.
    public struct RefreshReport: Sendable {
        public let renewed: [String]
        public let reSignRequired: [String: String]
        public let failed: [String: String]
        public let checkedAt: Date

        public var isClean: Bool {
            reSignRequired.isEmpty && failed.isEmpty
        }
    }

    /// Renews a profile through the developer portal or an account relay.
    public typealias ProfileRenewer = @Sendable (ProvisioningProfile) async throws -> ProvisioningProfile

    private let renewer: ProfileRenewer
    private let warningDays: Int
    private let log: StoreLog

    public init(
        warningDays: Int = 3,
        renewer: @escaping ProfileRenewer,
        log: StoreLog = .shared
    ) {
        self.warningDays = warningDays
        self.renewer = renewer
        self.log = log
    }

    /// Whether an entry should be refreshed right now.
    public nonisolated func shouldRefresh(expiry: Date?, now: Date = Date()) -> Bool {
        guard let expiry else { return false }
        return ExpiryCalculator.shouldRefresh(
            expiry: expiry, now: now,
            soonThresholdDays: warningDays)
    }

    /// Refreshes a single profile, choosing the cheap path when possible.
    public func refresh(
        profile: ProvisioningProfile,
        deviceUDID: String? = nil,
        now: Date = Date()
    ) async -> RefreshOutcome {
        // The current profile may already be expired: that is precisely one
        // of the cases where a profile-only renewal is useful. Its CMS signature
        // and grant identity must still be verifiable; only the replacement has
        // to be currently valid. Certificate expiry/revocation is checked by the
        // caller and by the compatibility gate, not inferred from profile expiry.
        guard profile.signatureVerified,
            profile.applicationIdentifier != nil,
            !profile.developerCertificates.isEmpty
        else {
            return .reSignRequired(reason: "the current profile signature or signing grant cannot be verified")
        }
        guard
            ExpiryCalculator.shouldRefresh(
                expiry: profile.expirationDate,
                now: now,
                soonThresholdDays: warningDays)
        else {
            return .upToDate
        }

        do {
            let renewed = try await renewer(profile)
            guard renewed.isValid(now: now) else {
                return .reSignRequired(reason: "renewed profile is not valid")
            }
            if let reason = ProfileOnlyRefreshCompatibility.incompatibility(
                current: profile, renewed: renewed, deviceUDID: deviceUDID, now: now)
            {
                return .reSignRequired(reason: reason)
            }
            log.info("refresh", "Renewed profile \(renewed.uuid)")
            return .renewed(expiry: renewed.expirationDate)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// Runs a pass over a batch of library entries.
    ///
    /// - Parameters:
    ///   - entries: library entries with their current profile expiry.
    ///   - profiles: the profiles keyed by bundle identifier, when the
    ///     caller has them resolved.
    public func refreshAll(
        entries: [(bundleIdentifier: String, expiry: Date?)],
        profiles: [String: ProvisioningProfile],
        deviceUDIDs: [String: String] = [:],
        now: Date = Date()
    ) async -> RefreshReport {
        var renewed: [String] = []
        var reSign: [String: String] = [:]
        var failed: [String: String] = [:]

        for entry in entries {
            guard shouldRefresh(expiry: entry.expiry, now: now) else { continue }
            guard let profile = profiles[entry.bundleIdentifier] else {
                reSign[entry.bundleIdentifier] = "no profile on record"
                continue
            }
            switch await refresh(
                profile: profile, deviceUDID: deviceUDIDs[entry.bundleIdentifier], now: now)
            {
            case .upToDate:
                continue
            case .renewed:
                renewed.append(entry.bundleIdentifier)
            case .reSignRequired(let reason):
                reSign[entry.bundleIdentifier] = reason
            case .failed(let reason):
                failed[entry.bundleIdentifier] = reason
            }
        }

        return RefreshReport(
            renewed: renewed, reSignRequired: reSign,
            failed: failed, checkedAt: now)
    }

    /// The next moment a scheduled refresh becomes worthwhile.
    public nonisolated func nextWake(after expiries: [Date], now: Date = Date()) -> Date? {
        expiries
            .compactMap {
                ExpiryCalculator.nextRefreshDelay(
                    expiry: $0, now: now,
                    soonThresholdDays: warningDays)
            }
            .map { now.addingTimeInterval($0) }
            .min()
    }
}
