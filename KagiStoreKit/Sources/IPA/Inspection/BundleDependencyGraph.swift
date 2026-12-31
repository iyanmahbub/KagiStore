//
//  BundleDependencyGraph.swift
//  KagiStoreKit
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
/// The nested-bundle structure of a package, and the structural problems in it.
///
/// An IPA is a tree: the main app contains app extensions, watch apps, embedded
/// frameworks and loose dynamic libraries, and an extension may itself contain
/// further code. Signing and installation care about that tree, not about the
/// flat file list:
///
/// * two bundles claiming one identifier cannot both be signed;
/// * an extension's identifier must be prefixed by the app that hosts it;
/// * an extension nested inside another extension has no valid installation
///   path, because the host's `NSExtension` registration is not consulted for a
///   second level.
///
/// This type derives that tree from an inspection report without reading the
/// package again, so the Signing Studio can state which component will fail
/// before a signing run starts. It is deliberately read-only: nothing here
/// changes a bundle identifier, drops a component, or authorizes a signature.
public struct BundleDependencyGraph: Sendable, Equatable {
    /// What a node is, in the terms signing uses.
    public enum Role: String, Sendable, Equatable, CaseIterable {
        /// The package's main application.
        case application
        /// A `.appex` app extension.
        case appExtension
        /// A nested `.app`, which in practice is a watch app.
        case nestedApplication
        /// An embedded `.framework` bundle.
        case framework
        /// A loose dynamic library inside the package.
        case dynamicLibrary

        /// True for nodes that are separately provisioned and therefore need
        /// their own profile at signing time.
        public var requiresOwnProfile: Bool {
            self == .application || self == .appExtension || self == .nestedApplication
        }
    }

    /// One node in the tree.
    public struct Node: Sendable, Equatable, Identifiable {
        /// Stable identity for list rendering. Two bundles may share an
        /// identifier, so identity also carries the role and placement.
        public let id: String
        /// The node's bundle identifier and, for libraries, the library name.
        public let identifier: String
        public let name: String
        public let role: Role
        /// Path inside `Payload/<App>.app`, when the inspection recorded one.
        public let relativePath: String?
        /// The node that contains this one, or `nil` for the main application.
        public let parentID: String?
        /// Levels below the application; the application is zero.
        public let depth: Int
    }

    /// How much a finding matters.
    public enum Severity: String, Sendable, Equatable, Comparable {
        /// Signing or installation cannot succeed while this holds.
        case blocking
        /// Signing may succeed but the package is not what the metadata claims.
        case warning
        /// Worth knowing; nothing to act on.
        case note

        private var rank: Int {
            switch self {
            case .blocking: 0
            case .warning: 1
            case .note: 2
            }
        }

        public static func < (lhs: Severity, rhs: Severity) -> Bool {
            lhs.rank < rhs.rank
        }
    }

    /// One structural problem.
    public struct Finding: Sendable, Equatable, Identifiable {
        public let id: String
        public let severity: Severity
        /// Every bundle identifier the finding is about, in a stable order.
        public let bundleIdentifiers: [String]
        public let message: String
    }

    public let nodes: [Node]
    public let findings: [Finding]

    /// True when any finding blocks signing.
    public var isBlocked: Bool {
        findings.contains { $0.severity == .blocking }
    }

    /// The nodes that need their own provisioning profile, ordered by depth so
    /// a caller can present the main app before its extensions.
    public var provisionedBundles: [Node] {
        nodes.filter(\.role.requiresOwnProfile)
            .sorted { ($0.depth, $0.identifier) < ($1.depth, $1.identifier) }
    }

    /// The direct children of `identifier`, ordered by path then identifier.
    public func children(of identifier: String) -> [Node] {
        nodes.filter { $0.parentID == identifier }
            .sorted { ($0.relativePath ?? "", $0.identifier) < ($1.relativePath ?? "", $1.identifier) }
    }

    // MARK: - Construction

    /// Builds the graph from a recorded inspection.
    public static func build(from report: IPAInspectionReport) -> BundleDependencyGraph {
        build(
            applicationIdentifier: report.bundleIdentifier,
            applicationName: report.displayName,
            extensions: report.extensionInventory,
            frameworks: report.frameworkInventory,
            dynamicLibraries: report.dynamicLibraryInventory)
    }

