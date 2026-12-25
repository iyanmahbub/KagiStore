//
//  PackageOperations.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import CryptoKit
import Foundation

private func safePackageOperationText(_ value: String?, limit: Int) -> String? {
    guard let value else { return nil }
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

/// Bounded, read-only structure and dependency observations for an IPA/TIPA.
/// Findings are diagnostic; they never establish runtime compatibility or
/// authorize code signing.
public struct PackageManifest: Codable, Sendable, Equatable {
    public enum BundleKind: String, Codable, Sendable, Equatable {
        case app
        case watchApp
        case appExtension
        case framework
    }

    public enum ProfileState: String, Codable, Sendable, Equatable {
        case absent
        case parsed
        case malformed
        case duplicate
    }

    public struct Bundle: Codable, Sendable, Equatable, Identifiable {
        public let path: String
        public var id: String { path }
        public let parentPath: String?
        public let kind: BundleKind
        public let bundleIdentifier: String?
        public let displayName: String?
        public let version: String?
        public let build: String?
        public let minimumOS: String?
        public let executableReference: String?
        public let executablePath: String?
        public let executablePresent: Bool?
        public let architectures: [String]
        public let profileState: ProfileState
        public let profileUUID: String?
        public let profileSignatureVerified: Bool?
        public let entitlementKeys: [String]
    }

    public struct Finding: Codable, Sendable, Equatable, Identifiable {
        public enum Severity: String, Codable, Sendable, Equatable {
            case warning
            case unknown
        }

        public let id: String
        public let severity: Severity
        public let path: String?
        public let message: String
        public let recommendation: String
    }

    public struct RunPath: Codable, Sendable, Equatable, Identifiable {
        public let imagePath: String
        public let architecture: String
        public let path: String
        public var id: String { "\(imagePath)|\(architecture)|\(path)" }
    }

    public struct Dependency: Codable, Sendable, Equatable, Identifiable {
        public enum Resolution: String, Codable, Sendable, Equatable {
            case bundled
            case systemPathObserved
            case unresolved
            case ambiguous
            case architectureMismatch
            case unknown
        }

        public let sourceImagePath: String
        public let loadPath: String
        public let architecture: String?
        public let resolution: Resolution
        public let resolvedPath: String?
        public var id: String {
            "\(sourceImagePath)|\(architecture ?? "unknown")|\(loadPath)"
        }
    }

    public let packageSHA256: String
    public let bundles: [Bundle]
    public let runPaths: [RunPath]
    public let dependencies: [Dependency]
    public let findings: [Finding]
    public let nodeLimitReached: Bool
    public let dependencyLimitReached: Bool

    public var exportJSON: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(self), data.count <= 8 * 1_024 * 1_024,
            let json = String(data: data, encoding: .utf8)
        else { return "Package manifest could not be encoded within the export limit." }
        return json
    }
}

/// Compares stored evidence from two packages. Complete package digests are
/// authoritative for byte identity; executable-image observations are bounded
/// and explicitly described as inspected, not exhaustive runtime evidence.
public struct PackageComparison: Codable, Sendable, Equatable {
    public struct Difference: Codable, Sendable, Equatable, Identifiable {
        public let field: String
        public let left: String?
        public let right: String?
        public var id: String { field }

        public init(field: String, left: String?, right: String?) {
            self.field = safePackageOperationText(field, limit: 160) ?? "Metadata"
            self.left = safePackageOperationText(left, limit: 2_048)
            self.right = safePackageOperationText(right, limit: 2_048)
        }


    }

    public enum ExecutableComparison: String, Codable, Sendable, Equatable {
        case identicalPackageBytes
        case inspectedExecutableImagesDiffer
        case inspectedExecutableImagesMatchButPackageBytesDiffer
        case incomplete

        public var displayTitle: String {
            switch self {
            case .identicalPackageBytes: "Identical package bytes"
            case .inspectedExecutableImagesDiffer: "Inspected executable images differ"
            case .inspectedExecutableImagesMatchButPackageBytesDiffer:
                "Inspected executable images match; other package bytes differ"
            case .incomplete: "Executable-image comparison incomplete"
            }
        }
    }

    public let leftFileName: String
    public let rightFileName: String
    public let leftProvenance: String?
    public let rightProvenance: String?
    public let provenanceConflict: Bool
    public let metadataComparisonIncomplete: Bool
    public let leftSHA256: String
    public let rightSHA256: String
    public enum ComponentChange: String, Codable, Sendable, Equatable {
        case added
        case removed
        case changed
    }

    public struct ComponentDifference: Codable, Sendable, Equatable, Identifiable {
        public let category: String
        public let path: String
        public let change: ComponentChange
        public let leftSummary: String?
        public let rightSummary: String?
        public var id: String { "\(category)|\(path)" }

        public init(
            category: String, path: String, change: ComponentChange,
            leftSummary: String?, rightSummary: String?
        ) {
            self.category = safePackageOperationText(category, limit: 128) ?? "Component"
            self.path = safePackageOperationText(path, limit: 3_072) ?? "Path unavailable"
            self.change = change
            self.leftSummary = safePackageOperationText(leftSummary, limit: 2_048)
            self.rightSummary = safePackageOperationText(rightSummary, limit: 2_048)
        }
    }

    public struct IdentifierCollision: Codable, Sendable, Equatable, Identifiable {
        public let side: String
        public let bundleIdentifier: String
        public let bundlePaths: [String]
        public let omittedBundlePathCount: Int
        public var id: String { "\(side)|\(bundleIdentifier)" }

        public init(side: String, bundleIdentifier: String, bundlePaths: [String]) {
            self.side = safePackageOperationText(side, limit: 16) ?? "Package"
            self.bundleIdentifier = safePackageOperationText(bundleIdentifier, limit: 256)
                ?? "Identifier redacted"
            self.bundlePaths = Array(bundlePaths.prefix(32).compactMap {
                safePackageOperationText($0, limit: 512)
            })
            self.omittedBundlePathCount = max(0, bundlePaths.count - 32)
        }
    }

    public let metadataDifferences: [Difference]
    public let componentDifferences: [ComponentDifference]
    public let identifierCollisions: [IdentifierCollision]
    public let graphAnalysisIncomplete: Bool
    public let addedExecutablePaths: [String]
    public let removedExecutablePaths: [String]
    public let changedExecutablePaths: [String]
    public let executableComparison: ExecutableComparison

    public var packageBytesIdentical: Bool { leftSHA256 == rightSHA256 }

    public var exportJSON: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(self), data.count <= 2 * 1_024 * 1_024,
            let value = String(data: data, encoding: .utf8)
        else { return "Package comparison could not be encoded within the export limit." }
        return value
    }
}

/// A bounded, deterministic projection of a package manifest for interactive
/// graph presentation. Containment is derived from inspected archive bundle
/// paths; dependency links are static Mach-O load-path observations only.
public struct PackageGraph: Sendable, Equatable {
    public enum NodeKind: String, Sendable, Equatable {
        case app
        case watchApp
        case appExtension
        case framework
        case executable
        case dynamicLibrary
        case image
    }

    public enum Relationship: String, Sendable, Hashable {
        case archiveContainment
        case staticDependency
    }

    public struct Node: Sendable, Equatable, Identifiable {
        public let path: String
        public let title: String
        public let kind: NodeKind
        public let bundleIdentifier: String?
        public var id: String { path }
    }

    public struct Edge: Sendable, Hashable, Identifiable {
        public let sourcePath: String
        public let targetPath: String
        public let relationship: Relationship
        public let label: String
        public var id: String { "\(relationship.rawValue)|\(sourcePath)|\(targetPath)|\(label)" }
    }

    public let nodes: [Node]
    public let edges: [Edge]
    public let dependencyObservations: [PackageManifest.Dependency]
    public let analysisIncomplete: Bool

