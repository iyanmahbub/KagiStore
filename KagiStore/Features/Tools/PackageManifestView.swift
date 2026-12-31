//
//  PackageManifestView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// The package's manifest, read the way the inspector recorded it.
///
/// Everything here comes from an already-completed inspection and, when one
/// exists, from the bundle/dependency analysis. Nothing is re-read from disk,
/// and nothing authorizes signing or installation: a row that cannot be filled
/// says so, because an empty cell would hide the difference between "this key
/// is absent" and "this key could not be used".
struct PackageManifestView: View {
    let report: IPAInspectionReport
    let manifest: PackageManifest?
    @Environment(\.dismiss) private var dismiss

    private var cards: [PackageManifestDigest.BundleCard] {
        guard let manifest else { return [] }
        return PackageManifestDigest.cards(for: manifest)
    }

    private var overview: PackageManifestDigest.Overview? {
        manifest.map(PackageManifestDigest.overview(for:))
    }

    var body: some View {
        NavigationStack {
            Form {
                applicationSection
                configurationSection
                if let manifest, let overview {
                    if overview.bundleIssueCount > 0 {
                        Section {
                            Label(
                                """
                                \(overview.bundleIssueCount) bundle(s) carry missing or unusable \
                                metadata. Each one is listed with the reason below.
                                """,
                                systemImage: "exclamationmark.triangle"
                            )
                            .font(.footnote)
                            .foregroundStyle(Theme.warning)
                        }
                    }
                    bundleSections(overview: overview)
                    findingsSection(manifest)
                } else {
                    analysisUnavailableSection
                }
                sourceSection
            }
            .navigationTitle("Manifest")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    // MARK: - Application

    private var applicationSection: some View {
        Section("Application") {
            LabeledContent("Display name", value: report.displayName)
            LabeledContent("Bundle identifier") {
                Text(report.bundleIdentifier).textSelection(.enabled)
            }
            LabeledContent("Version", value: report.version)
            LabeledContent("Build", value: report.build)
            valueRow("Minimum iOS", report.minimumOSVersion)
            valueRow(
                "Supported devices",
                report.supportedDeviceFamilies.map { families in
                    DeviceFamilyLabels.names(for: families).joined(separator: ", ")
                })
            valueRow(
                "Architectures",
                report.architectures.isEmpty
                    ? nil : report.architectures.joined(separator: ", "))
            valueRow("Built with SDK", report.builtWithSDK)
            valueRow("Built with Xcode", report.builtWithXcode)
            LabeledContent("File", value: report.fileName)
            LabeledContent(
                "Package size",
                value: ByteCountFormatter.string(
                    fromByteCount: report.packageBytes, countStyle: .file))
            LabeledContent("Package SHA-256") {
                Text(report.packageSHA256).textSelection(.enabled)
            }
        }
    }

    // MARK: - Configuration declared by the package

    private var configurationSection: some View {
        Section("Declared configuration") {
            valueRow(
                "URL schemes",
                joined(report.registeredURLSchemes))
            valueRow(
                "Background modes",
                joined(report.backgroundModes))
            valueRow("File sharing", report.fileSharingEnabled.map { $0 ? "Enabled" : "Disabled" })
            valueRow(
                "Localizations",
                joined(report.localizationIdentifiers))
            valueRow(
                "Privacy usage descriptions",
                report.privacyUsageDescriptions.map { descriptions in
                    descriptions.isEmpty
                        ? "None declared" : "\(descriptions.count) declared"
                })
            if let descriptions = report.privacyUsageDescriptions, !descriptions.isEmpty {
                DisclosureGroup("Privacy keys") {
                    ForEach(descriptions) { description in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(description.key)
                                .font(.caption.monospaced())
                            Text(description.reason)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if !report.embeddedEntitlementKeys.isEmpty {
                DisclosureGroup(
                    "Entitlement keys (\(report.embeddedEntitlementKeys.count))"
                ) {
                    ForEach(report.embeddedEntitlementKeys, id: \.self) { key in
                        Text(key).font(.caption.monospaced())
                    }
                    Text(
                        """
                        Keys only. Whether the signed profile actually grants each one is \
                        decided at signing, not by this list.
                        """
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Bundles

    private func bundleSections(overview: PackageManifestDigest.Overview) -> some View {
        Group {
            ForEach(overview.countsByKind) { count in
                Section(
                    "\(PackageManifestDigest.title(for: count.kind)) (\(count.count))"
                ) {
                    ForEach(PackageManifestDigest.cards(of: count.kind, in: cards)) { card in
                        cardView(card)
                    }
                }
            }
        }
    }

    private func cardView(_ card: PackageManifestDigest.BundleCard) -> some View {
        DisclosureGroup {
            ForEach(card.fields) { field in
                digestRow(field)
            }
            if let parent = card.parentPath {
                LabeledContent("Contained in") {
                    Text(parent).font(.caption.monospaced()).textSelection(.enabled)
                }
            }
            if !card.entitlementKeys.isEmpty {
                DisclosureGroup("Entitlement keys (\(card.entitlementKeys.count))") {
                    ForEach(card.entitlementKeys, id: \.self) { key in
                        Text(key).font(.caption.monospaced())
                    }
                }
            }
            ForEach(card.issues, id: \.self) { issue in
                Label(issue, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(Theme.warning)
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(card.title)
                    .font(.subheadline.weight(.medium))
                Text(card.identifier ?? "No bundle identifier recorded")
                    .font(.caption)
                    .foregroundStyle(card.identifier == nil ? Theme.warning : Color.secondary)
                Text(card.path)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func digestRow(_ field: PackageManifestDigest.Field) -> some View {
        LabeledContent(field.label) {
            switch field.state {
            case .recorded:
                Text(field.value ?? "")
                    .textSelection(.enabled)
            case .notDeclared:
                Text("Not declared").foregroundStyle(.secondary)
            case .malformed:
                Text(field.value ?? "Present but unusable")
                    .foregroundStyle(Theme.warning)
            }
        }
    }

    // MARK: - Findings

    private func findingsSection(_ manifest: PackageManifest) -> some View {
        Section("Analysis findings (\(manifest.findings.count))") {
            if manifest.findings.isEmpty {
                Label("The analysis recorded no findings.", systemImage: "checkmark.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(manifest.findings) { finding in
                VStack(alignment: .leading, spacing: 2) {
                    Label(
                        finding.message,
                        systemImage: finding.severity == .warning
                            ? "exclamationmark.triangle" : "questionmark.circle"
                    )
                    .font(.footnote)
                    Text(finding.recommendation)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            LabeledContent("Run paths observed", value: "\(manifest.runPaths.count)")
            LabeledContent(
                "Dependency observations", value: "\(manifest.dependencies.count)")
        }
    }

    private var analysisUnavailableSection: some View {
        Section("Bundle analysis") {
            ContentUnavailableView(
                "No completed bundle analysis",
                systemImage: "doc.questionmark",
                description: Text(
                    """
                    The application metadata above comes from the completed inspection. \
                    Bundle, run-path and dependency detail needs a finished analysis, so \
                    nothing is inferred without one.
                    """)
            )
            .listRowInsets(EdgeInsets())
        }
    }

    // MARK: - Evidence

    private var sourceSection: some View {
        Section("Evidence") {
            LabeledContent(
                "Inspected",
                value: report.generatedAt.formatted(
                    date: .abbreviated, time: .shortened))
            LabeledContent("Integrity scope", value: report.integrityScope)
            Text(
                """
                This view repeats recorded evidence. It is not a build, not a signature, and \
                not a statement that the package will install on a device.
                """
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            ShareLink(item: report.exportJSON, subject: Text("KagiStore Inspection Report")) {
                Label("Export inspection report", systemImage: "square.and.arrow.up")
            }
            if let manifest {
                ShareLink(item: manifest.exportJSON, subject: Text("KagiStore Package Manifest")) {
                    Label("Export bundle manifest", systemImage: "square.and.arrow.up")
                }
            }
        }
    }

    // MARK: - Rows

    /// A row that states absence rather than rendering an empty value.
    @ViewBuilder
    private func valueRow(_ label: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            LabeledContent(label, value: value)
        } else {
            LabeledContent(label) {
                Text("Not declared").foregroundStyle(.secondary)
            }
        }
    }

    private func joined(_ values: [String]?) -> String? {
        guard let values, !values.isEmpty else { return nil }
        return values.joined(separator: ", ")
    }
}

/// Identifies one presented manifest viewer. The package digest is stable for
/// the inspected package, so re-presenting the same package does not build a
/// second sheet identity.
struct ManifestViewerTarget: Identifiable {
    let report: IPAInspectionReport
    let manifest: PackageManifest?

    var id: String { report.packageSHA256 }
}