    /// Builds the graph from its parts, which is also how tests drive it.
    public static func build(
        applicationIdentifier: String,
        applicationName: String,
        extensions: [AppBundleInfo.Extension],
        frameworks: [String] = [],
        dynamicLibraries: [String] = []
    ) -> BundleDependencyGraph {
        var nodes: [Node] = [
            Node(
                id: nodeID(role: .application, identifier: applicationIdentifier, relativePath: nil),
                identifier: applicationIdentifier,
                name: applicationName,
                role: .application,
                relativePath: nil,
                parentID: nil,
                depth: 0)
        ]
        var findings: [Finding] = []

        // Bundles that carry a placement become the candidates a deeper bundle
        // can nest inside; the application is always a candidate.
        var placement: [(node: Node, path: String)] = []

        for entry in sortedExtensions(extensions) {
            let role = role(forExtensionAt: entry.relativePath)
            let node = Node(
                id: nodeID(
                    role: role, identifier: entry.bundleIdentifier,
                    relativePath: entry.relativePath),
                identifier: entry.bundleIdentifier,
                name: entry.name,
                role: role,
                relativePath: entry.relativePath,
                parentID: applicationIdentifier,
                depth: 1)
            nodes.append(node)
            if let path = entry.relativePath, !path.isEmpty {
                placement.append((node, path))
            } else {
                findings.append(
                    Finding(
                        id: "placement-unknown:\(entry.bundleIdentifier)",
                        severity: .note,
                        bundleIdentifiers: [entry.bundleIdentifier],
                        message: """
                            The inspection did not record where \(entry.name) sits, so its \
                            nesting could not be checked. Re-inspect the package to place it.
                            """))
            }
        }

        nodes = reparent(
            nodes, placement: placement, applicationIdentifier: applicationIdentifier)

        for name in frameworks.sorted() where !name.isEmpty {
            nodes.append(
                Node(
                    id: "framework:\(name)",
                    identifier: name,
                    name: name,
                    role: .framework,
                    relativePath: nil,
                    parentID: applicationIdentifier,
                    depth: 1))
        }
        for name in Set(dynamicLibraries.filter { !$0.isEmpty }).sorted() {
            nodes.append(
                Node(
                    id: "dylib:\(name)",
                    identifier: name,
                    name: name,
                    role: .dynamicLibrary,
                    relativePath: nil,
                    parentID: applicationIdentifier,
                    depth: 1))
        }

        nodes = resolvingDepths(nodes, applicationIdentifier: applicationIdentifier)
        findings.append(
            contentsOf: identifierFindings(
                nodes: nodes, applicationIdentifier: applicationIdentifier))
        findings.append(contentsOf: nestingFindings(nodes: nodes))
        return BundleDependencyGraph(
            nodes: nodes.sorted { ($0.depth, $0.id) < ($1.depth, $1.id) },
            findings: canonical(findings))
    }

    /// A unique key for a node; `identifier` alone is not unique in a broken
    /// package, and the problems this graph reports include exactly those.
    private static func nodeID(role: Role, identifier: String, relativePath: String?) -> String {
        "\(role.rawValue):\(identifier):\(relativePath ?? "-")"
    }

    private static func sortedExtensions(
        _ extensions: [AppBundleInfo.Extension]
    ) -> [AppBundleInfo.Extension] {
        extensions.sorted {
            ($0.relativePath ?? "", $0.bundleIdentifier) < ($1.relativePath ?? "", $1.bundleIdentifier)
        }
    }

    private static func role(forExtensionAt path: String?) -> Role {
        guard let path, !path.isEmpty else { return .appExtension }
        return path.lowercased().hasSuffix(".app") ? .nestedApplication : .appExtension
    }

    /// Points each bundle at the deepest other bundle whose path contains it.
    ///
    /// Paths are directory paths inside the app, so containment is a prefix on
    /// directory boundaries: `PlugIns/A.appex` contains `PlugIns/A.appex/X.appex`,
    /// while `PlugIns/AB.appex` does not contain `PlugIns/A.appex`.
    private static func reparent(
        _ nodes: [Node],
        placement: [(node: Node, path: String)],
        applicationIdentifier: String
    ) -> [Node] {
        nodes.map { node in
            guard let path = node.relativePath, !path.isEmpty else { return node }
            let parents = placement.filter { candidate in
                candidate.node.id != node.id && path.hasPrefix(candidate.path + "/")
            }
            guard let parent = parents.max(by: { $0.path.count < $1.path.count }) else {
                return node
            }
            return Node(
                id: node.id,
                identifier: node.identifier,
                name: node.name,
                role: node.role,
                relativePath: node.relativePath,
                parentID: parent.node.id,
                depth: node.depth)
        }
    }

