//
//  PackageGraphView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Interactive, evidence-labelled view over the bounded package graph.
/// Containment and static load-path observations are intentionally separate.
struct PackageGraphView: View {
    let manifest: PackageManifest
    @State private var graph: PackageGraph
    @State private var selectedNodePath: String?
    private let maximumVisibleRows = 256

    init(manifest: PackageManifest) {
        self.manifest = manifest
        _graph = State(initialValue: PackageGraph(manifest: manifest))
    }
    private var selectedNode: PackageGraph.Node? {
        graph.nodes.first { $0.path == selectedNodePath }
    }
    private var containmentEdges: [PackageGraph.Edge] {
        graph.edges.filter { $0.relationship == .archiveContainment }
    }
    private var dependencyEdges: [PackageGraph.Edge] {
        graph.edges.filter { $0.relationship == .staticDependency }
    }
    private var unresolved: [PackageManifest.Dependency] {
        graph.dependencyObservations.filter {
            [.unresolved, .ambiguous, .architectureMismatch, .unknown].contains($0.resolution)
        }
    }
    private var systemDependencies: [PackageManifest.Dependency] {
        graph.dependencyObservations.filter { $0.resolution == .systemPathObserved }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Select a package node or observed relationship to inspect its evidence. Containment comes from archive paths; linked-library relationships are static Mach-O observations, not proof of runtime loading.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if graph.analysisIncomplete {
                Label("Some graph evidence is missing or bounded. Unavailable nodes and edges remain unknown.",
                    systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(Theme.warning)
            }
            if graph.nodes.isEmpty {
                ContentUnavailableView(
                    "No bundle graph available",
                    systemImage: "point.3.connected.trianglepath.dotted",
                    description: Text("No nested application, extension, framework, or inspected executable node could be established."))
                    .frame(minHeight: 150)
            } else {
                LabeledContent("Selectable nodes", value: "\(graph.nodes.count)")
                if let selectedNode {
                    selectedNodeDetails(selectedNode)
                }
                DisclosureGroup("Package nodes (\(graph.nodes.count))") {
                    ForEach(Array(graph.nodes.prefix(maximumVisibleRows))) { node in
                        Button {
                            selectedNodePath = node.path
                        } label: {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: nodeSymbol(node.kind))
                                    .foregroundStyle(selectedNodePath == node.path ? Theme.accent : .secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(node.title).font(.subheadline.weight(.medium))
                                    Text("\(node.kind.rawValue) · \(node.path)")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                    if let bundleIdentifier = node.bundleIdentifier {
                                        Text(bundleIdentifier)
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                                Spacer(minLength: 0)
                                if selectedNodePath == node.path {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("package-graph-node-\(node.id)")
                    }
                    limitNote(count: graph.nodes.count)
                }
                DisclosureGroup("Archive-observed bundle containment (\(containmentEdges.count))") {
                    if containmentEdges.isEmpty {
                        Text("No nested bundle containment relationship was established.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(Array(containmentEdges.prefix(maximumVisibleRows))) { edge in
                        relationshipRow(edge)
                    }
                    limitNote(count: containmentEdges.count)
                }
                DisclosureGroup("Inferred static dependency links (\(dependencyEdges.count))") {
                    if dependencyEdges.isEmpty {
                        Text("No bundled dependency target was resolved from the inspected load paths.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(Array(dependencyEdges.prefix(maximumVisibleRows))) { edge in
                        relationshipRow(edge)
                    }
                    limitNote(count: dependencyEdges.count)
                }
                DisclosureGroup("Observed system library paths (\(systemDependencies.count))") {
                    if systemDependencies.isEmpty {
                        Text("No system-path dependency observations were reported.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(Array(systemDependencies.prefix(maximumVisibleRows).enumerated()), id: \.offset) { item in
                        let dependency = item.element
                        Button {
                            selectedNodePath = dependency.sourceImagePath
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(dependency.loadPath).font(.caption.monospaced())
                                Text("Observed from \(dependency.sourceImagePath) · \(dependency.architecture ?? "architecture unknown")")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    limitNote(count: systemDependencies.count)
                }
                DisclosureGroup("Unresolved, ambiguous, or mismatched observations (\(unresolved.count))") {
                    if unresolved.isEmpty {
                        Text("No unresolved or ambiguous dependency observations were reported within the analysis bounds.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(Array(unresolved.prefix(maximumVisibleRows).enumerated()), id: \.offset) { item in
                        let dependency = item.element
                        Button {
                            selectedNodePath = dependency.sourceImagePath
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(dependency.loadPath).font(.caption.monospaced())
                                Text("\(dependency.sourceImagePath) · \(dependency.architecture ?? "architecture unknown") · \(dependency.resolution.rawValue)")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    limitNote(count: unresolved.count)
                }
                if !manifest.runPaths.isEmpty {
                    DisclosureGroup("Observed run paths (\(manifest.runPaths.count))") {
                        ForEach(Array(manifest.runPaths.prefix(maximumVisibleRows).enumerated()), id: \.offset) { item in
                            let runPath = item.element
                            VStack(alignment: .leading, spacing: 2) {
                                Text(runPath.path).font(.caption.monospaced())
                                Text("\(runPath.imagePath) · \(runPath.architecture)")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        limitNote(count: manifest.runPaths.count)
                    }
                }
            }
        }
        .task {
            if selectedNodePath == nil {
                selectedNodePath = graph.nodes.first(where: { $0.kind == .app })?.path
                    ?? graph.nodes.first?.path
            }
        }
    }

    @ViewBuilder
    private func limitNote(count: Int) -> some View {
        if count > maximumVisibleRows {
            Text("Showing the first \(maximumVisibleRows) of \(count) records; analysis counts are unchanged.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func selectedNodeDetails(_ node: PackageGraph.Node) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Selected node · \(node.kind.rawValue)", systemImage: nodeSymbol(node.kind))
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.accent)
            Text(node.title).font(.subheadline.weight(.medium))
            Text(node.path).font(.caption2.monospaced()).textSelection(.enabled)
            if let bundleIdentifier = node.bundleIdentifier {
                Text("Bundle identifier · \(bundleIdentifier)")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if let bundle = manifest.bundles.first(where: {
                $0.path == node.path || $0.executablePath == node.path
            }) {
                Text("Version \(bundle.version ?? "unknown") (build \(bundle.build ?? "unknown")) · minimum OS \(bundle.minimumOS ?? "unknown")")
                    .font(.caption2).foregroundStyle(.secondary)
                Text("Architectures · \(bundle.architectures.isEmpty ? "unknown" : bundle.architectures.joined(separator: ", "))")
                    .font(.caption2).foregroundStyle(.secondary)
                Text("Executable · \(bundle.executablePath ?? "unresolved") · \(bundle.executablePresent.map { $0 ? "present" : "missing" } ?? "not established")")
                    .font(.caption2.monospaced()).foregroundStyle(.secondary)
                Text("Profile · \(bundle.profileState.rawValue) · signature \(bundle.profileSignatureVerified.map { $0 ? "verified" : "not verified" } ?? "unknown") · UUID \(bundle.profileUUID ?? "unavailable")")
                    .font(.caption2).foregroundStyle(.secondary)
                Text("Entitlement keys observed · \(bundle.entitlementKeys.count)")
                    .font(.caption2).foregroundStyle(.secondary)
                if !bundle.entitlementKeys.isEmpty {
                    Text(bundle.entitlementKeys.prefix(12).joined(separator: ", ")
                        + (bundle.entitlementKeys.count > 12
                            ? " · +\(bundle.entitlementKeys.count - 12) more" : ""))
                        .font(.caption2.monospaced()).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            let incoming = graph.edges.filter { $0.targetPath == node.path }
            let outgoing = graph.edges.filter { $0.sourcePath == node.path }
            Text("Relationships · \(incoming.count) incoming · \(outgoing.count) outgoing")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(Theme.Spacing.control)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Theme.cardBackground,
            in: RoundedRectangle(cornerRadius: Theme.Radius.control))
        .accessibilityIdentifier("package-graph-selected-node")
    }

    private func relationshipRow(_ edge: PackageGraph.Edge) -> some View {
        Button {
            selectedNodePath = edge.sourcePath
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(shortName(edge.sourcePath)).lineLimit(1)
                    Image(systemName: "arrow.right")
                    Text(shortName(edge.targetPath)).lineLimit(1)
                }
                .font(.caption.weight(.medium))
                Text("\(edge.sourcePath) → \(edge.targetPath)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                if edge.relationship == .staticDependency {
                    Text(edge.label).font(.caption2).foregroundStyle(.tertiary)
                } else {
                    Text(edge.label).font(.caption2).foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func shortName(_ path: String) -> String {
        URL(fileURLWithPath: path).lastPathComponent
    }

    private func nodeSymbol(_ kind: PackageGraph.NodeKind) -> String {
        switch kind {
        case .app: "app"
        case .watchApp: "applewatch"
        case .appExtension: "puzzlepiece"
        case .framework: "shippingbox"
        case .executable: "terminal"
        case .dynamicLibrary: "shippingbox"
        case .image: "doc"
        }
    }
}
