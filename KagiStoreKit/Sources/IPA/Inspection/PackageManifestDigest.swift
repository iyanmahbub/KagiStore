//
//  PackageManifestDigest.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

/// Turns a `PackageManifest` into the ordered, per-bundle rows a manifest
/// viewer shows.
///
/// The manifest records what the analyzer could read, and absence is as
/// meaningful as presence: a bundle with no `CFBundleExecutable` cannot be
/// signed, and a profile that failed to parse is not the same as one that is
/// missing. This type keeps that distinction instead of collapsing every empty
/// value into a blank cell, so a viewer can say *why* a field is empty rather
/// than showing nothing.
///
/// It is a pure projection of stored evidence. It does not re-read the package,
/// decide eligibility, or authorize signing.
public enum PackageManifestDigest {
    /// Why a row has, or does not have, a value.
    public enum FieldState: String, Sendable, Equatable {
        /// The package recorded this value.
        case recorded
        /// The package does not declare this key at all.
        case notDeclared
        /// The package declares something that could not be used as recorded.
        case malformed
    }

    /// One labelled row.
    public struct Field: Sendable, Equatable, Identifiable {
        public let label: String
        /// The readable value; `nil` when there is nothing usable to show.
        public let value: String?
        public let state: FieldState

        public var id: String { label }

        public init(label: String, value: String?, state: FieldState) {
            self.label = label
            self.value = value
            self.state = state
        }
    }

    /// One bundle in the package, with its rows and the problems they imply.
    public struct BundleCard: Sendable, Equatable, Identifiable {
        public let path: String
        public let kind: PackageManifest.BundleKind
        /// Display name when the bundle declares one, otherwise the directory
        /// name, so a card is never untitled.
        public let title: String
        public let identifier: String?
        public let parentPath: String?
        public let fields: [Field]
        public let entitlementKeys: [String]
        /// Human-readable statements about missing or unusable evidence.
        public let issues: [String]

        public var id: String { path }

        /// True when anything about this bundle prevents a clean signing run.
        public var hasIssues: Bool { !issues.isEmpty }
    }

    /// Package-level counts, so a viewer can state the shape before the detail.
    public struct Overview: Sendable, Equatable {
        public struct KindCount: Sendable, Equatable, Identifiable {
            public let kind: PackageManifest.BundleKind
            public let count: Int

            public var id: String { kind.rawValue }
        }

        public let bundleCount: Int
        public let countsByKind: [KindCount]
        public let bundleIssueCount: Int
        public let findingCount: Int
        /// True when the analyzer stopped at its node or dependency bound, in
        /// which case the missing detail is unknown rather than absent.
        public let boundsReached: Bool

        public init(
            bundleCount: Int, countsByKind: [KindCount], bundleIssueCount: Int,
            findingCount: Int, boundsReached: Bool
        ) {
            self.bundleCount = bundleCount
            self.countsByKind = countsByKind
            self.bundleIssueCount = bundleIssueCount
            self.findingCount = findingCount
            self.boundsReached = boundsReached
        }
    }

    /// The order kinds are presented in: the app, then what it contains.
    static let kindOrder: [PackageManifest.BundleKind] = [
        .app, .watchApp, .appExtension, .framework,
    ]

    public static func overview(for manifest: PackageManifest) -> Overview {
        let counts = kindOrder.compactMap { kind -> Overview.KindCount? in
            let count = manifest.bundles.filter { $0.kind == kind }.count
            return count > 0 ? Overview.KindCount(kind: kind, count: count) : nil
        }
        return Overview(
            bundleCount: manifest.bundles.count,
            countsByKind: counts,
            bundleIssueCount: cards(for: manifest).filter(\.hasIssues).count,
            findingCount: manifest.findings.count,
            boundsReached: manifest.nodeLimitReached || manifest.dependencyLimitReached)
    }

    /// Cards ordered by kind, then by path so the tree reads top-down.
    public static func cards(for manifest: PackageManifest) -> [BundleCard] {
        manifest.bundles
            .map(card(for:))
            .sorted { lhs, rhs in
                let left = kindOrder.firstIndex(of: lhs.kind) ?? kindOrder.count
                let right = kindOrder.firstIndex(of: rhs.kind) ?? kindOrder.count
                if left != right { return left < right }
                return lhs.path < rhs.path
            }
    }

    /// Cards of one kind, in the same order.
    public static func cards(
        of kind: PackageManifest.BundleKind,
        in records: [BundleCard]
    ) -> [BundleCard] {
        records.filter { $0.kind == kind }
    }

    /// The readable name of a bundle kind.
    public static func title(for kind: PackageManifest.BundleKind) -> String {
        switch kind {
        case .app: "Application"
        case .watchApp: "Watch app"
        case .appExtension: "App extension"
        case .framework: "Framework"
        }
    }