    public init(manifest: PackageManifest) {
        var nodeByPath: [String: Node] = [:]
        for bundle in manifest.bundles {
            let title = bundle.displayName.flatMap { $0.isEmpty ? nil : $0 }
                ?? URL(fileURLWithPath: bundle.path).lastPathComponent
            nodeByPath[bundle.path] = Node(
                path: bundle.path, title: title, kind: NodeKind(rawValue: bundle.kind.rawValue) ?? .app,
                bundleIdentifier: bundle.bundleIdentifier)
            if let executable = bundle.executablePath, bundle.executablePresent == true {
                nodeByPath[executable] = Node(
                    path: executable,
                    title: URL(fileURLWithPath: executable).lastPathComponent,
                    kind: .executable,
                    bundleIdentifier: bundle.bundleIdentifier)
            }
        }
        for dependency in manifest.dependencies {
            if nodeByPath[dependency.sourceImagePath] == nil {
                nodeByPath[dependency.sourceImagePath] = Node(
                    path: dependency.sourceImagePath,
                    title: URL(fileURLWithPath: dependency.sourceImagePath).lastPathComponent,
                    kind: dependency.sourceImagePath.lowercased().hasSuffix(".dylib")
                        ? .dynamicLibrary : .image,
                    bundleIdentifier: nil)
            }
            if let target = dependency.resolvedPath, nodeByPath[target] == nil {
                nodeByPath[target] = Node(
                    path: target,
                    title: URL(fileURLWithPath: target).lastPathComponent,
                    kind: target.lowercased().hasSuffix(".dylib") ? .dynamicLibrary : .image,
                    bundleIdentifier: nil)
            }
        }
        let nodes = nodeByPath.values.sorted { $0.path < $1.path }
        let byBundlePath = Dictionary(uniqueKeysWithValues: manifest.bundles.map { ($0.path, $0) })
        var edges: [Edge] = []
        for bundle in manifest.bundles {
            if let parent = bundle.parentPath, byBundlePath[parent] != nil {
                edges.append(Edge(
                    sourcePath: parent, targetPath: bundle.path,
                    relationship: .archiveContainment, label: "contained bundle"))
            }
            if let executable = bundle.executablePath, bundle.executablePresent == true,
                nodeByPath[executable] != nil
            {
                edges.append(Edge(
                    sourcePath: bundle.path, targetPath: executable,
                    relationship: .archiveContainment, label: "declared executable"))
            }
        }
        for dependency in manifest.dependencies {
            guard let target = dependency.resolvedPath,
                dependency.resolution == .bundled || dependency.resolution == .architectureMismatch
            else { continue }
            let label = "\(dependency.resolution.rawValue) · \(dependency.architecture ?? "architecture unknown") · \(dependency.loadPath)"
            edges.append(Edge(
                sourcePath: dependency.sourceImagePath, targetPath: target,
                relationship: .staticDependency, label: label))
        }
        let selectedNodes = Array(nodes.prefix(1_024))
        let selectedNodePaths = Set(selectedNodes.map(\.path))
        let selectedEdges = Set(edges).filter {
            selectedNodePaths.contains($0.sourcePath) && selectedNodePaths.contains($0.targetPath)
        }.sorted {
            let leftKey = [$0.relationship.rawValue, $0.sourcePath, $0.targetPath, $0.label]
            let rightKey = [$1.relationship.rawValue, $1.sourcePath, $1.targetPath, $1.label]
            return leftKey.lexicographicallyPrecedes(rightKey)
        }
        self.nodes = selectedNodes
        self.edges = Array(selectedEdges.prefix(2_560))
        self.dependencyObservations = manifest.dependencies.sorted {
            [ $0.sourceImagePath, $0.architecture ?? "", $0.loadPath, $0.resolution.rawValue ]
                .lexicographicallyPrecedes([
                    $1.sourceImagePath, $1.architecture ?? "", $1.loadPath, $1.resolution.rawValue,
                ])
        }
        self.analysisIncomplete = manifest.nodeLimitReached || manifest.dependencyLimitReached
            || nodes.count > 1_024 || edges.count > 2_560
            || !manifest.bundles.contains(where: { $0.kind == .app })
            || manifest.findings.contains {
                $0.id.hasPrefix("bundle-info-") || $0.id == "metadata-budget"
            }
    }
}

public enum PackageComparisonService {
    public enum ComparisonError: LocalizedError, Equatable {
        case invalidPackage
        case packageChangedSinceInspection
        case analysisBudgetExceeded

        public var errorDescription: String? {
            switch self {
            case .invalidPackage:
                "Comparison requires readable regular IPA/TIPA packages within the configured size limit."
            case .packageChangedSinceInspection:
                "A package changed after inspection. Reinspect both packages before comparing."
            case .analysisBudgetExceeded:
                "Comparison reached a safe analysis budget; omitted evidence remains unknown."
            }
        }
    }

    public struct Source: Sendable {
        public let report: IPAInspectionReport
        public let packageURL: URL
        public let provenance: String?
        public let sourceProvenance: LibraryEntry.SourceProvenance?
        public let manifest: PackageManifest?

        public init(
            report: IPAInspectionReport, packageURL: URL, provenance: String? = nil,
            sourceProvenance: LibraryEntry.SourceProvenance? = nil,
            manifest: PackageManifest? = nil
        ) {
            self.report = report
            self.packageURL = packageURL
            self.provenance = Self.safeProvenance(provenance)
            self.sourceProvenance = sourceProvenance
            self.manifest = manifest
        }

