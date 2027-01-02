//
//  DeviceInstallEvidence.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Device listings turned into installation evidence, and nothing else.
///
/// `InstallEvidence` has exactly one route to `isInstalled`, and this is the
/// only code that knows how to walk it: a record returned by a device session,
/// naming an app and a version. Everything else — a download, an export, a
/// signed package, a handoff — stops at `prepared` or `handedOff`, which report
/// themselves as not installed.
///
/// A record that cannot name both an app and a version is not evidence of
/// anything, and a bundle that is absent from the listing is reported as
/// `planned` rather than as missing, because an absent record is the absence of
/// evidence, not evidence of absence.
public enum DeviceInstallEvidence {
    /// Evidence from one record, or `nil` when the record cannot support a claim.
    public static func evidence(for record: DeviceAppRecord) -> InstallEvidence? {
        let identifier = record.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let version = record.versionString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard record.isSideloaded,
            !identifier.isEmpty, identifier.contains("."), !version.isEmpty
        else {
            return nil
        }
        return .deviceReported(bundleIdentifier: identifier, version: version)
    }

    /// Evidence for every usable record, keyed by bundle identifier.
    ///
    /// A duplicate identifier keeps the first record: the device is the authority
    /// on presence, not on which of two rows to believe.
    public static func evidence(in records: [DeviceAppRecord]) -> [String: InstallEvidence] {
        var result: [String: InstallEvidence] = [:]
        for record in records {
            guard case .deviceReported(let identifier, _)? = evidence(for: record) else {
                continue
            }
            if result[identifier] == nil {
                result[identifier] = evidence(for: record)
            }
        }
        return result
    }

    /// What the screen may say about one bundle, given a device listing.
    public static func report(
        for bundleIdentifier: String, in records: [DeviceAppRecord]
    ) -> InstallStateReport {
        let identifier = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard
            let record = records.first(where: {
                $0.isSideloaded
                    && $0.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines) == identifier
            }), let evidence = evidence(for: record)
        else {
            return InstallEvidence.none.report
        }
        return evidence.report
    }

    /// Reports for every usable record, keyed by bundle identifier.
    public static func reports(in records: [DeviceAppRecord]) -> [String: InstallStateReport] {
        evidence(in: records).mapValues(\.report)
    }

    /// Evidence for every usable record in a retrieved listing page.
    ///
    /// Only a complete page contributes. An incomplete page may know that an app
    /// is present, but it cannot support anything else, and installation success
    /// is never taken from it.
    public static func evidence(in page: DeviceListingPage) -> [String: InstallEvidence] {
        guard page.isComplete else { return [:] }
        return evidence(in: page.apps)
    }

    /// What the screen may say about one bundle, given a retrieved page.
    public static func report(
        for bundleIdentifier: String, in page: DeviceListingPage
    ) -> InstallStateReport {
        guard page.isComplete else { return InstallEvidence.none.report }
        return report(for: bundleIdentifier, in: page.apps)
    }

    /// Whether a listing may support a claim about `bundleIdentifier` at all.
    ///
    /// Presence needs a page from this device; absence needs a complete one.
    public static func canClaimAbsence(
        from listing: DeviceAppListing,
        expectation: DeviceListingExpectation = DeviceListingExpectation(),
        now: Date = Date()
    ) -> Bool {
        guard case .success(let page) = listing.accepted(expectation: expectation, now: now)
        else { return false }
        return page.isComplete
    }

    /// Whether a device report may be treated as current for `expectedVersion`.
    ///
    /// A device may report an older build than the one just prepared; that is
    /// presence evidence, not update evidence, and the distinction is the
    /// caller's to show rather than to smooth over.
    public static func isCurrent(
        _ evidence: InstallEvidence, expectingVersion expectedVersion: String
    ) -> Bool {
        guard case .deviceReported(_, let version) = evidence else { return false }
        return version.compare(
            expectedVersion.trimmingCharacters(in: .whitespacesAndNewlines),
            options: .numeric) == .orderedSame
    }
}