    static func card(for bundle: PackageManifest.Bundle) -> BundleCard {
        var fields: [Field] = []
        var issues: [String] = []

        let identifier = trimmed(bundle.bundleIdentifier)
        if identifier == nil, requiresExecutable(bundle.kind) {
            issues.append(
                "No bundle identifier was recorded, so this bundle cannot be signed as it stands.")
        }
        fields.append(field("Bundle identifier", identifier))

        fields.append(field("Display name", trimmed(bundle.displayName)))
        fields.append(field("Version", trimmed(bundle.version)))
        fields.append(field("Build", trimmed(bundle.build)))
        fields.append(field("Minimum iOS", trimmed(bundle.minimumOS)))

        // An executable that is referenced but absent is worse than one that
        // is not referenced at all: the Info.plist promises a file the package
        // does not contain.
        let executable = trimmed(bundle.executableReference)
        switch (executable, bundle.executablePresent) {
        case let (reference?, false):
            fields.append(
                Field(
                    label: "Executable", value: "\(reference) (not found in the bundle)",
                    state: .malformed))
            issues.append(
                "The bundle declares the executable \(reference), but that file is missing.")
        case let (reference?, _):
            fields.append(Field(label: "Executable", value: reference, state: .recorded))
        case (nil, true):
            fields.append(
                Field(
                    label: "Executable", value: "Present, but the name is not declared",
                    state: .malformed))
            issues.append("An executable exists but the bundle does not name it.")
        case (nil, _):
            if requiresExecutable(bundle.kind) {
                issues.append("This bundle kind requires an executable and names none.")
            }
            fields.append(
                Field(label: "Executable", value: nil, state: .notDeclared))
        }

        let architectures = bundle.architectures.filter { !$0.isEmpty }
        if architectures.isEmpty {
            fields.append(Field(label: "Architectures", value: nil, state: .notDeclared))
        } else {
            fields.append(
                Field(
                    label: "Architectures", value: architectures.joined(separator: ", "),
                    state: .recorded))
        }

        switch bundle.profileState {
        case .parsed:
            let uuid = trimmed(bundle.profileUUID).map { " · \($0.prefix(8))" } ?? ""
            let seal = bundle.profileSignatureVerified == true ? "sealed" : "seal not verified"
            fields.append(
                Field(
                    label: "Embedded profile", value: "Parsed\(uuid) · \(seal)",
                    state: .recorded))
        case .absent:
            fields.append(
                Field(label: "Embedded profile", value: nil, state: .notDeclared))
        case .malformed:
            fields.append(
                Field(
                    label: "Embedded profile", value: "Present, but it could not be parsed",
                    state: .malformed))
            issues.append(
                "The embedded profile could not be parsed, so its grants are unknown.")
        case .duplicate:
            fields.append(
                Field(
                    label: "Embedded profile", value: "More than one profile is embedded",
                    state: .malformed))
            issues.append("More than one profile is embedded, so the effective grant is ambiguous.")
        }

        let parent = trimmed(bundle.parentPath)
        fields.append(
            Field(label: "Contained in", value: parent ?? "Top level bundle", state: .recorded))

        return BundleCard(
            path: bundle.path,
            kind: bundle.kind,
            title: trimmed(bundle.displayName) ?? directoryName(of: bundle.path),
            identifier: identifier,
            parentPath: parent,
            fields: fields,
            entitlementKeys: bundle.entitlementKeys.filter { !$0.isEmpty },
            issues: issues)
    }

    /// The last path component, or the path itself when it has none.
    static func directoryName(of path: String) -> String {
        let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
        guard let name = trimmed.split(separator: "/").last, !name.isEmpty else {
            return path
        }
        return String(name)
    }

    /// Kinds whose Info.plist must name a Mach-O executable.
    static func requiresExecutable(_ kind: PackageManifest.BundleKind) -> Bool {
        switch kind {
        case .app, .watchApp, .appExtension, .framework: true
        }
    }

    private static func field(_ label: String, _ value: String?) -> Field {
        Field(label: label, value: value, state: value == nil ? .notDeclared : .recorded)
    }

    /// Trims and rejects values that are present but carry no information.
    static func trimmed(_ value: String?) -> String? {
        guard let value else { return nil }
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}

/// Readable names for the `UIDeviceFamily` values an Info.plist records.
///
/// Packages store device support as numbers, so a viewer that shows them raw
/// tells the owner nothing. An unknown value is reported as a numbered family
/// rather than guessed into a device.
public enum DeviceFamilyLabels {
    public static func name(for family: String) -> String {
        switch family.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "1": "iPhone"
        case "2": "iPad"
        case "3": "Apple TV"
        case "4": "Apple Watch"
        case "6": "Apple Watch"
        case "7": "Apple Vision"
        case "9": "Mac"
        case "": "Unnamed family"
        case let other: "Family \(other)"
        }
    }

    /// Names for a recorded list, de-duplicated and in the recorded order.
    public static func names(for families: [String]) -> [String] {
        var seen = Set<String>()
        return
            families
            .map { name(for: $0) }
            .filter { seen.insert($0).inserted }
    }
}