        private static func safeProvenance(_ value: String?) -> String? {
            guard let value else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.utf8.count <= 512,
                trimmed.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) })
            else { return nil }
            if var components = URLComponents(string: trimmed),
                components.scheme != nil, components.host != nil
            {
                components.user = nil
                components.password = nil
                components.query = nil
                components.fragment = nil
                return components.string
            }
            let lowercased = trimmed.lowercased()
            if ["token=", "access_token=", "password=", "authorization=", "api_key=", "api-key=", "secret=", "credential=", "signature="]
                .contains(where: { lowercased.contains($0) })
            {
                return "Origin metadata redacted"
            }
            return trimmed
        }
    }

    public static func compareInBackground(_ left: Source, _ right: Source) async throws -> PackageComparison {
        let task = Task.detached(priority: .utility) { try compare(left, right) }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    public static func compare(_ left: Source, _ right: Source) throws -> PackageComparison {
        if Task.isCancelled { throw CancellationError() }
        try assertUnchanged(left)
        try assertUnchanged(right)
        let leftHash = left.report.packageSHA256.lowercased()
        let rightHash = right.report.packageSHA256.lowercased()
        let provenanceConflict: Bool = {
            guard let l = left.sourceProvenance, let r = right.sourceProvenance else { return false }
            return l != r
        }()
        let leftManifest = try manifest(for: left)
        let rightManifest = try manifest(for: right)
        try assertUnchanged(left)
        try assertUnchanged(right)
        let componentResult: (items: [PackageComparison.ComponentDifference], truncated: Bool)
        let collisions: [PackageComparison.IdentifierCollision]
        let leftBundleIndexIncomplete = leftManifest.map { bundleIndexIncomplete($0) } ?? true
        let rightBundleIndexIncomplete = rightManifest.map { bundleIndexIncomplete($0) } ?? true
        if let leftManifest, let rightManifest,
            !leftBundleIndexIncomplete, !rightBundleIndexIncomplete
        {
            componentResult = componentDifferences(leftManifest, rightManifest)
            collisions = identifierCollisions(leftManifest, rightManifest)
        } else {
            componentResult = ([], false)
            collisions = []
        }
        let graphIncomplete = leftBundleIndexIncomplete || rightBundleIndexIncomplete
            || leftManifest?.nodeLimitReached == true || rightManifest?.nodeLimitReached == true
            || leftManifest?.dependencyLimitReached == true || rightManifest?.dependencyLimitReached == true
            || componentResult.truncated
        let metadata = metadataDifferences(left.report, right.report)
        let incompleteMetadata = metadataNeedsSummary(left.report) || metadataNeedsSummary(right.report)
            || graphIncomplete

        func result(
            _ executableComparison: PackageComparison.ExecutableComparison,
            added: [String] = [], removed: [String] = [], changed: [String] = []
        ) -> PackageComparison {
            PackageComparison(
                leftFileName: safeLabel(left.report.fileName),
                rightFileName: safeLabel(right.report.fileName),
                leftProvenance: left.provenance,
                rightProvenance: right.provenance,
                provenanceConflict: provenanceConflict,
                metadataComparisonIncomplete: incompleteMetadata,
                leftSHA256: leftHash,
                rightSHA256: rightHash,
                metadataDifferences: metadata,
                componentDifferences: Array(componentResult.items.prefix(2_048)),
                identifierCollisions: collisions,
                graphAnalysisIncomplete: graphIncomplete,
                addedExecutablePaths: boundedPaths(added),
                removedExecutablePaths: boundedPaths(removed),
                changedExecutablePaths: boundedPaths(changed),
                executableComparison: executableComparison)
        }

        if leftHash == rightHash {
            return result(.identicalPackageBytes)
        }
        guard let leftManifest, let rightManifest,
            let l = imageDigests(left, manifest: leftManifest),
            let r = imageDigests(right, manifest: rightManifest), !l.isEmpty || !r.isEmpty
        else {
            if Task.isCancelled { throw CancellationError() }
            try assertUnchanged(left)
            try assertUnchanged(right)
            return result(.incomplete)
        }
        let leftPaths = Set(l.keys)
        let rightPaths = Set(r.keys)
        let added = rightPaths.subtracting(leftPaths).sorted()
        let removed = leftPaths.subtracting(rightPaths).sorted()
        let changed = leftPaths.intersection(rightPaths).filter { l[$0] != r[$0] }.sorted()
        try assertUnchanged(left)
        try assertUnchanged(right)
        return result(
            added.isEmpty && removed.isEmpty && changed.isEmpty
                ? .inspectedExecutableImagesMatchButPackageBytesDiffer
                : .inspectedExecutableImagesDiffer,
            added: added, removed: removed, changed: changed)
    }

    private static func manifest(for source: Source) throws -> PackageManifest? {
        if let manifest = source.manifest,
            manifest.packageSHA256.lowercased() == source.report.packageSHA256.lowercased()
        { return manifest }
        do {
            return try PackageAnalysisService.manifest(for: source.packageURL, report: source.report)
        } catch {
            if Task.isCancelled { throw CancellationError() }
            return nil
        }
    }

    private static func bundleIndexIncomplete(_ manifest: PackageManifest) -> Bool {
        !manifest.bundles.contains(where: { $0.kind == .app })
            || manifest.nodeLimitReached
            || manifest.findings.contains {
                $0.id.hasPrefix("bundle-info-") || $0.id == "metadata-budget"
            }
    }

    private static func componentDifferences(
        _ left: PackageManifest, _ right: PackageManifest
    ) -> (items: [PackageComparison.ComponentDifference], truncated: Bool) {
        func bundleCategory(_ bundle: PackageManifest.Bundle) -> String {
            switch bundle.kind {
            case .app: "App bundle"
            case .watchApp: "Watch app"
            case .appExtension: "Extension"
            case .framework: "Framework"
            }
        }
        func summary(_ bundle: PackageManifest.Bundle) -> String {
            let identifier = bundle.bundleIdentifier ?? "identifier unavailable"
            let version = bundle.version ?? "version unknown"
            let build = bundle.build ?? "build unknown"
            let architecture = bundle.architectures.isEmpty ? "architectures unknown"
                : bundle.architectures.joined(separator: ", ")
            let entitlementKeys = bundle.entitlementKeys.sorted().joined(separator: ", ")
            return [bundleCategory(bundle), identifier, bundle.displayName ?? "name unavailable",
                "version \(version) (\(build))", "parent \(bundle.parentPath ?? "package root")",
                "minimum OS \(bundle.minimumOS ?? "unknown")", architecture,
                "executable \(bundle.executableReference ?? "unknown") @ \(bundle.executablePath ?? "unresolved") · \(bundle.executablePresent.map { $0 ? "present" : "missing" } ?? "not established")",
                "profile \(bundle.profileState.rawValue) · UUID \(bundle.profileUUID ?? "unknown")",
                "profile signature \(bundle.profileSignatureVerified.map { $0 ? "verified" : "not verified" } ?? "unknown")",
                "entitlement keys \(entitlementKeys.isEmpty ? "none observed" : entitlementKeys)"]
                .joined(separator: " · ")
        }
        var differences: [PackageComparison.ComponentDifference] = []
        let leftBundles = Dictionary(uniqueKeysWithValues: left.bundles.map { ($0.path, $0) })
        let rightBundles = Dictionary(uniqueKeysWithValues: right.bundles.map { ($0.path, $0) })
        for path in Set(leftBundles.keys).union(rightBundles.keys).sorted() {
            guard let lhs = leftBundles[path] else {
                if let rhs = rightBundles[path] {
                    differences.append(.init(category: bundleCategory(rhs), path: path,
                        change: .added, leftSummary: nil, rightSummary: summary(rhs)))
                }
                continue
            }
            guard let rhs = rightBundles[path] else {
                differences.append(.init(category: bundleCategory(lhs), path: path,
                    change: .removed, leftSummary: summary(lhs), rightSummary: nil))
                continue
            }
            if lhs != rhs {
                differences.append(.init(category: bundleCategory(rhs), path: path,
                    change: .changed, leftSummary: summary(lhs), rightSummary: summary(rhs)))
            }
        }
        func indexDependencies(_ values: [PackageManifest.Dependency]) -> [String: PackageManifest.Dependency] {
            Dictionary(grouping: values, by: \.id).compactMapValues { $0.first }
        }
        let leftDependencies = indexDependencies(left.dependencies)
        let rightDependencies = indexDependencies(right.dependencies)
        func dependencySummary(_ item: PackageManifest.Dependency) -> String {
            "\(item.resolution.rawValue)\(item.resolvedPath.map { " → \($0)" } ?? "")"
        }
        for id in Set(leftDependencies.keys).union(rightDependencies.keys).sorted() {
            guard let lhs = leftDependencies[id] else {
                if let rhs = rightDependencies[id] {
                    differences.append(.init(category: "Static dependency", path: id,
                        change: .added, leftSummary: nil, rightSummary: dependencySummary(rhs)))
                }
                continue
            }
            guard let rhs = rightDependencies[id] else {
                differences.append(.init(category: "Static dependency", path: id,
                    change: .removed, leftSummary: dependencySummary(lhs), rightSummary: nil))
                continue
            }
            if lhs != rhs {
                differences.append(.init(category: "Static dependency", path: id,
                    change: .changed, leftSummary: dependencySummary(lhs),
                    rightSummary: dependencySummary(rhs)))
            }
        }
        let leftRunPaths = Dictionary(grouping: left.runPaths, by: \.id).compactMapValues { $0.first }
        let rightRunPaths = Dictionary(grouping: right.runPaths, by: \.id).compactMapValues { $0.first }
        for id in Set(leftRunPaths.keys).union(rightRunPaths.keys).sorted() {
            guard let lhs = leftRunPaths[id] else {
                if let rhs = rightRunPaths[id] {
                    differences.append(.init(category: "Run path", path: id, change: .added,
                        leftSummary: nil, rightSummary: rhs.path))
                }
                continue
            }
            if rightRunPaths[id] == nil {
                differences.append(.init(category: "Run path", path: id, change: .removed,
                    leftSummary: lhs.path, rightSummary: nil))
            }
        }
        let ordered = differences.sorted {
            [$0.category, $0.path].lexicographicallyPrecedes([$1.category, $1.path])
        }
        return (Array(ordered.prefix(2_048)), ordered.count > 2_048)
    }

    private static func identifierCollisions(
        _ left: PackageManifest, _ right: PackageManifest
    ) -> [PackageComparison.IdentifierCollision] {
        func collisions(_ manifest: PackageManifest, side: String) -> [PackageComparison.IdentifierCollision] {
            let groups = Dictionary(grouping: manifest.bundles.compactMap { bundle -> (String, String)? in
                guard let identifier = bundle.bundleIdentifier else { return nil }
                return (identifier, bundle.path)
            }, by: { $0.0 })
            return groups.compactMap { identifier, items in
                let paths = Array(Set(items.map(\.1))).sorted()
                guard paths.count > 1 else { return nil }
                return PackageComparison.IdentifierCollision(
                    side: side, bundleIdentifier: identifier, bundlePaths: paths)
            }
        }
        return (collisions(left, side: "Left") + collisions(right, side: "Right"))
            .sorted {
                [$0.side, $0.bundleIdentifier].lexicographicallyPrecedes([$1.side, $1.bundleIdentifier])
            }
    }

    private static func safeLabel(_ value: String) -> String {
        safePackageOperationText(value, limit: 255) ?? "Package"
    }

    private static func boundedPaths(_ paths: [String]) -> [String] {
        paths.prefix(512).map { safePackageOperationText($0, limit: 512) ?? "Path redacted" }
    }

    private static func assertUnchanged(_ source: Source) throws {
        if Task.isCancelled { throw CancellationError() }
        guard source.packageURL.isFileURL,
            ["ipa", "tipa"].contains(source.packageURL.pathExtension.lowercased()),
            let values = try? source.packageURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
            values.isRegularFile == true, values.isSymbolicLink != true,
            let fileSize = values.fileSize, fileSize >= 0, Int64(fileSize) <= 8_589_934_592
        else { throw ComparisonError.invalidPackage }
        let digest = try InstallPipeline.artifactSHA256(at: source.packageURL).lowercased()
        guard digest == source.report.packageSHA256.lowercased() else {
            throw ComparisonError.packageChangedSinceInspection
        }
    }

    private static func imageDigests(
        _ source: Source,
        manifest: PackageManifest
    ) -> [String: String]? {
        guard source.report.codeSignatureImages.count <= 256,
            !manifest.nodeLimitReached, !manifest.dependencyLimitReached,
            let archive = try? FileBackedZipArchiveReader(contentsOf: source.packageURL)
        else { return nil }
        var paths = Set(manifest.bundles.compactMap(\.executablePath))
        paths.formUnion(source.report.dynamicLibraryInventory)
        paths.formUnion(source.report.codeSignatureImages.map(\.imagePath))
        guard !paths.isEmpty, paths.count <= 512 else { return nil }
        var result: [String: String] = [:]
        var total: Int64 = 0
        for path in paths.sorted() {
            if Task.isCancelled { return nil }
            guard path.utf8.count <= 4_096,
                let entry = archive.entries.first(where: { $0.name == path }),
                !entry.isDirectory, !entry.isSymbolicLink,
                entry.uncompressedSize <= 64 * 1_024 * 1_024,
                total <= 256 * 1_024 * 1_024 - entry.uncompressedSize,
                let bytes = try? archive.readEntry(
                    named: path, maximumBytes: 64 * 1_024 * 1_024,
                    cancellationCheck: { if Task.isCancelled { throw CancellationError() } })
            else { return nil }
            total += entry.uncompressedSize
            let hash = SHA256.hash(bytes).map { String(format: "%02x", $0) }.joined()
            result[path] = hash
        }
        return result
    }

    private static func metadataNeedsSummary(_ report: IPAInspectionReport) -> Bool {
        let strings = [report.displayName, report.bundleIdentifier, report.version, report.build,
            report.minimumOSVersion ?? "", report.embeddedProfile?.uuid ?? ""]
        if strings.contains(where: { $0.utf8.count > 2_048 }) { return true }
        let inventories = [report.architectures, report.embeddedEntitlementKeys,
            report.entitlementDifferenceKeys, report.unsupportedEntitlementKeys,
            report.frameworkInventory, report.dynamicLibraryInventory]
        if inventories.contains(where: { $0.count > 256 || $0.contains { $0.utf8.count > 512 } }) { return true }
        if report.codeSignatureImages.count > 64
            || report.codeSignatureImages.contains(where: { $0.imagePath.utf8.count > 512 })
            || report.extensionInventory.count > 256
        { return true }
        if let profile = report.embeddedProfile,
            profile.teamIdentifiers.count > 128 || profile.entitlementKeys.count > 128
                || profile.developerCertificateSHA256.count > 128
        { return true }
        return report.extensionInventory.contains {
            $0.bundleIdentifier.utf8.count > 128 || $0.name.utf8.count > 128
                || ($0.versionString?.utf8.count ?? 0) > 64
                || ($0.minimumOSVersion?.utf8.count ?? 0) > 64
                || ($0.architectures?.count ?? 0) > 16
        }
    }

    private static func metadataDifferences(
        _ left: IPAInspectionReport, _ right: IPAInspectionReport
    ) -> [PackageComparison.Difference] {
        func list(_ values: [String], items: Int = 128) -> String {
            let selected = values.sorted().prefix(items).map { String($0.prefix(256)) }
            let omitted = max(0, values.count - selected.count)
            return selected.joined(separator: ", ") + (omitted == 0 ? "" : " … \(omitted) omitted")
        }
        let leftExtensions = left.extensionInventory.prefix(128).map {
            "\($0.bundleIdentifier.prefix(128))|\($0.name.prefix(128))|\($0.versionString ?? "unknown")"
        }.sorted()
        let rightExtensions = right.extensionInventory.prefix(128).map {
            "\($0.bundleIdentifier.prefix(128))|\($0.name.prefix(128))|\($0.versionString ?? "unknown")"
        }.sorted()
        let fields: [(String, String?, String?)] = [
            ("Display name", left.displayName, right.displayName),
            ("Bundle identifier", left.bundleIdentifier, right.bundleIdentifier),
            ("Version", left.version, right.version),
            ("Build", left.build, right.build),
            ("Minimum OS", left.minimumOSVersion, right.minimumOSVersion),
            ("Architectures", list(left.architectures), list(right.architectures)),
            ("Embedded profile UUID", left.embeddedProfile?.uuid, right.embeddedProfile?.uuid),
            ("Profile application identifier", left.embeddedProfile?.applicationIdentifier, right.embeddedProfile?.applicationIdentifier),
            ("Profile signature authentication", left.embeddedProfile.map { String($0.signatureVerified) }, right.embeddedProfile.map { String($0.signatureVerified) }),
            ("Profile expiration", left.embeddedProfile.map { String($0.expirationDate.timeIntervalSince1970) }, right.embeddedProfile.map { String($0.expirationDate.timeIntervalSince1970) }),
            ("Profile team identifiers", left.embeddedProfile.map { list($0.teamIdentifiers) }, right.embeddedProfile.map { list($0.teamIdentifiers) }),
            ("Profile entitlement keys", left.embeddedProfile.map { list($0.entitlementKeys) }, right.embeddedProfile.map { list($0.entitlementKeys) }),
            ("Embedded entitlement keys", list(left.embeddedEntitlementKeys), list(right.embeddedEntitlementKeys)),
            ("Entitlement differences", list(left.entitlementDifferenceKeys), list(right.entitlementDifferenceKeys)),
            ("Nested app and extension identifiers", list(leftExtensions), list(rightExtensions)),
            ("Framework paths", list(left.frameworkInventory), list(right.frameworkInventory)),
            ("Dynamic library paths", list(left.dynamicLibraryInventory), list(right.dynamicLibraryInventory)),
        ]
        return fields.compactMap { name, l, r in
            guard l != r else { return nil }
            return PackageComparison.Difference(field: name, left: l, right: r)
        }
    }
}