    /// Measures each node's depth by walking its parents to the application.
    ///
    /// Parents are recorded by bundle identifier while nodes are identified by a
    /// synthetic key, so the walk maps one to the other. It is bounded by the
    /// node count, so a package whose recorded placement disagrees with itself
    /// cannot loop. When two bundles share an identifier the mapping picks one
    /// of them, which only affects depth reporting in a package that is already
    /// blocked for the duplicate.
    private static func resolvingDepths(
        _ nodes: [Node],
        applicationIdentifier: String
    ) -> [Node] {
        let byID = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var idByIdentifier: [String: String] = [:]
        for node in nodes where idByIdentifier[node.identifier] == nil {
            idByIdentifier[node.identifier] = node.id
        }
        func depth(of nodeID: String) -> Int {
            var level = 0
            var currentID = nodeID
            var steps = 0
            while steps <= nodes.count,
                let node = byID[currentID],
                let parentIdentifier = node.parentID,
                parentIdentifier != applicationIdentifier,
                let parentID = idByIdentifier[parentIdentifier]
            {
                level += 1
                currentID = parentID
                steps += 1
            }
            // A node whose parent is the application sits one level below it.
            return byID[currentID]?.parentID == nil ? level : level + 1
        }
        return nodes.map { node in
            Node(
                id: node.id,
                identifier: node.identifier,
                name: node.name,
                role: node.role,
                relativePath: node.relativePath,
                parentID: node.parentID,
                depth: depth(of: node.id))
        }
    }

    private static func identifierFindings(
        nodes: [Node],
        applicationIdentifier: String
    ) -> [Finding] {
        var findings: [Finding] = []
        let provisioned = nodes.filter(\.role.requiresOwnProfile)

        var byIdentifier: [String: [Node]] = [:]
        for node in provisioned {
            byIdentifier[node.identifier, default: []].append(node)
        }
        for (identifier, group) in byIdentifier.sorted(by: { $0.key < $1.key }) where group.count > 1 {
            findings.append(
                Finding(
                    id: "duplicate-identifier:\(identifier)",
                    severity: .blocking,
                    bundleIdentifiers: [identifier],
                    message: """
                        \(group.count) bundles in this package use the identifier \
                        \(identifier). Each bundle needs a distinct identifier before it \
                        can be signed.
                        """))
        }

        let prefix = applicationIdentifier + "."
        for node in provisioned where node.role != .application {
            guard !node.identifier.hasPrefix(prefix) else { continue }
            findings.append(
                Finding(
                    id: "host-prefix:\(node.identifier)",
                    severity: .warning,
                    bundleIdentifiers: [node.identifier],
                    message: """
                        \(node.name) uses \(node.identifier), which is not prefixed by the \
                        host application's \(applicationIdentifier). Installation rejects \
                        extensions whose identifier does not extend their host's.
                        """))
        }

        for node in nodes where node.role == .framework {
            let frameworkIdentifier =
                node.identifier.hasSuffix(".framework")
                ? String(node.identifier.dropLast(".framework".count))
                : node.identifier
            guard frameworkIdentifier == applicationIdentifier else { continue }
            findings.append(
                Finding(
                    id: "framework-name-collides:\(node.identifier)",
                    severity: .warning,
                    bundleIdentifiers: [node.identifier],
                    message: """
                        An embedded framework is named after the application \
                        (\(node.identifier)); a bundle cannot contain a framework that \
                        shares its identity.
                        """))
        }
        return findings
    }

    private static func nestingFindings(nodes: [Node]) -> [Finding] {
        let byID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        var findings: [Finding] = []
        for node in nodes where node.role != .application {
            guard let parentID = node.parentID, let parent = byID[parentID] else { continue }
            if parent.role == .appExtension {
                findings.append(
                    Finding(
                        id: "nested-extension:\(node.identifier)",
                        severity: .blocking,
                        bundleIdentifiers: [parent.identifier, node.identifier],
                        message: """
                            \(node.name) is nested inside the extension \(parent.name). \
                            An extension cannot host another extension, so this package \
                            cannot be installed as laid out.
                            """))
            }
            if node.depth > 2 {
                findings.append(
                    Finding(
                        id: "deep-nesting:\(node.identifier)",
                        severity: .warning,
                        bundleIdentifiers: [node.identifier],
                        message: """
                            \(node.name) sits \(node.depth) levels below the application. \
                            Only the application and its direct children are provisioned \
                            separately, so confirm this layout is intentional.
                            """))
            }
        }
        return findings
    }

    private static func canonical(_ findings: [Finding]) -> [Finding] {
        var seen = Set<String>()
        return
            findings
            .filter { seen.insert($0.id).inserted }
            .sorted { lhs, rhs in
                if lhs.severity != rhs.severity { return lhs.severity < rhs.severity }
                return lhs.id < rhs.id
            }
    }
}
