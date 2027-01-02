//
//  BundleDependencySection.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Read-only presentation of the package's nested-bundle tree: which bundles
/// need their own provisioning profile, how they nest, and the structural
/// problems that will stop signing or installation.
///
/// Nothing here edits a bundle identifier or removes a component. A blocking
/// finding is a statement about the package as it stands, and the remedy is to
/// fix the package and inspect it again.
struct BundleDependencySection: View {
    let report: IPAInspectionReport
    @State private var showsAllNodes = false

    private var graph: BundleDependencyGraph {
        BundleDependencyGraph.build(from: report)
    }

    private var visibleNodes: [BundleDependencyGraph.Node] {
        let nodes = graph.nodes
        guard !showsAllNodes else { return nodes }
        return nodes.filter { $0.role.requiresOwnProfile }
    }

    var body: some View {
        let builtGraph = graph
        Section("Bundle Dependencies") {
            LabeledContent(
                "Separately provisioned bundles",
                value: String(builtGraph.provisionedBundles.count))
            if builtGraph.findings.isEmpty {
                Label(
                    "No structural problems found in the recorded bundle layout.",
                    systemImage: "checkmark.seal"
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
            } else if builtGraph.isBlocked {
                Label(
                    "This layout cannot be signed until the blocking problems below are fixed in the package.",
                    systemImage: "xmark.octagon"
                )
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.warning)
            }
            ForEach(builtGraph.findings) { finding in
                VStack(alignment: .leading, spacing: 2) {
                    Label(title(for: finding.severity), systemImage: icon(for: finding.severity))
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(color(for: finding.severity))
                    Text(finding.message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }

            DisclosureGroup(isExpanded: $showsAllNodes) {
                ForEach(visibleNodes) { node in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(node.name)
                            .font(.footnote.weight(.medium))
                        Text("\(node.identifier) · \(label(for: node.role)) · depth \(node.depth)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        if let path = node.relativePath {
                            Text(path)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            } label: {
                Text(
                    showsAllNodes
                        ? "Show separately provisioned only"
                        : "Show embedded frameworks and libraries"
                )
                .font(.footnote)
            }
        }
    }

    private func title(for severity: BundleDependencyGraph.Severity) -> String {
        switch severity {
        case .blocking: "Blocking"
        case .warning: "Check before signing"
        case .note: "Note"
        }
    }

    private func icon(for severity: BundleDependencyGraph.Severity) -> String {
        switch severity {
        case .blocking: "xmark.octagon.fill"
        case .warning: "exclamationmark.triangle"
        case .note: "info.circle"
        }
    }

    private func color(for severity: BundleDependencyGraph.Severity) -> Color {
        switch severity {
        case .blocking, .warning: Theme.warning
        case .note: .secondary
        }
    }

    private func label(for role: BundleDependencyGraph.Role) -> String {
        switch role {
        case .application: "application"
        case .appExtension: "app extension"
        case .nestedApplication: "nested app"
        case .framework: "framework"
        case .dynamicLibrary: "dynamic library"
        }
    }
}