/// Bounded static bundle/dependency analysis over the existing file-backed ZIP
/// reader and Mach-O parser. No package code is executed or extracted.
public enum PackageAnalysisService {
    public enum AnalysisError: Error, Equatable {
        case invalidPackage
        case tooManyArchiveEntries
        case analysisBudgetExceeded
        case packageChangedSinceInspection
    }

    private struct BundleMetadata {
        let values: [String: Any]
        let identifier: String?
        let executable: String?
    }

    private struct ImageSlice {
        let architecture: String
        let loads: [String]
        let runPaths: [String]
    }

    private struct Image {
        let path: String
        let slices: [ImageSlice]
        let limited: Bool
    }

    public static func manifest(for url: URL, report: IPAInspectionReport? = nil) throws -> PackageManifest {
        guard url.isFileURL, ["ipa", "tipa"].contains(url.pathExtension.lowercased()),
            let fileValues = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
            fileValues.isRegularFile == true, fileValues.isSymbolicLink != true
        else { throw AnalysisError.invalidPackage }
        guard let packageSize = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
            packageSize >= 0, Int64(packageSize) <= 8_589_934_592
        else { throw AnalysisError.invalidPackage }
        let initialDigest = try InstallPipeline.artifactSHA256(at: url)
        if Task.isCancelled { throw CancellationError() }
        if let report, report.packageSHA256.lowercased() != initialDigest.lowercased() {
            throw AnalysisError.packageChangedSinceInspection
        }
        let archive = try FileBackedZipArchiveReader(contentsOf: url)
        guard archive.entries.count <= 100_000 else { throw AnalysisError.tooManyArchiveEntries }
        let names = archive.entries.map(\.name)
        let counts = Dictionary(grouping: names, by: { $0 }).mapValues(\.count)
        var metadataBytesRead: Int64 = 0
        var metadataBudgetReached = false
        func readMetadata(_ path: String, maximumBytes: Int64) throws -> Data {
            guard counts[path] == 1,
                let entry = archive.entries.first(where: { $0.name == path }),
                !entry.isDirectory, !entry.isSymbolicLink,
                entry.uncompressedSize <= maximumBytes
            else { throw AnalysisError.invalidPackage }
            guard metadataBytesRead <= 128 * 1_024 * 1_024 - entry.uncompressedSize else {
                metadataBudgetReached = true
                throw AnalysisError.analysisBudgetExceeded
            }
            let data = try archive.readEntry(
                named: path, maximumBytes: maximumBytes,
                cancellationCheck: { if Task.isCancelled { throw CancellationError() } })
            metadataBytesRead += entry.uncompressedSize
            return data
        }
        var findings: [PackageManifest.Finding] = []
        func finding(_ id: String, _ text: String, path: String? = nil,
            severity: PackageManifest.Finding.Severity = .warning, recommendation: String)
        {
            guard findings.count < 1_024 else { return }
            findings.append(.init(
                id: safePackageOperationText(id, limit: 256) ?? "finding",
                severity: severity,
                path: safePackageOperationText(path, limit: 512),
                message: safePackageOperationText(text, limit: 512) ?? "Package finding",
                recommendation: safePackageOperationText(recommendation, limit: 512) ?? "Review the package with strict validation."))
        }
        let oversizePaths = names.filter { $0.utf8.count > 4_096 }.count
        if oversizePaths > 0 {
            finding("path-length-limit", "Some archive paths exceed the 4 KiB analysis bound.",
                severity: .unknown, recommendation: "Shorten member paths and inspect again.")
        }
        var bundleDirectories = Set<String>()
        for name in names where name.utf8.count <= 4_096 {
            if Task.isCancelled { throw CancellationError() }
            var parts: [String] = []
            for component in name.split(separator: "/").map(String.init) {
                parts.append(component)
                if [".app", ".appex", ".framework"].contains(where: { component.hasSuffix($0) }) {
                    let path = parts.joined(separator: "/") + "/"
                    if ArchivePathGuard.isSafe(path) { bundleDirectories.insert(path) }
                }
            }
        }
        let sortedDirectories = bundleDirectories.sorted()
        let boundedDirectories = Array(sortedDirectories.prefix(512))
        let nodeLimitReached = sortedDirectories.count > boundedDirectories.count
        if nodeLimitReached {
            finding("bundle-node-limit", "Bundle graph was capped at 512 nodes.", severity: .unknown,
                recommendation: "Inspect smaller package sections; omitted bundle nodes remain unknown.")
        }
        var metadata: [String: BundleMetadata] = [:]
        for directory in boundedDirectories {
            if Task.isCancelled { throw CancellationError() }
            let infoPath = directory + "Info.plist"
            guard counts[infoPath] == 1,
                let data = try? readMetadata(infoPath, maximumBytes: 8 * 1_024 * 1_024),
                let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
                let values = object as? [String: Any]
            else {
                finding("bundle-info-\(directory)", counts[infoPath, default: 0] > 1
                    ? "Bundle Info.plist path is duplicated." : "Bundle Info.plist is missing or malformed.",
                    path: infoPath, recommendation: "Repair bundle metadata and run package validation.")
                continue
            }
            let identifier = values["CFBundleIdentifier"] as? String
            if identifier == nil || !(identifier.map(BundleIdentifierPolicy.isValid) ?? false) {
                finding("bundle-id-\(directory)", "Bundle identifier is missing or malformed.",
                    path: infoPath, recommendation: "Use a valid, unique bundle identifier.")
            }
            let executable = values["CFBundleExecutable"] as? String
            metadata[directory] = BundleMetadata(values: values, identifier: identifier, executable: executable)
        }

        let allPaths = Set(counts.keys)
        var bundleModels: [PackageManifest.Bundle] = []
        var executablePaths = Set<String>()
        var bundleExecutableDirectories: [String: String] = [:]
        let nestedInfo = report?.extensionInventory ?? []
        for directory in boundedDirectories {
            if Task.isCancelled { throw CancellationError() }
            guard let item = metadata[directory] else { continue }
            let lower = directory.lowercased()
            let kind: PackageManifest.BundleKind = lower.hasSuffix(".framework/") ? .framework
                : (lower.hasSuffix(".appex/") ? .appExtension
                    : ((item.values["WKWatchKitApp"] as? Bool == true || lower.contains("/watch/")
                        || lower.hasPrefix("watch/") || lower.contains("watchkitapp")) ? .watchApp : .app))
            let parent = boundedDirectories.filter { $0 != directory && directory.hasPrefix($0) }
                .max(by: { $0.count < $1.count })
            let rawExecutable = item.executable
            let safeExecutable: String? = {
                guard let rawExecutable, !rawExecutable.isEmpty,
                    !rawExecutable.contains("/"), rawExecutable != ".", rawExecutable != "..",
                    ArchivePathGuard.isSafe(rawExecutable)
                else { return nil }
                return directory + rawExecutable
            }()
            let executablePresent: Bool? = safeExecutable.map { path in
                guard counts[path] == 1, let entry = archive.entries.first(where: { $0.name == path })
                else { return false }
                return !entry.isDirectory && !entry.isSymbolicLink
            }
            if let safeExecutable, executablePresent == true {
                executablePaths.insert(safeExecutable)
                if kind != .framework {
                    bundleExecutableDirectories[String(directory.dropLast())] =
                        (safeExecutable as NSString).deletingLastPathComponent
                }
            }
            if let safeExecutable, executablePresent != true {
                finding("missing-executable-\(directory)", "Declared executable is missing, duplicated, or not a regular archive member.",
                    path: safeExecutable, recommendation: "Restore one regular executable at the declared path.")
            }
            let profilePath = directory + "embedded.mobileprovision"
            let profileCount = counts[profilePath, default: 0]
            var profileState: PackageManifest.ProfileState = .absent
            var profileUUID: String?
            var profileVerified: Bool?
            var profileKeys: [String] = []
            if profileCount > 1 {
                profileState = .duplicate
                finding("duplicate-profile-\(directory)", "Embedded profile path is duplicated.",
                    path: profilePath, recommendation: "Keep one profile and use strict signing authorization.")
            } else if profileCount == 1 {
                if let bytes = try? readMetadata(
                    profilePath, maximumBytes: Int64(ProvisioningProfile.maximumImportSize)),
                    let profile = try? ProvisioningProfile.parse(bytes)
                {
                    profileState = .parsed
                    profileUUID = String(profile.uuid.prefix(128))
                    profileVerified = profile.signatureVerified
                    profileKeys = profile.entitlements.keys.sorted().prefix(128).map { String($0.prefix(256)) }
                } else {
                    profileState = .malformed
                    finding("malformed-profile-\(directory)", "Embedded provisioning profile could not be parsed.",
                        path: profilePath, recommendation: "Use the strict signing verifier; parsed profile data is not signing authorization.")
                }
            }
            let nested = nestedInfo.first { $0.bundleIdentifier == item.identifier }
            var architectures = Set<String>()
            if item.identifier == report?.bundleIdentifier { architectures.formUnion(report?.architectures ?? []) }
            architectures.formUnion(nested?.architectures ?? [])
            if architectures.isEmpty, let path = safeExecutable, executablePresent == true,
                let bytes = try? readMetadata(path, maximumBytes: 64 * 1_024 * 1_024)
            {
                architectures.formUnion(Self.parseImageSlices(bytes)?.map(\.architecture) ?? [])
            }
            let parentPath = parent.map { String($0.dropLast()) }
            var entitlementKeys = Set(profileKeys)
            if item.identifier == report?.bundleIdentifier {
                entitlementKeys.formUnion(report?.embeddedEntitlementKeys ?? [])
            }
            if let safeExecutable {
                entitlementKeys.formUnion(report?.codeSignatureImages
                    .filter { $0.imagePath == safeExecutable }
                    .flatMap(\.embeddedEntitlementKeys) ?? [])
            }
            bundleModels.append(.init(
                path: bounded(String(directory.dropLast()), 512) ?? "Bundle path redacted",
                parentPath: bounded(parentPath, 512), kind: kind,
                bundleIdentifier: item.identifier,
                displayName: bounded(item.values["CFBundleDisplayName"] as? String ?? item.values["CFBundleName"] as? String, 256),
                version: bounded(item.values["CFBundleShortVersionString"] as? String, 128),
                build: bounded(item.values["CFBundleVersion"] as? String, 128),
                minimumOS: bounded(item.values["MinimumOSVersion"] as? String, 128),
                executableReference: bounded(rawExecutable, 256),
                executablePath: bounded(safeExecutable, 512), executablePresent: executablePresent,
                architectures: architectures.sorted(), profileState: profileState,
                profileUUID: profileUUID, profileSignatureVerified: profileVerified,
                entitlementKeys: entitlementKeys.sorted().prefix(128).map { String($0.prefix(256)) }))
        }
        if metadataBudgetReached {
            finding("metadata-budget", "Package metadata reads reached the 128 MiB aggregate bound.",
                severity: .unknown, recommendation: "Omitted plist/profile evidence remains unknown; inspect a smaller package.")
        }
        let grouped = Dictionary(grouping: bundleModels.compactMap { bundle -> (String, String)? in
            guard let identifier = bundle.bundleIdentifier else { return nil }
            return (identifier, bundle.path)
        }, by: { $0.0 })
        for (identifier, occurrences) in grouped where occurrences.count > 1 {
            finding("duplicate-bundle-id-\(identifier)", "Multiple nested bundles declare the same identifier.",
                path: occurrences.map(\.1).joined(separator: ", "),
                recommendation: "Resolve bundle identifier conflicts before signing or distribution.")
        }
        var imagePaths = executablePaths
        imagePaths.formUnion(names.filter {
            $0.lowercased().hasSuffix(".dylib") && ArchivePathGuard.isSafe($0) && counts[$0] == 1
        })
        let tooManyImages = imagePaths.count > 512
        var images: [Image] = []
        var aggregateBytes: Int64 = 0
        var totalLoadCommands = 0
        var totalRunPathCommands = 0
        for path in imagePaths.sorted().prefix(512) {
            if Task.isCancelled { throw CancellationError() }
            guard path.utf8.count <= 4_096, counts[path] == 1,
                let entry = archive.entries.first(where: { $0.name == path }),
                !entry.isDirectory, !entry.isSymbolicLink,
                entry.uncompressedSize <= 64 * 1_024 * 1_024,
                aggregateBytes <= 256 * 1_024 * 1_024 - entry.uncompressedSize
            else {
                images.append(Image(path: String(path.prefix(4_096)), slices: [], limited: true))
                continue
            }
            let data: Data
            do {
                data = try archive.readEntry(
                    named: path, maximumBytes: 64 * 1_024 * 1_024,
                    cancellationCheck: { if Task.isCancelled { throw CancellationError() } })
            } catch {
                if Task.isCancelled { throw CancellationError() }
                images.append(Image(path: path, slices: [], limited: true))
                continue
            }
            aggregateBytes += entry.uncompressedSize
            guard let slices = Self.parseImageSlices(data) else {
                images.append(Image(path: path, slices: [], limited: true))
                continue
            }
            var pathLimited = false
            var boundedSlices: [ImageSlice] = []
            for slice in slices.prefix(32) {
                let safeLoads = slice.loads.filter { $0.utf8.count <= 2_048 }
                let safeRunPaths = slice.runPaths.filter { $0.utf8.count <= 2_048 }
                let availableLoads = max(0, 2_048 - totalLoadCommands)
                let availableRunPaths = max(0, 2_048 - totalRunPathCommands)
                let loads = Array(safeLoads.prefix(min(128, availableLoads)))
                let runPaths = Array(safeRunPaths.prefix(min(64, availableRunPaths)))
                if loads.count != slice.loads.count || runPaths.count != slice.runPaths.count {
                    pathLimited = true
                }
                totalLoadCommands += loads.count
                totalRunPathCommands += runPaths.count
                boundedSlices.append(ImageSlice(
                    architecture: slice.architecture, loads: loads, runPaths: runPaths))
            }
            if slices.count > 32 { pathLimited = true }
            images.append(Image(path: path, slices: boundedSlices, limited: pathLimited))
        }
        let imageByPath = Dictionary(uniqueKeysWithValues: images.map { ($0.path, $0) })
        let allRunPaths = images.flatMap { image in
            image.slices.flatMap { slice in slice.runPaths.map {
                PackageManifest.RunPath(
                    imagePath: bounded(image.path, 512) ?? "Image path redacted",
                    architecture: bounded(slice.architecture, 64) ?? "unknown",
                    path: bounded($0, 2_048) ?? "Run path redacted")
            } }
        }
        var dependencyEdges: [PackageManifest.Dependency] = []
        for image in images {
            if Task.isCancelled { throw CancellationError() }
            for slice in image.slices {
                for load in slice.loads {
                    let resolution = resolve(
                        load, from: image.path, sourceArchitecture: slice.architecture,
                        runPaths: slice.runPaths, paths: allPaths, architectures: imageByPath,
                        bundleExecutableDirectories: bundleExecutableDirectories)
                    dependencyEdges.append(.init(
                        sourceImagePath: bounded(image.path, 512) ?? "Image path redacted",
                        loadPath: bounded(load, 2_048) ?? "Load path redacted",
                        architecture: bounded(slice.architecture, 64),
                        resolution: resolution.state,
                        resolvedPath: bounded(resolution.path, 512)))
                    if dependencyEdges.count >= 2_048 { break }
                }
                if dependencyEdges.count >= 2_048 { break }
            }
            if dependencyEdges.count >= 2_048 { break }
        }
        let dependencyLimitReached = tooManyImages || images.contains(where: \.limited)
            || dependencyEdges.count >= 2_048 || allRunPaths.count > 2_048
        if dependencyLimitReached {
            finding("dependency-limit", "Static dependency inspection reached a node or edge bound.",
                severity: .unknown, recommendation: "Omitted graph content remains unknown; inspect a smaller package.")
        }
        if Task.isCancelled { throw CancellationError() }
        guard try InstallPipeline.artifactSHA256(at: url).lowercased() == initialDigest.lowercased() else {
            throw AnalysisError.packageChangedSinceInspection
        }
        return PackageManifest(
            packageSHA256: initialDigest, bundles: Array(bundleModels.prefix(512)),
            runPaths: Array(allRunPaths.prefix(2_048)), dependencies: dependencyEdges,
            findings: findings, nodeLimitReached: nodeLimitReached || metadataBudgetReached,
            dependencyLimitReached: dependencyLimitReached)
    }

