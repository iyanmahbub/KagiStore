//
//  ProvisioningProfileCleaner.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Deciding which of the profiles already on the device are worth keeping.
///
/// A free Apple ID holds a small, fixed number of profiles, and the ones that
/// pile up are almost never the ones being used: an expired profile for the app
/// you sideloaded in March, two profiles for the same bundle because the
/// certificate was renewed, and a profile for an app that has since been
/// deleted. Removing the wrong one costs a re-sign and a reinstall, so this type
/// is a planner and not a delete loop: it returns a decision per profile, with
/// the reason, and only touches profiles this install wrote.
///
/// A profile this install did not write — one dropped in by a configuration
/// profile, another tool, or a corporate MDM enrollment — is always kept. The
/// tool cannot know why it exists, and guessing is how a device loses a profile
/// it needed.
public struct ProvisioningProfileCleaner: Sendable {

    /// One profile as it exists on the device, without the profile body.
    ///
    /// `appID` is the bundle identifier the profile's entitlements name, so the
    /// cleaner can group profiles that would sign the same app.
    public struct Candidate: Sendable, Equatable, Identifiable {
        /// The profile's UUID, as iOS reports it.
        public let uuid: String
        /// The display name, shown in the report.
        public let name: String
        /// The bundle identifier this profile signs.
        public let appID: String
        /// When the profile stops being accepted.
        public let expirationDate: Date
        /// Whether this install created the profile.
        public let isManagedHere: Bool

        public var id: String { uuid }

        public init(
            uuid: String,
            name: String,
            appID: String,
            expirationDate: Date,
            isManagedHere: Bool
        ) {
            self.uuid = uuid
            self.name = name
            self.appID = appID
            self.expirationDate = expirationDate
            self.isManagedHere = isManagedHere
        }
    }

    /// Why a profile is being removed.
    public enum RemovalReason: String, Sendable, CaseIterable {
        /// The expiration date has passed, so it signs nothing.
        case expired
        /// Another profile for the same bundle expires later.
        case superseded
        /// The app the profile signs is no longer installed.
        case orphaned

        /// One line for the report row.
        public var explanation: String {
            switch self {
            case .expired:
                return "expired, so it can no longer sign anything"
            case .superseded:
                return "a newer profile for the same bundle supersedes it"
            case .orphaned:
                return "the app it signs is no longer installed"
            }
        }
    }

    /// What to do with one profile.
    public enum Verdict: Sendable, Equatable {
        /// Keep it, and why.
        case keep(KeepReason)
        /// Remove it, and why.
        case remove(RemovalReason)

        public var isRemoval: Bool {
            if case .remove = self { return true }
            return false
        }
    }

    /// The positive half of the vocabulary: a reason to keep something.
    public enum KeepReason: String, Sendable, CaseIterable {
        /// Not this install's profile, so never touched.
        case notManagedHere
        /// Still valid and the newest for its bundle.
        case current

        public var explanation: String {
            switch self {
            case .notManagedHere:
                return "not created by this install, so it is left alone"
            case .current:
                return "still valid and the newest for its bundle"
            }
        }
    }

    /// One decision.
    public struct Decision: Sendable, Equatable, Identifiable {
        public let candidate: Candidate
        public let verdict: Verdict

        public var id: String { candidate.uuid }

        public init(candidate: Candidate, verdict: Verdict) {
            self.candidate = candidate
            self.verdict = verdict
        }
    }

    /// The whole plan.
    public struct Report: Sendable, Equatable {
        /// Every profile, in the order it was given.
        public let decisions: [Decision]

        public init(decisions: [Decision]) {
            self.decisions = decisions
        }

        /// What a confirmed clean would delete.
        public var removals: [Decision] { decisions.filter(\.verdict.isRemoval) }
        /// What survives.
        public var kept: [Decision] { decisions.filter { !$0.verdict.isRemoval } }
        /// Removals for one reason, so the sheet can offer a partial clean.
        public func removals(_ reason: RemovalReason) -> [Decision] {
            removals.filter { $0.verdict == .remove(reason) }
        }

        /// One sentence for the button: what will happen if it is tapped.
        public var summary: String {
            if decisions.isEmpty { return "There are no provisioning profiles on this device." }
            if removals.isEmpty {
                return "All \(decisions.count) provisioning profiles are worth keeping."
            }
            let parts = RemovalReason.allCases.compactMap { reason -> String? in
                let count = removals(reason).count
                return count == 0 ? nil : "\(count) \(reason.rawValue)"
            }
            return "Remove \(removals.count) of \(decisions.count) profiles: "
                + parts.joined(separator: ", ") + "."
        }
    }

    /// Profiles kept behind on ordering ties, so the plan is stable across runs.
    public init() {}

    /// Plan a clean.
    ///
    /// - Parameters:
    ///   - candidates: The profiles found on the device.
    ///   - installedAppIDs: The bundle identifiers currently installed.
    ///   - now: The comparison point for expiry.
    public func plan(
        candidates: [Candidate],
        installedAppIDs: Set<String>,
        now: Date
    ) -> Report {
        let installed = Set(installedAppIDs.map { $0.lowercased() })
        // The newest unexpired profile per bundle, decided before orphans so a
        // superseded profile is reported as superseded rather than twice.
        var winners: [String: Candidate] = [:]
        for candidate in candidates where candidate.isManagedHere && candidate.expirationDate > now {
            let key = candidate.appID.lowercased()
            guard let current = winners[key] else {
                winners[key] = candidate
                continue
            }
            if isNewer(candidate, than: current) { winners[key] = candidate }
        }

        let decisions = candidates.map { candidate -> Decision in
            guard candidate.isManagedHere else {
                return Decision(candidate: candidate, verdict: .keep(.notManagedHere))
            }
            guard candidate.expirationDate > now else {
                return Decision(candidate: candidate, verdict: .remove(.expired))
            }
            let key = candidate.appID.lowercased()
            if let winner = winners[key], winner.uuid != candidate.uuid {
                return Decision(candidate: candidate, verdict: .remove(.superseded))
            }
            guard installed.contains(key) else {
                return Decision(candidate: candidate, verdict: .remove(.orphaned))
            }
            return Decision(candidate: candidate, verdict: .keep(.current))
        }
        return Report(decisions: decisions)
    }

    /// Later expiry wins; on a tie the higher UUID wins so the answer does not
    /// depend on the order iOS happened to list the profiles in.
    private func isNewer(_ lhs: Candidate, than rhs: Candidate) -> Bool {
        if lhs.expirationDate != rhs.expirationDate {
            return lhs.expirationDate > rhs.expirationDate
        }
        return lhs.uuid > rhs.uuid
    }
}
