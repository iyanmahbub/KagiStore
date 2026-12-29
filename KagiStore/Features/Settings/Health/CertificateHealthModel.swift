//
//  CertificateHealthModel.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Combine
import Foundation
import KagiStoreKit

/// The Settings › Certificate Health dashboard.
///
/// Three questions, three answers from three engines: is the signing identity
/// still trusted (OCSP/revocation evidence), will a revoked identity heal itself
/// (`SelfHealingSigner`), and how many of the ten App ID slots are still
/// occupied (`DeveloperPortalService`). The model stores the answers as values
/// so the dashboard can be rendered — and tested — without a network.
@MainActor
final class CertificateHealthModel: ObservableObject {
    /// One certificate row.
    struct Row: Identifiable, Equatable {
        let reference: String
        let commonName: String
        let expiresAt: Date?
        /// The verified answer, when one is held.
        let revocation: RevocationStatus?

        var id: String { reference }

        var statusText: String {
            guard let revocation else { return "Not checked" }
            switch revocation.state {
            case .valid: return "Valid"
            case .revoked: return "Revoked"
            case .unknown: return "Not recognised by the responder"
            case .couldntCheck: return revocation.detail ?? "Could not check"
            }
        }

        /// Whether `SelfHealingSigner` would swap in a backup for this row: only
        /// a revoked identity with verified evidence can heal.
        var canHeal: Bool { revocation?.state == .revoked }

        func expiryText(at now: Date) -> String {
            guard let expiresAt else { return "No expiry recorded" }
            let remaining = expiresAt.timeIntervalSince(now)
            if remaining <= 0 { return "Expired" }
            let days = Int(remaining / 86_400)
            return days > 0 ? "\(days) day(s) left" : "Under a day left"
        }
    }

    /// The slot tracker for a free account: ten App IDs, seven days each.
    struct SlotSummary: Equatable {
        let capacity: Int
        let occupied: Int
        let free: Int
        /// `Expires in 3 d` lines, soonest first.
        let upcomingReleases: [String]

        static let empty = SlotSummary(capacity: 0, occupied: 0, free: 0, upcomingReleases: [])

        var headline: String {
            capacity == 0 ? "No slot data yet" : "\(occupied) of \(capacity) App ID slots in use"
        }
    }

    @Published private(set) var rows: [Row] = []
    @Published private(set) var slots: SlotSummary = .empty
    @Published private(set) var lastCheck: Date?
    /// Whether the Self-Heal toggle is on. Off means a revoked identity refuses.
    @Published var selfHealEnabled = true
    @Published private(set) var lastHealOutcome: String?

    private let clock: () -> Date

    init(clock: @escaping () -> Date = Date.init) {
        self.clock = clock
    }

    var activeRows: [Row] { rows.filter(\.canHeal) }

    /// The dashboard headline: how many identities, how many need attention.
    var headline: String {
        if rows.isEmpty { return "No certificates yet" }
        let revoked = activeRows.count
        return revoked == 0
            ? "\(rows.count) certificate(s), all healthy"
            : "\(rows.count) certificate(s), \(revoked) revoked"
    }

    /// Whether the Self-Heal toggle can do anything: it needs a revoked
    /// identity and at least one usable backup.
    var selfHealAvailable: Bool { !activeRows.isEmpty }

    /// What the toggle's caption says.
    var selfHealExplanation: String {
        guard selfHealEnabled else {
            return "Off: a revoked certificate refuses the signing request."
        }
        guard selfHealAvailable else {
            return "On: when a certificate is revoked, KagiStore signs with a verified backup "
                + "and says which one."
        }
        return "On: \(activeRows.count) revoked identity(ies) would be replaced by a verified "
            + "backup."
    }

    func update(rows: [Row], slots: SlotSummary, now: Date? = nil) {
        self.rows = rows.sorted { $0.commonName < $1.commonName }
        self.slots = slots
        self.lastCheck = now ?? clock()
    }

    /// Records what a heal-aware signing pass produced.
    func record(_ outcome: SelfHealingSigner.Outcome) {
        switch outcome {
        case .signed:
            lastHealOutcome = "Signed with the request's own certificate."
        case .healed(_, let healing):
            lastHealOutcome =
                "Healed: \(healing.from) was revoked, \(healing.to) signed instead."
        case .refused(let refusal):
            lastHealOutcome = refusal.title + " " + refusal.recovery
        }
    }

    /// Builds the slot summary from a portal report.
    static func summary(from report: AppIDSlotReport, now: Date) -> SlotSummary {
        let upcoming = report.occupied
            .sorted { $0.expiresAt < $1.expiresAt }
            .prefix(3)
            .map { slot in
                let seconds = max(0, slot.expiresAt.timeIntervalSince(now))
                let days = Int(seconds / 86_400)
                let hours = Int((seconds.truncatingRemainder(dividingBy: 86_400)) / 3_600)
                return "\(slot.identifier): frees in "
                    + (days > 0 ? "\(days) d \(hours) h" : "\(hours) h")
            }
        return SlotSummary(
            capacity: report.capacity,
            occupied: report.occupied.count,
            free: max(0, report.capacity - report.occupied.count - report.unrecorded.count),
            upcomingReleases: Array(upcoming))
    }
}