    public static func manifestInBackground(
        for url: URL, report: IPAInspectionReport? = nil
    ) async throws -> PackageManifest {
        let task = Task.detached(priority: .utility) { try manifest(for: url, report: report) }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private static func parseImageSlices(_ data: Data) -> [ImageSlice]? {
        if MachOFatImage.isFatContainer(data) {
            guard let container = try? MachOFatImage.inspectionContainer(data, maximumSliceCount: 32),
                !container.slices.isEmpty
            else { return nil }
            var result: [ImageSlice] = []
            for slice in container.slices {
                let sliceData = data.subdata(in: slice.range)
                guard let image = try? MachOImage(data: sliceData) else { return nil }
                result.append(ImageSlice(
                    architecture: image.architectureName,
                    loads: image.dylibDependencies,
                    runPaths: image.runPaths))
            }
            return result
        }
        guard let image = try? MachOImage(data: data) else { return nil }
        return [ImageSlice(
            architecture: image.architectureName,
            loads: image.dylibDependencies,
            runPaths: image.runPaths)]
    }

    private static func bounded(_ value: String?, _ limit: Int) -> String? {
        guard let value else { return nil }
        let wasLimited = value.utf8.count > limit
        let clipped = safePackageOperationText(value, limit: limit) ?? ""
        return wasLimited ? clipped + "…" : clipped
    }

    private static func normalize(_ path: String) -> String {
        var stack: [Substring] = []
        for component in path.split(separator: "/") {
            if component == "." { continue }
            if component == ".." {
                if !stack.isEmpty { stack.removeLast() }
            } else { stack.append(component) }
        }
        return stack.map(String.init).joined(separator: "/")
    }

    private static func resolve(
        _ load: String, from image: String, sourceArchitecture: String,
        runPaths: [String], paths: Set<String>, architectures: [String: Image],
        bundleExecutableDirectories: [String: String]
    ) -> (state: PackageManifest.Dependency.Resolution, path: String?) {
        if load.hasPrefix("/System/") || load.hasPrefix("/usr/lib/") {
            return (.systemPathObserved, nil)
        }
        let imageDirectory = (image as NSString).deletingLastPathComponent
        let executableDirectory = bundleExecutableDirectories
            .filter { image == $0.key || image.hasPrefix($0.key + "/") }
            .max(by: { $0.key.count < $1.key.count })?.value ?? imageDirectory
        var candidates: [String] = []
        if load.hasPrefix("@loader_path/") {
            candidates = [normalize(imageDirectory + "/" + String(load.dropFirst("@loader_path/".count)))]
        } else if load.hasPrefix("@executable_path/") {
            candidates = [normalize(executableDirectory + "/" + String(load.dropFirst("@executable_path/".count)))]
        } else if load.hasPrefix("@rpath/") {
            let suffix = String(load.dropFirst("@rpath/".count))
            candidates = runPaths.map { runPath in
                let expanded: String
                if runPath.hasPrefix("@loader_path/") {
                    expanded = imageDirectory + "/" + String(runPath.dropFirst("@loader_path/".count))
                } else if runPath.hasPrefix("@executable_path/") {
                    expanded = executableDirectory + "/" + String(runPath.dropFirst("@executable_path/".count))
                } else { expanded = runPath }
                return normalize(expanded + "/" + suffix)
            }
        } else if !load.hasPrefix("/") {
            candidates = [normalize(imageDirectory + "/" + load)]
        }
        let matches = Set(candidates.filter { paths.contains($0) })
        if matches.count > 1 { return (.ambiguous, nil) }
        if let match = matches.first {
            guard let target = architectures[match] else { return (.bundled, match) }
            let archs = Set(target.slices.map(\.architecture))
            if !archs.isEmpty, !archs.contains(sourceArchitecture) {
                return (.architectureMismatch, match)
            }
            return (.bundled, match)
        }
        if load.hasPrefix("/") { return (.unresolved, nil) }
        return candidates.isEmpty ? (.unknown, nil) : (.unresolved, nil)
    }
}

/// Sequential package validator with item-level results and cancellation.
/// A failed item does not prevent later selected packages from being checked.
public enum PackageBatchValidationService {
    public struct Item: Sendable, Identifiable {
        public let id: String
        public let url: URL
        public init(id: String, url: URL) { self.id = id; self.url = url }
    }

