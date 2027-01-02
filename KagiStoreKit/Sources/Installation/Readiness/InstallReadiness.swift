//
//  InstallReadiness.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// What a package needs before an install is attempted: room to expand, an OS at
/// least as new as the package asks for, and enough free Apple ID slots.
///
/// All three failures are cheap to detect and expensive to discover halfway
/// through a signing run, which is why they are computed here, before the first
/// byte is written, and phrased as an action rather than an error.
public enum InstallReadiness {
    /// The space an install needs on top of the package itself.
    ///
    /// An install does not just copy the package: the archive is unpacked, the
    /// bundle is re-signed into a payload, the payload is packed again and the
    /// installer stages a copy. 2.5× the package covers every intermediate with
    /// room to spare, and it is the number the guard has always used, so a
    /// package that installed yesterday is not refused today.
    public static let headroomMultiplier = 2.5

    /// Below this multiple the device will very likely run out mid-install.
    public static let criticalMultiplier = 1.25

    public enum StorageVerdict: Equatable, Sendable {
        case sufficient
        /// Enough room, but less than the full headroom: offer the cleanup hint.
        case warning
        /// Below even the critical multiple: refuse with a critical warning.
        case critical
    }

    /// The free space an install of `packageBytes` should have.
    public static func requiredFreeBytes(packageBytes: Int64) -> Int64 {
        guard packageBytes > 0 else { return 0 }
        let scaled = Double(packageBytes) * headroomMultiplier
        // Round up: a shortfall of one byte is still a shortfall.
        return Int64(scaled.rounded(.up))
    }

    /// How much free space the package-wide install needs, and how urgent it is.
    public static func storageVerdict(freeBytes: Int64, packageBytes: Int64) -> StorageVerdict {
        guard packageBytes > 0 else { return .sufficient }
        let free = max(0, freeBytes)
        let required = requiredFreeBytes(packageBytes: packageBytes)
        if free >= required { return .sufficient }
        let criticalFloor = Int64((Double(packageBytes) * criticalMultiplier).rounded(.up))
        return free < criticalFloor ? .critical : .warning
    }

    /// A shortfall, in bytes, or nil when there is none.
    public static func shortfall(freeBytes: Int64, packageBytes: Int64) -> Int64? {
        let required = requiredFreeBytes(packageBytes: packageBytes)
        guard freeBytes < required else { return nil }
        return required - max(0, freeBytes)
    }

    public enum OSVerdict: Equatable, Sendable {
        /// The device's iOS is at least what the package asks for.
        case compatible
        /// The package asks for a newer iOS than this device runs.
        case tooNew(packageMinimum: String, deviceVersion: String)
        /// The package declares no `MinimumOSVersion`, or it is unreadable.
        case undeclared
    }

    /// Compares a package's `MinimumOSVersion` with the running system.
    ///
    /// Summary only, for the case an empty or malformed `MinimumOSVersion` would
    /// otherwise be reported as a failure: the package has not said, so the honest
    /// answer is "undeclared", not "incompatible".
    public static func osVerdict(packageMinimum: String?, deviceVersion: String) -> OSVerdict {
        guard let raw = packageMinimum?.trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty,
            let packageVersion = parseVersion(raw),
            let device = parseVersion(deviceVersion)
        else {
            return .undeclared
        }
        guard packageVersion > device else { return .compatible }
        return .tooNew(packageMinimum: raw, deviceVersion: deviceVersion)
    }

    /// The value "Patch MinimumOSVersion" writes.
    ///
    /// Not the device's full version: a patch means "this package runs here", so
    /// the declaration becomes the device version it will be installed on. The
    /// caller writes this into `PackageEditOptions.minimumOS`.
    public static func patchedMinimumOS(deviceVersion: String) -> String? {
        guard let version = parseVersion(deviceVersion) else { return nil }
        return version.description
    }

    /// A dotted version, compared numerically.
    ///
    /// `OperatingSystemVersion` looks like the obvious type for this and is not:
    /// it is `Equatable` only, so two of them cannot be ordered, and it has no
    /// textual form. Comparing the three integers is the whole of the work, and
    /// doing it here keeps "18.0 is newer than 17.9.9" true.
    public struct PackageVersion: Equatable, Comparable, Sendable, CustomStringConvertible {
        public let major: Int
        public let minor: Int
        public let patch: Int

        public init(major: Int, minor: Int, patch: Int) {
            self.major = major
            self.minor = minor
            self.patch = patch
        }

        public var description: String { "\(major).\(minor).\(patch)" }

        public static func < (left: PackageVersion, right: PackageVersion) -> Bool {
            (left.major, left.minor, left.patch) < (right.major, right.minor, right.patch)
        }
    }

