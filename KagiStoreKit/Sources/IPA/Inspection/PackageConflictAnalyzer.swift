//
//  PackageConflictAnalyzer.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation

private func normalizedConflictDigest(_ value: String?) -> String? {
    guard let value, value.count == 64,
        value.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "0123456789abcdefABCDEF").contains($0) })
    else { return nil }
    return value.lowercased()
}

private func safeConflictText(_ value: String, limit: Int) -> String {
    var text = String(value.unicodeScalars.prefix(limit).map { scalar in
        CharacterSet.controlCharacters.contains(scalar) ? " " : String(scalar)
    }.joined())
    if let expression = try? NSRegularExpression(
        pattern: #"(?i)(access[_-]?token|token|password|authorization|api[_-]?key|secret|credential|signature)=([^|,;\s]+)"#)
    {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        text = expression.stringByReplacingMatches(in: text, range: range, withTemplate: "$1=[REDACTED]")
    }
    return text
}

/// Evidence-based conflict and inconsistency findings across inspected packages.
/// It combines existing inspection reports and manifests; it does not re-parse
/// archives or claim static observations prove runtime behavior.
public enum PackageConflictAnalyzer {
    public enum Severity: String, Codable, Sendable, CaseIterable {
        case critical, warning, informational, unknown
    }
    public enum Certainty: String, Codable, Sendable {
        case confirmed, staticObservation, uncertain
    }
    public enum Kind: String, Codable, Sendable {
        case duplicateBundleIdentifier, packageVariant, versionDivergence
        case extensionHierarchy, dependencyDivergence, provenanceMismatch
        case digestMismatch, libraryRecordMismatch, metadataUnavailable, replacementReview
    }

    public struct PackageEvidence: Sendable {
        public let entry: LibraryEntry?
        public let report: IPAInspectionReport?
        public let manifest: PackageManifest?
        /// Hash of current retained bytes when safely available.
        public let verifiedFileSHA256: String?
        public let displayLabel: String

        public init(
            entry: LibraryEntry? = nil, report: IPAInspectionReport? = nil,
            manifest: PackageManifest? = nil, verifiedFileSHA256: String? = nil,
            displayLabel: String? = nil
        ) {
            self.entry = entry
            self.report = report
            self.manifest = manifest
            self.verifiedFileSHA256 = Self.normalize(verifiedFileSHA256)
            self.displayLabel = safeConflictText(displayLabel ?? entry?.name ?? report?.displayName ?? "Package", limit: 160)
        }

        public var observedBundleIdentifier: String? {
            report?.bundleIdentifier ?? manifest?.bundles.first(where: { $0.kind == .app })?.bundleIdentifier
        }
        public var observedVersion: String? {
            report?.version ?? manifest?.bundles.first(where: { $0.kind == .app })?.version
        }
        public var observedSHA256: String? {
            Self.normalize(verifiedFileSHA256 ?? report?.packageSHA256 ?? manifest?.packageSHA256)
        }
        public var stableID: String {
            "\(observedBundleIdentifier ?? entry?.bundleIdentifier ?? "unknown")|\(observedSHA256 ?? "digest-unavailable")"
        }

        private static func normalize(_ value: String?) -> String? {
            normalizedConflictDigest(value)
        }
    }

    public struct Finding: Codable, Sendable, Equatable, Identifiable {
        public let id: String
        public let kind: Kind
        public let severity: Severity
        public let certainty: Certainty
        public let packageIDs: [String]
        public let packageLabels: [String]
        public let component: String
        public let source: String
        public let evidence: [String]
        public let explanation: String
        public let recommendedAction: String

        public init(
            id: String, kind: Kind, severity: Severity, certainty: Certainty,
            packageIDs: [String], packageLabels: [String], component: String,
            source: String, evidence: [String], explanation: String,
            recommendedAction: String
        ) {
            self.id = safeConflictText(id, limit: 2_048)
            self.kind = kind
            self.severity = severity
            self.certainty = certainty
            self.packageIDs = Array(packageIDs.prefix(64).map { safeConflictText($0, limit: 256) })
            self.packageLabels = Array(packageLabels.prefix(64).map { safeConflictText($0, limit: 160) })
            self.component = safeConflictText(component, limit: 512)
            self.source = safeConflictText(source, limit: 160)
            self.evidence = Array(evidence.prefix(16).map { safeConflictText($0, limit: 512) })
            self.explanation = safeConflictText(explanation, limit: 1_024)
            self.recommendedAction = safeConflictText(recommendedAction, limit: 1_024)
        }
    }

    public struct ReplacementAssessment: Sendable, Equatable {
        public enum State: String, Sendable, Equatable { case blocked, reviewRequired, eligibleForExplicitConfirmation, unavailable }
        public let state: State
        public let findings: [Finding]
        public var canContinueToConfirmation: Bool {
            state == .reviewRequired || state == .eligibleForExplicitConfirmation
        }
    }

    /// Analyzes no more than 64 packages, 512 bundle records per manifest, and
    /// 2,048 dependency records per manifest. Bounds are surfaced as unknown.
    public static func analyze(_ packages: [PackageEvidence]) -> [Finding] {
        let selected = Array(packages.prefix(64)).sorted {
            [$0.stableID, $0.displayLabel].lexicographicallyPrecedes([$1.stableID, $1.displayLabel])
        }
        var findings: [Finding] = []
        var findingsTruncated = false
        func append(
            _ kind: Kind, severity: Severity, certainty: Certainty,
            packages affected: [PackageEvidence], component: String,
            source: String, evidence: [String], explanation: String, action: String
        ) {
            guard findings.count < 2_047 else {
                findingsTruncated = true
                return
            }
            let ids = Array(Set(affected.map(\.stableID))).sorted()
            let labels = Array(Set(affected.map(\.displayLabel))).sorted()
            let safeEvidence = Array(evidence.prefix(16).map { String($0.prefix(512)) })
            let key = [kind.rawValue, ids.joined(separator: ","), component, safeEvidence.joined(separator: "|")]
                .joined(separator: "#")
            findings.append(Finding(
                id: String(key.prefix(2_048)), kind: kind, severity: severity,
                certainty: certainty, packageIDs: ids, packageLabels: labels,
                component: String(component.prefix(512)), source: String(source.prefix(160)),
                evidence: safeEvidence, explanation: String(explanation.prefix(1_024)),
                recommendedAction: String(action.prefix(1_024))))
        }
        if packages.count > 64 {
            append(.metadataUnavailable, severity: .unknown, certainty: .uncertain,
                packages: [], component: "Package set", source: "Analysis bound",
                evidence: ["Only the first 64 packages were analyzed; \(packages.count - 64) were omitted."],
                explanation: "The package set exceeded the bounded conflict-analysis limit.",
                action: "Review the remaining packages in another bounded batch.")
        }

        for package in selected {
            let report = package.report
            let reportDigest = normalizedConflictDigest(report?.packageSHA256)
            if report != nil && reportDigest == nil {
                append(.metadataUnavailable, severity: .unknown, certainty: .uncertain,
                    packages: [package], component: "Package SHA-256",
                    source: "Inspected report digest metadata",
                    evidence: ["The report digest is missing or malformed; byte identity cannot be established."],
                    explanation: "A malformed digest is not treated as evidence that package bytes conflict.",
                    action: "Recompute the digest from the current regular package file and reinspect.")
            }
            if let reportDigest, let verified = package.verifiedFileSHA256, verified != reportDigest {
                append(.digestMismatch, severity: .critical, certainty: .confirmed,
                    packages: [package], component: report?.bundleIdentifier ?? "Main app",
                    source: "Independent file SHA-256 and IPA inspection report",
                    evidence: ["File SHA-256: \(verified)", "Inspection SHA-256: \(reportDigest)"],
                    explanation: "The retained archive bytes do not match the inspected report.",
                    action: "Do not replace or export from this stale result. Reinspect the current file and review Library history.")
            }
            if let reportDigest, let manifest = package.manifest,
                let manifestDigest = normalizedConflictDigest(manifest.packageSHA256),
                manifestDigest != reportDigest
            {
                append(.digestMismatch, severity: .critical, certainty: .confirmed,
                    packages: [package], component: report?.bundleIdentifier ?? "Main app",
                    source: "Package manifest and IPA inspection report",
                    evidence: ["Manifest SHA-256: \(manifestDigest)", "Inspection SHA-256: \(reportDigest)"],
                    explanation: "The manifest was produced for different archive bytes than the inspection report.",
                    action: "Discard the stale manifest and re-run inspection before taking any action.")
            }
            if let entry = package.entry, let report {
                if entry.bundleIdentifier != report.bundleIdentifier {
                    append(.libraryRecordMismatch, severity: .critical, certainty: .confirmed,
                        packages: [package], component: report.bundleIdentifier,
                        source: "Library record and inspected primary bundle identifier",
                        evidence: ["Library identifier: \(entry.bundleIdentifier)", "Archive identifier: \(report.bundleIdentifier)"],
                        explanation: "The Library entry identity does not match the inspected package's main bundle identity.",
                        action: "Do not sign or replace this record. Reconcile the index through a validated import or recovery workflow.")
                }
                if entry.versionString != report.version {
                    append(.libraryRecordMismatch, severity: .warning, certainty: .confirmed,
                        packages: [package], component: entry.bundleIdentifier,
                        source: "Library version label and inspected package metadata",
                        evidence: ["Library version: \(entry.versionString)", "Archive version: \(report.version)"],
                        explanation: "The Library display version differs from the package's inspected version.",
                        action: "Review the import lineage and reindex only after verifying the package bytes and identity.")
                }
                if let provenance = entry.sourceProvenance, provenance.version != report.version {
                    append(.provenanceMismatch, severity: .warning, certainty: .confirmed,
                        packages: [package], component: entry.bundleIdentifier,
                        source: "Stable Library source provenance and inspected package version",
                        evidence: ["Provenance version: \(provenance.version)", "Archive version: \(report.version)"],
                        explanation: "Recorded publication version attribution differs from the package's inspected version.",
                        action: "Verify the feed/link identity and package digest. Do not infer publisher authenticity from matching labels.")
                }
                if let currentURL = entry.packageURL,
                    let historyURL = entry.packageLineage.last?.packageURL,
                    historyURL.standardizedFileURL != currentURL.standardizedFileURL
                {
                    append(.libraryRecordMismatch, severity: .warning, certainty: .confirmed,
                        packages: [package], component: entry.bundleIdentifier,
                        source: "Current Library package URL and latest lineage record",
                        evidence: ["The current indexed artifact path differs from the latest history path."],
                        explanation: "The Library pointer and latest package lineage record refer to different artifact locations.",
                        action: "Review the saved index and lineage before replacing or removing this package.")
                }
            }
            if let entry = package.entry, let reportDigest {
                if let latest = entry.packageLineage.last, latest.packageSHA256 != reportDigest {
                    append(.digestMismatch, severity: .critical, certainty: .confirmed,
                        packages: [package], component: entry.bundleIdentifier,
                        source: "Library package lineage versus inspected SHA-256",
                        evidence: ["Latest lineage digest: \(latest.packageSHA256)", "Inspection digest: \(reportDigest)"],
                        explanation: "Library history's current artifact digest disagrees with the bytes inspected for this entry.",
                        action: "Do not mutate the entry. Revalidate the indexed file and recover from recorded package history.")
                }
                if let latest = entry.packageLineage.last,
                    let oldProvenance = latest.sourceProvenance,
                    let currentProvenance = entry.sourceProvenance, oldProvenance != currentProvenance
                {
                    append(.provenanceMismatch, severity: .warning, certainty: .confirmed,
                        packages: [package], component: entry.bundleIdentifier,
                        source: "Library entry and latest package lineage provenance",
                        evidence: ["Current provenance record differs from the latest lineage record."],
                        explanation: "The Library's current attribution and its latest artifact history disagree.",
                        action: "Review source and replacement history; neither attribution proves authenticity.")
                }
            }

            guard let report, let manifest = package.manifest else {
                append(.metadataUnavailable, severity: .unknown, certainty: .uncertain,
                    packages: [package], component: package.entry?.bundleIdentifier ?? "Main app",
                    source: "Inspection and package manifest", evidence: [
                        report == nil ? "No completed IPA inspection report is available." : "No completed package manifest is available.",
                    ], explanation: "Bundle identity, hierarchy, and dependency evidence is incomplete; missing metadata is not treated as a conflict.",
                    action: "Reinspect the retained IPA/TIPA. If analysis remains unavailable, preserve the package and review its archive manually.")
                continue
            }
            let bundles = Array(manifest.bundles.prefix(512))
            let dependencies = Array(manifest.dependencies.prefix(2_048))
            let manifestFindings = Array(manifest.findings.prefix(512))
            if !bundles.contains(where: { $0.kind == .app })
                || manifestFindings.contains(where: { $0.id.hasPrefix("bundle-info-") || $0.id == "metadata-budget" })
            {
                append(.metadataUnavailable, severity: .unknown, certainty: .uncertain,
                    packages: [package], component: report.bundleIdentifier,
                    source: "Bounded package manifest findings",
                    evidence: manifestFindings.filter {
                        $0.id.hasPrefix("bundle-info-") || $0.id == "metadata-budget"
                    }.prefix(8).map(\.message),
                    explanation: "The main app or some bundle metadata could not be fully established.",
                    action: "Resolve the archive metadata issue and reinspect; omitted components are not presumed absent.")
            }
            if bundles.count >= 512 || dependencies.count >= 2_048
                || manifest.nodeLimitReached || manifest.dependencyLimitReached
            {
                append(.metadataUnavailable, severity: .unknown, certainty: .uncertain,
                    packages: [package], component: "Bounded package inventory",
                    source: "Package analysis bounds", evidence: [
                        "Bundle records: \(bundles.count)",
                        "Dependency records: \(dependencies.count)",
                    ], explanation: "Some component or dependency evidence may have been omitted by configured limits.",
                    action: "Review the package in a smaller scope or inspect omitted archive members manually.")
            }
            let codeIdentifierGroups = Dictionary(grouping: report.codeSignatureImages.prefix(1_024).compactMap { image -> (String, String)? in
                guard let identifier = image.codeDirectoryIdentifier, !identifier.isEmpty else { return nil }
                return (identifier, image.imagePath)
            }, by: { $0.0 })
            for (identifier, images) in codeIdentifierGroups.sorted(by: { $0.key < $1.key }) {
                let paths = Array(Set(images.map(\.1))).sorted()
                guard paths.count > 1 else { continue }
                append(.duplicateBundleIdentifier, severity: .warning, certainty: .staticObservation,
                    packages: [package], component: identifier,
                    source: "Observed CodeDirectory identifiers in inspected executable images",
                    evidence: paths,
                    explanation: "Multiple executable images report the same code-signing identifier. This static field is not an authenticated identity or proof of a signing failure.",
                    action: "Review each image's bundle assignment and signing plan; do not rewrite signatures or identifiers automatically.")
            }
            let groups = Dictionary(grouping: bundles.compactMap { bundle -> (String, PackageManifest.Bundle)? in
                guard let identifier = bundle.bundleIdentifier, !identifier.isEmpty else { return nil }
                return (identifier, bundle)
            }, by: { $0.0 })
            for (identifier, values) in groups.sorted(by: { $0.key < $1.key }) where values.count > 1 {
                append(.duplicateBundleIdentifier, severity: .critical, certainty: .confirmed,
                    packages: [package], component: identifier,
                    source: "Bundle identifiers in inspected package manifest",
                    evidence: values.map { "\($0.1.kind.rawValue): \($0.1.path)" }.sorted(),
                    explanation: "Multiple app, extension, watch-app, or framework bundles declare the same identifier in one archive.",
                    action: "Review the upstream package and signing requirements manually. KagiStore will not rewrite identifiers, entitlements, profiles, or signatures.")
            }
            var bundleByPath: [String: PackageManifest.Bundle] = [:]
            for bundle in bundles where bundleByPath[bundle.path] == nil {
                bundleByPath[bundle.path] = bundle
            }
            for bundle in bundles where bundle.kind == .appExtension {
                guard let parentPath = bundle.parentPath, let parent = bundleByPath[parentPath],
                    [.app, .watchApp].contains(parent.kind)
                else {
                    append(.extensionHierarchy, severity: .warning, certainty: .staticObservation,
                        packages: [package], component: bundle.path,
                        source: "Archive-observed bundle paths and bounded manifest",
                        evidence: ["Extension parent: \(bundle.parentPath ?? "unresolved")"],
                        explanation: "The expected containing application bundle could not be established from inspected archive hierarchy.",
                        action: "Review the PlugIns layout and bundle metadata before signing or replacing this package.")
                    continue
                }
            }
            let missingIDs = bundles.filter { $0.bundleIdentifier?.isEmpty != false }
            if !missingIDs.isEmpty {
                append(.metadataUnavailable, severity: .unknown, certainty: .uncertain,
                    packages: [package], component: "Bundle identifiers",
                    source: "Bundle Info.plist metadata",
                    evidence: missingIDs.prefix(8).map { "\($0.kind.rawValue): \($0.path)" },
                    explanation: "One or more bundle identifiers were missing from inspected metadata.",
                    action: "Inspect affected Info.plist files and preserve the package until identity is understood.")
            }
            let dependencyGroups = Dictionary(grouping: dependencies, by: \.id)
            for (key, observations) in dependencyGroups.sorted(by: { $0.key < $1.key }) {
                let values = Set(observations.map { "\($0.resolution.rawValue)|\($0.resolvedPath ?? "")" })
                if values.count > 1 {
                    append(.dependencyDivergence, severity: .warning, certainty: .staticObservation,
                        packages: [package], component: key, source: "Static Mach-O dependency observations",
                        evidence: values.sorted(), explanation: "The same dependency observation key produced inconsistent static resolutions.",
                        action: "Review run paths and architecture slices; static results do not establish runtime loading.")
                }
            }
        }

        let packageGroups = Dictionary(grouping: selected.compactMap { package -> (String, PackageEvidence)? in
            guard let identifier = package.observedBundleIdentifier, !identifier.isEmpty else { return nil }
            return (identifier, package)
        }, by: { $0.0 })
        for (identifier, group) in packageGroups.sorted(by: { $0.key < $1.key }) {
            let variants = group.map(\.1).sorted { $0.stableID < $1.stableID }
            for leftIndex in variants.indices {
                for rightIndex in variants.indices where rightIndex > leftIndex {
                    let left = variants[leftIndex], right = variants[rightIndex]
                    if left.observedSHA256 != nil && left.observedSHA256 == right.observedSHA256 { continue }
                    let sameVersion = left.observedVersion != nil && left.observedVersion == right.observedVersion
                    append(.duplicateBundleIdentifier, severity: .informational,
                        certainty: .confirmed, packages: [left, right], component: identifier,
                        source: "Primary bundle identifiers in distinct inspected package files",
                        evidence: ["\(left.displayLabel) · version \(left.observedVersion ?? "unknown")",
                            "\(right.displayLabel) · version \(right.observedVersion ?? "unknown")"],
                        explanation: "Distinct selected or retained package files declare the same main bundle identifier. Multiple versions may be intentional; this alone is not an incompatibility.",
                        action: "Compare digests, versions, components, and provenance before choosing which artifact to keep.")
                    append(sameVersion ? .packageVariant : .versionDivergence,
                        severity: sameVersion ? .warning : .informational,
                        certainty: .staticObservation, packages: [left, right], component: identifier,
                        source: "Inspected primary bundle identifiers, versions, and package SHA-256 values",
                        evidence: ["\(left.displayLabel): version \(left.observedVersion ?? "unknown"), SHA-256 \(left.observedSHA256 ?? "unavailable")",
                            "\(right.displayLabel): version \(right.observedVersion ?? "unknown"), SHA-256 \(right.observedSHA256 ?? "unavailable")"],
                        explanation: sameVersion
                            ? "Distinct archive bytes claim the same main bundle identifier and version; this is a package variant, not proof of maliciousness or incompatibility."
                            : "Different versions share a main bundle identifier; version difference alone does not establish a conflict.",
                        action: "Compare components and provenance. Keep both packages until you explicitly choose a validated replacement.")
                }
            }
        }
        let packagesWithManifests = selected.filter { $0.manifest != nil }
        for index in packagesWithManifests.indices {
            for otherIndex in packagesWithManifests.indices where otherIndex > index {
                let left = packagesWithManifests[index]
                let right = packagesWithManifests[otherIndex]
                guard left.observedBundleIdentifier == right.observedBundleIdentifier,
                    left.observedSHA256 != right.observedSHA256,
                    let leftManifest = left.manifest, let rightManifest = right.manifest
                else { continue }
                let leftDependencies = Dictionary(grouping: leftManifest.dependencies, by: \.id)
                    .mapValues { Set($0.map { "\($0.resolution.rawValue)|\($0.resolvedPath ?? "")" }) }
                let rightDependencies = Dictionary(grouping: rightManifest.dependencies, by: \.id)
                    .mapValues { Set($0.map { "\($0.resolution.rawValue)|\($0.resolvedPath ?? "")" }) }
                let common = Set(leftDependencies.keys).intersection(rightDependencies.keys)
                for key in common.filter({ leftDependencies[$0] != rightDependencies[$0] }).sorted().prefix(32) {
                    append(.dependencyDivergence, severity: .informational,
                        certainty: .staticObservation, packages: [left, right], component: key,
                        source: "Static Mach-O dependency observations across package variants",
                        evidence: ["Left: \(leftDependencies[key]?.sorted().joined(separator: "; ") ?? "unknown")",
                            "Right: \(rightDependencies[key]?.sorted().joined(separator: "; ") ?? "unknown")"],
                        explanation: "Package variants report different resolution or target paths for the same static dependency observation key.",
                        action: "Review architecture and run-path context; this does not establish runtime dependency behavior.")
                }
            }
        }
        if findingsTruncated {
            findings.append(Finding(
                id: "conflict-analysis-findings-truncated", kind: .metadataUnavailable,
                severity: .unknown, certainty: .uncertain, packageIDs: [], packageLabels: [],
                component: "Conflict analysis bound", source: "PackageConflictAnalyzer output limit",
                evidence: ["Additional findings were omitted after 2,047 detailed records."],
                explanation: "Conflict analysis reached its finding-count bound; the omitted findings are unknown.",
                recommendedAction: "Narrow the package set or review packages in separate groups."))
        }
        return Array(findings.sorted {
            [$0.severity.rawValue, $0.kind.rawValue, $0.id]
                .lexicographicallyPrecedes([$1.severity.rawValue, $1.kind.rawValue, $1.id])
        }.prefix(2_048))
    }

    /// Static replacement review only. Candidate identity and a completed
    /// non-blocked integrity result are required before explicit confirmation.
    public static func assessReplacement(
        current: PackageEvidence?, candidate: PackageEvidence?,
        integrityStatus: IPAPackageIntegrityValidator.Status?,
        comparison: PackageComparison? = nil
    ) -> ReplacementAssessment {
        guard let current, let candidate, let report = candidate.report,
            current.report != nil, current.manifest != nil,
            current.verifiedFileSHA256 != nil, candidate.manifest != nil,
            candidate.verifiedFileSHA256 != nil
        else {
            return ReplacementAssessment(state: .unavailable, findings: analyze([current, candidate].compactMap { $0 }))
        }
        var findings = analyze([current, candidate])
        if findings.contains(where: {
            $0.severity == .critical && $0.packageIDs.contains(candidate.stableID)
                && ([.digestMismatch, .libraryRecordMismatch].contains($0.kind)
                    || ($0.kind == .duplicateBundleIdentifier && $0.packageIDs.count == 1))
        }) || findings.contains(where: {
            $0.kind == .libraryRecordMismatch && $0.severity == .critical
                && $0.packageIDs.contains(current.stableID)
        }) {
            return ReplacementAssessment(state: .blocked, findings: findings)
        }
        guard current.observedBundleIdentifier == report.bundleIdentifier else {
            let finding = Finding(
                id: "replacement-identity|\(current.stableID)|\(candidate.stableID)",
                kind: .replacementReview, severity: .critical, certainty: .confirmed,
                packageIDs: [current.stableID, candidate.stableID].sorted(),
                packageLabels: [current.displayLabel, candidate.displayLabel].sorted(),
                component: report.bundleIdentifier, source: "Inspected replacement package identity",
                evidence: ["Current: \(current.observedBundleIdentifier ?? "unknown")", "Candidate: \(report.bundleIdentifier)"],
                explanation: "The candidate's inspected primary bundle identifier does not match the retained Library package.",
                recommendedAction: "Cancel replacement and choose a package for the same app.")
            return ReplacementAssessment(state: .blocked, findings: (findings + [finding]).sorted { $0.id < $1.id })
        }
        guard integrityStatus == .valid || integrityStatus == .warnings else {
            let blocked = integrityStatus == .blocked
            let finding = Finding(
                id: "replacement-validation|\(candidate.stableID)",
                kind: .replacementReview, severity: blocked ? .critical : .unknown,
                certainty: blocked ? .confirmed : .uncertain,
                packageIDs: [candidate.stableID], packageLabels: [candidate.displayLabel],
                component: report.bundleIdentifier, source: "Production IPA package integrity validator",
                evidence: ["Validation status: \(integrityStatus?.rawValue ?? "unavailable")"],
                explanation: "Replacement cannot proceed without a completed non-blocked validation result.",
                recommendedAction: "Keep the current package and resolve validation failures before retrying.")
            return ReplacementAssessment(state: .blocked, findings: (findings + [finding]).sorted { $0.id < $1.id })
        }
        let metadataChanged = current.observedVersion != report.version
            || current.report?.architectures != report.architectures
            || current.report?.minimumOSVersion != report.minimumOSVersion
        let packageDiffers = comparison.map {
            !$0.packageBytesIdentical || !$0.metadataDifferences.isEmpty
                || !$0.componentDifferences.isEmpty || !$0.addedExecutablePaths.isEmpty
                || !$0.removedExecutablePaths.isEmpty || !$0.changedExecutablePaths.isEmpty
                || $0.graphAnalysisIncomplete || $0.provenanceConflict
        } ?? false
        if metadataChanged || packageDiffers {
            let comparisonEvidence = comparison.map { result in
                ["Complete package bytes identical: \(result.packageBytesIdentical)",
                    "Metadata fields changed: \(result.metadataDifferences.count)",
                    "Bundle/dependency components changed: \(result.componentDifferences.count)",
                    "Executable paths added/removed/changed: \(result.addedExecutablePaths.count)/\(result.removedExecutablePaths.count)/\(result.changedExecutablePaths.count)",
                    "Comparison incomplete: \(result.graphAnalysisIncomplete)"]
            } ?? []
            findings.append(Finding(
                id: "replacement-difference|\(current.stableID)|\(candidate.stableID)",
                kind: .replacementReview, severity: .warning, certainty: .staticObservation,
                packageIDs: [current.stableID, candidate.stableID].sorted(),
                packageLabels: [current.displayLabel, candidate.displayLabel].sorted(),
                component: report.bundleIdentifier,
                source: "Inspected metadata and bounded package comparison",
                evidence: ["Current: \(current.observedVersion ?? "unknown") / \(current.report?.architectures.joined(separator: ", ") ?? "unknown") / \(current.report?.minimumOSVersion ?? "unknown")",
                    "Candidate: \(report.version) / \(report.architectures.joined(separator: ", ")) / \(report.minimumOSVersion ?? "unknown")"] + comparisonEvidence,
                explanation: "The replacement changes package bytes, metadata, components, or comparison completeness. Static fields do not prove target-device installability or signing authorization.",
                recommendedAction: "Review before/after metadata, nested components, static dependencies, signing implications, and target requirements before confirming."))
            return ReplacementAssessment(state: .reviewRequired, findings: findings.sorted { $0.id < $1.id })
        }
        return ReplacementAssessment(state: .eligibleForExplicitConfirmation, findings: findings)
    }
}