    public struct ItemResult: Sendable, Equatable, Identifiable {
        public enum Outcome: String, Sendable, Equatable {
            case succeeded
            case failed
            case skipped
        }

        public let id: String
        public let status: IPAPackageIntegrityValidator.Status
        public let findingCount: Int
        public let diagnostics: [String]
        public let packageSHA256: String?
        public let outcome: Outcome

        public init(
            id: String, status: IPAPackageIntegrityValidator.Status,
            diagnostics: [String], packageSHA256: String? = nil
        ) {
            self.id = safePackageOperationText(id, limit: 256) ?? "Package"
            self.status = status
            self.findingCount = diagnostics.count
            self.diagnostics = Array(diagnostics.prefix(64).map { String($0.prefix(512)) })
            if let packageSHA256, packageSHA256.count == 64,
                packageSHA256.unicodeScalars.allSatisfy({
                    CharacterSet(charactersIn: "0123456789abcdefABCDEF").contains($0)
                })
            {
                self.packageSHA256 = packageSHA256.lowercased()
            } else {
                self.packageSHA256 = nil
            }
            self.outcome = status == .valid || status == .warnings ? .succeeded : .failed
        }

        public static func skipped(_ id: String, reason: String) -> ItemResult {
            ItemResult(id: id, status: .unavailable, findingCount: 1,
                diagnostics: [String(reason.prefix(512))], outcome: .skipped)
        }