    /// "16.4" → 16.4.0. Accepts a suffix such as "16.4.1" and ignores a trailing
    /// build or letter, as `MinimumOSVersion` sometimes carries.
    public static func parseVersion(_ raw: String) -> PackageVersion? {
        let parts = raw.split(separator: ".").prefix(3)
        guard !parts.isEmpty else { return nil }
        var numbers: [Int] = []
        for part in parts {
            let digits = part.prefix { $0.isNumber }
            guard let value = Int(digits) else { return nil }
            numbers.append(value)
        }
        while numbers.count < 3 { numbers.append(0) }
        return PackageVersion(
            major: numbers[0], minor: numbers[1], patch: numbers[2])
    }
}

/// The App IDs one install will consume, from the weekly ledger.
///
/// Named a plan, not a tracker: the app already keeps a device-local
/// `AppIDSlotTracker` whose numbers this screen also shows. This is the arithmetic
/// over the ledger — "this install needs three, one is left" — and it charges
/// nothing.
///
/// A free account may create ten App IDs a week and the main app plus each
/// embedded extension is a separate App ID. This turns that arithmetic into a
/// sentence before the run starts — "Uses 3 of 10 remaining App IDs" — and says
/// whether dropping the extensions would make an otherwise impossible install
/// fit. It reads the existing weekly ledger; it never charges it.
public struct WeeklyAppIDPlan: Equatable, Sendable {
    /// Apple's weekly limit for a free account, from the ledger.
    public let weeklyLimit: Int
    /// App IDs already created this week for this team.
    public let used: Int
    /// App IDs this install needs that are not already counted.
    public let required: Int
    /// The main bundle identifier, for the summary line.
    public let bundleIdentifier: String

    public init(
        weeklyLimit: Int,
        used: Int,
        required: Int,
        bundleIdentifier: String = ""
    ) {
        self.weeklyLimit = max(0, weeklyLimit)
        self.used = max(0, used)
        self.required = max(0, required)
        self.bundleIdentifier = bundleIdentifier
    }

    /// The slots left before this install.
    public var remaining: Int { max(0, weeklyLimit - used) }

    /// Slots left after it, which is what the next install has to work with.
    public var remainingAfterInstall: Int { max(0, remaining - required) }

    /// True when the install fits inside what is left this week.
    public var fits: Bool { required <= remaining }

    /// True when dropping the embedded extensions would make it fit.
    ///
    /// Only meaningful when there is at least one extension: a main app that does
    /// not fit on its own cannot be rescued by dropping anything.
    public var fitsWithoutExtensions: Bool { required > 0 && 1 <= remaining }

    /// How many App IDs dropping the extensions would save.
    public var extensionsSaved: Int { max(0, required - 1) }

    /// "Uses 3 of 10 remaining App IDs."
    public var summary: String {
        "Uses \(required) of \(remaining) remaining App IDs."
    }

    /// The full sentence, including what is left afterwards.
    public var detailedSummary: String {
        guard fits else {
            return "This install needs \(required) App ID(s) and only \(remaining) remain this week."
        }
        return "\(summary) \(remainingAfterInstall) will remain."
    }

    /// The plan for one install, from the ledger and the identifiers involved.
    ///
    /// Identifiers already recorded this week cost nothing: the portal returns
    /// the existing App ID instead of creating a new one, and counting them again
    /// would refuse an install that would have worked.
    public static func plan(
        bundleIdentifier: String,
        embeddedExtensionIdentifiers: [String],
        alreadyCreatedIdentifiers: Set<String>,
        status: AppleIDAppIDUsageLedger.Status
    ) -> WeeklyAppIDPlan {
        let created = Set(alreadyCreatedIdentifiers.map { $0.lowercased() })
        let identifiers = [bundleIdentifier] + embeddedExtensionIdentifiers
        let needed = Set(
            identifiers
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )
        let fresh = needed.subtracting(created)
        return WeeklyAppIDPlan(
            weeklyLimit: status.weeklyLimit,
            used: status.used,
            required: fresh.count,
            bundleIdentifier: bundleIdentifier)
    }

    /// Convenience for a package with no embedded extensions.
    public static func plan(
        bundleIdentifier: String,
        alreadyCreatedIdentifiers: Set<String>,
        status: AppleIDAppIDUsageLedger.Status
    ) -> WeeklyAppIDPlan {
        plan(
            bundleIdentifier: bundleIdentifier,
            embeddedExtensionIdentifiers: [],
            alreadyCreatedIdentifiers: alreadyCreatedIdentifiers,
            status: status)
    }
}