        private init(
            id: String, status: IPAPackageIntegrityValidator.Status,
            findingCount: Int, diagnostics: [String], packageSHA256: String? = nil,
            outcome: Outcome
        ) {
            self.id = safePackageOperationText(id, limit: 256) ?? "Package"
            self.status = status
            self.findingCount = findingCount
            self.diagnostics = diagnostics
            self.packageSHA256 = packageSHA256
            self.outcome = outcome
        }
    }

    public struct Result: Sendable, Equatable {
        public let items: [ItemResult]
        public let cancelled: Bool
        public let remainingItemCount: Int
        public let remainingItemIDs: [String]

        public var succeeded: [ItemResult] { items.filter { $0.outcome == .succeeded } }
        public var failed: [ItemResult] { items.filter { $0.outcome == .failed } }
        public var skipped: [ItemResult] { items.filter { $0.outcome == .skipped } }
    }

    public static func validate(
        _ items: [Item],
        using validateItem: @escaping @Sendable (URL) async -> IPAPackageIntegrityValidator.Result,
        onItemResult: @escaping @MainActor @Sendable (ItemResult, Int, Int) -> Void = { _, _, _ in }
    ) async -> Result {
        let boundedItems = Array(items.prefix(64))
        var completed: [ItemResult] = []
        var seenURLs = Set<URL>()
        for (index, item) in boundedItems.enumerated() {
            guard !Task.isCancelled else {
                let remainingCount = items.count - completed.count
                var remainingIDs = boundedItems[index...].prefix(64).map { safePackageOperationText($0.id, limit: 256) ?? "Package" }
                if remainingIDs.count < 64 {
                    remainingIDs += items.dropFirst(boundedItems.count)
                        .prefix(64 - remainingIDs.count).map { safePackageOperationText($0.id, limit: 256) ?? "Package" }
                }
                return Result(items: completed, cancelled: true,
                    remainingItemCount: remainingCount, remainingItemIDs: remainingIDs)
            }
            guard seenURLs.insert(item.url.standardizedFileURL).inserted else {
                let skipped = ItemResult.skipped(item.id, reason: "This exact package URL was already included in the batch.")
                completed.append(skipped)
                await onItemResult(skipped, index + 1, boundedItems.count)
                continue
            }
            guard item.url.isFileURL,
                ["ipa", "tipa"].contains(item.url.pathExtension.lowercased()),
                let values = try? item.url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                values.isRegularFile == true, values.isSymbolicLink != true
            else {
                let skipped = ItemResult.skipped(item.id, reason: "The selected item is not a regular IPA/TIPA package.")
                completed.append(skipped)
                await onItemResult(skipped, index + 1, boundedItems.count)
                continue
            }
            let outcome = await validateItem(item.url)
            if Task.isCancelled {
                let remainingCount = items.count - completed.count
                var remainingIDs = boundedItems[index...].prefix(64).map { safePackageOperationText($0.id, limit: 256) ?? "Package" }
                if remainingIDs.count < 64 {
                    remainingIDs += items.dropFirst(boundedItems.count)
                        .prefix(64 - remainingIDs.count).map { safePackageOperationText($0.id, limit: 256) ?? "Package" }
                }
                return Result(items: completed, cancelled: true,
                    remainingItemCount: remainingCount, remainingItemIDs: remainingIDs)
            }
            let result = ItemResult(
                id: item.id, status: outcome.status,
                diagnostics: outcome.findings.map { "\($0.severity.rawValue): \($0.message) · \($0.remediation)" },
                packageSHA256: outcome.inspection?.packageSHA256)
            completed.append(result)
            await onItemResult(result, index + 1, boundedItems.count)
        }
        let omittedCount = max(0, items.count - boundedItems.count)
        if omittedCount > 0 {
            completed.append(ItemResult.skipped(
                "batch-limit", reason: "\(omittedCount) package(s) were not processed; the per-run limit is 64."))
        }
        return Result(items: completed, cancelled: false,
            remainingItemCount: 0, remainingItemIDs: [])
    }

    public static func validate(
        _ items: [Item],
        onItemResult: @escaping @MainActor @Sendable (ItemResult, Int, Int) -> Void = { _, _, _ in }
    ) async -> Result {
        await validate(items, using: { url in
            await IPAPackageIntegrityValidator().validateInBackground(url)
        }, onItemResult: onItemResult)
    }
}

/// A categorized, evidence-based package health assessment. `verified` is
/// limited to the specific static check described; no runtime or install
/// compatibility is asserted.
public struct PackageHealthReport: Codable, Sendable, Equatable {
    public enum Category: String, Codable, Sendable, CaseIterable {
        case archiveIntegrity
        case bundleStructure
        case executableReferences
        case architectureObservation
        case signingEvidence
        case profileAuthentication
        case entitlementReview
        case staticDependencies
    }

    public enum State: String, Codable, Sendable {
        case verified
        case warning
        case blocked
        case unknown
    }

    public struct Check: Codable, Sendable, Equatable, Identifiable {
        public let category: Category
        public let state: State
        public let summary: String
        public let evidence: [String]
        public let recommendation: String
        public var id: String { category.rawValue }
    }

    public let checks: [Check]
    public let runtimeCompatibilityClaimed: Bool

    public var exportJSON: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(self), data.count <= 2 * 1_024 * 1_024,
            let value = String(data: data, encoding: .utf8)
        else { return "Package health report could not be encoded within the export limit." }
        return value
    }

    public static func assess(
        report: IPAInspectionReport,
        manifest: PackageManifest,
        integrityStatus: IPAPackageIntegrityValidator.Status? = nil
    ) -> PackageHealthReport {
        func make(_ category: Category, _ state: State, _ summary: String,
            evidence: [String] = [], recommendation: String) -> Check
        {
            Check(category: category, state: state,
                summary: safePackageOperationText(summary, limit: 512) ?? "Health result unavailable.",
                evidence: Array(evidence.prefix(48).map {
                    safePackageOperationText($0, limit: 512) ?? "Evidence redacted."
                }),
                recommendation: safePackageOperationText(recommendation, limit: 512)
                    ?? "Review using strict validation.")
        }
        let archive: Check
        switch integrityStatus {
        case .some(.valid):
            archive = make(.archiveIntegrity, .verified,
                "Full archive validation completed without warnings.",
                evidence: ["The production integrity validator returned valid."],
                recommendation: "Review signing and target-device requirements separately.")
        case .some(.warnings):
            archive = make(.archiveIntegrity, .warning,
                "Archive validation completed with warnings.",
                evidence: ["The production integrity validator returned warnings."],
                recommendation: "Review findings; the report does not authorize signing.")
        case .some(.blocked):
            archive = make(.archiveIntegrity, .blocked,
                "Archive validation reported a blocker.",
                evidence: ["The production integrity validator returned blocked."],
                recommendation: "Repair or reacquire the archive and validate again.")
        case .some(.unavailable), .none:
            archive = make(.archiveIntegrity, .unknown,
                "A completed full-member integrity result was not supplied.",
                recommendation: "Run production package validation before relying on archive integrity.")
        }
        let structural = !report.structuralFindings.isEmpty || !report.duplicateArchivePaths.isEmpty
            || !report.unsafeArchivePaths.isEmpty
        let graphConflicts = manifest.findings.contains {
            $0.id.hasPrefix("duplicate-bundle-id-")
                || $0.id.hasPrefix("bundle-id-")
                || $0.id.hasPrefix("bundle-info-")
        }
        let structureState: State = structural ? .blocked
            : (manifest.nodeLimitReached ? .unknown : (graphConflicts ? .warning : .verified))
        let execFindings = manifest.findings.filter { $0.id.hasPrefix("missing-executable-") }
        let executableState: State = !execFindings.isEmpty ? .blocked
            : (manifest.bundles.contains(where: { $0.executablePresent == true }) ? .verified : .unknown)
        let architectures = Set(manifest.bundles.flatMap(\.architectures)).sorted()
        let architectureState: State = architectures.isEmpty || manifest.nodeLimitReached ? .unknown : .verified
        let signatures = report.codeSignatureImages
        let signingState: State = signatures.isEmpty ? .unknown
            : signatures.contains(where: { $0.pageHashesVerified == false || $0.cmsSignatureVerified == false })
                ? .warning
                : (signatures.allSatisfy { $0.pageHashesVerified == true && $0.cmsSignatureVerified == true }
                    ? .verified : .unknown)
        let profileFindings = report.compatibilityFindings.filter {
            $0.component.localizedCaseInsensitiveContains("profile")
                && $0.severity != .informational
        }
        let profileState: State = profileFindings.contains(where: { $0.severity == .actionRequired })
            ? .warning : (profileFindings.isEmpty && report.embeddedProfile == nil ? .unknown : .warning)
        let unresolved = manifest.dependencies.filter {
            [.unresolved, .ambiguous, .architectureMismatch].contains($0.resolution)
        }
        let unknownDeps = manifest.dependencies.filter { $0.resolution == .unknown }
        let dependencyState: State = !unresolved.isEmpty ? .warning
            : (manifest.dependencyLimitReached || !unknownDeps.isEmpty || manifest.dependencies.isEmpty
                ? .unknown : .verified)
        let checks = [
            archive,
            make(.bundleStructure, structureState,
                structural ? "Existing structural validation reported a blocker."
                    : (manifest.nodeLimitReached ? "Bundle inventory was bounded; omitted structure is unknown." : "No structural blocker was reported."),
                evidence: report.structuralFindings.map(\.message)
                    + report.duplicateArchivePaths.prefix(24).map { "Duplicate path: \($0)" }
                    + report.unsafeArchivePaths.prefix(24).map { "Unsafe path: \($0)" }
                    + manifest.findings.prefix(24).map(\.message),
                recommendation: "Resolve archive and bundle findings, then rerun strict validation."),
            make(.executableReferences, executableState,
                execFindings.isEmpty ? "Declared executable references were checked." : "One or more declared executables are missing or unsafe.",
                evidence: execFindings.map(\.message),
                recommendation: "Restore regular executable members at their declared bundle paths."),
            make(.architectureObservation, architectureState,
                architectures.isEmpty ? "No architecture slice was established." : "Architecture slices were observed; target support is not inferred.",
                evidence: architectures,
                recommendation: "Compare slices with the intended device and OS using platform-specific validation."),
            make(.signingEvidence, signingState,
                signingState == .verified ? "Supported static signature checks passed for discovered images; Apple-wide trust is not implied." : "Signature evidence is failed, incomplete, or unavailable.",
                evidence: signatures.prefix(24).map(\.diagnostic),
                recommendation: "Use the strict signing verifier and explicit identity; this report never authorizes signing."),
            make(.profileAuthentication, profileState,
                "Profile parsing and authentication are separate from selected-identity signing authorization.",
                evidence: profileFindings.prefix(24).map(\.message),
                recommendation: "Let Signing Studio verify profile scope, team, certificate and entitlements."),
            make(.entitlementReview, report.unsupportedEntitlementKeys.isEmpty
                ? (report.entitlementDifferenceKeys.isEmpty ? .unknown : .warning) : .warning,
                "Entitlement key comparisons are advisory; values and signing authorization remain pipeline-controlled.",
                evidence: Array((report.entitlementDifferenceKeys + report.unsupportedEntitlementKeys).prefix(48)),
                recommendation: "Review each entitlement and rely on strict per-bundle signing authorization."),
            make(.staticDependencies, dependencyState,
                "Load-command resolution is static observation, not proof of runtime resolution.",
                evidence: (unresolved + unknownDeps).prefix(48).map {
                    "\($0.sourceImagePath): \($0.loadPath) (\($0.resolution.rawValue))"
                },
                recommendation: "Review unresolved paths; no runtime compatibility is inferred."),
        ]
        return PackageHealthReport(checks: checks, runtimeCompatibilityClaimed: false)
    }
}
