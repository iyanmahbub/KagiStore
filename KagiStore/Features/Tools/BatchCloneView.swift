//
//  BatchCloneView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import KagiStoreKit
import SwiftUI
import UniformTypeIdentifiers

/// Side-by-side copies of one package in a single pass.
///
/// A clone is an ordinary package with a different identifier and name, so the
/// screen plans first — the identifiers are what the user is agreeing to — and
/// only then extracts and repacks. Each finished clone is imported into the
/// library so it can be signed like any other package.
struct BatchCloneView: View {
    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var environment: AppEnvironment

    @State private var packageURL: URL?
    @State private var metadata: AppBundleInfo?
    @State private var baseSuffix = "work"
    @State private var count = 2
    @State private var plans: [BatchClonePlan] = []
    @State private var existingSuffixes: [String] = []
    @State private var isPickingFile = false
    @State private var isWorking = false
    @State private var statusMessage: String?
    @State private var producedURLs: [URL] = []
    @State private var errorMessage: String?

    private var canPlan: Bool {
        metadata != nil && !BatchCloner.sanitize(baseSuffix).isEmpty && !isWorking
    }

    var body: some View {
        Form {
            packageSection
            planSection
            actionSection
        }
        .navigationTitle("Batch Clone")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(
            isPresented: $isPickingFile,
            allowedContentTypes: [
                UTType(filenameExtension: "ipa") ?? .archive,
                UTType(filenameExtension: "tipa") ?? .archive,
            ],
            allowsMultipleSelection: false
        ) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            packageURL = url
            Task { await loadMetadata(from: url) }
        }
    }

    private var packageSection: some View {
        Section {
            Button {
                isPickingFile = true
            } label: {
                Label(
                    packageURL == nil ? "Choose a package…" : "Choose another package…",
                    systemImage: "doc.badge.plus")
            }
            .disabled(isWorking)

            if let metadata {
                LabeledContent("Name", value: metadata.displayName)
                LabeledContent("Identifier", value: metadata.bundleIdentifier)
                // `versionString` is non-optional: a package with no declared
                // version is reported as "0" by the inspector, so the check is
                // for an empty string rather than for a missing value.
                if !metadata.versionString.isEmpty {
                    LabeledContent("Version", value: metadata.versionString)
                }
            }
        } header: {
            Text("Package")
        } footer: {
            Text("The original package is only read. Every clone is written beside the others and imported into the library.")
        }
    }

    private var planSection: some View {
        Section {
            TextField("Suffix, e.g. work", text: $baseSuffix)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .disabled(isWorking)
                .onChange(of: baseSuffix) { _, _ in refreshPlans() }
                .accessibilityIdentifier("tools.batchClone.suffix")
            Stepper(
                "Clones: \(count)",
                value: $count,
                in: 1...BatchCloner.maximumClones
            )
            .disabled(isWorking)
            .onChange(of: count) { _, _ in refreshPlans() }

            if !plans.isEmpty {
                ForEach(plans) { plan in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(plan.displayName)
                            .font(.subheadline.weight(.medium))
                        Text(plan.bundleIdentifier)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            }
        } header: {
            Text("Plan")
        } footer: {
            if let errorMessage {
                Text(errorMessage).foregroundStyle(Theme.danger)
            } else {
                Text("Suffixes already used by this app are skipped, so an existing clone is never overwritten.")
            }
        }
    }

    private var actionSection: some View {
        Section {
            Button {
                Task { await createClones() }
            } label: {
                Label(isWorking ? "Creating clones…" : "Create \(plans.count) clone(s)", systemImage: "square.on.square")
            }
            .disabled(!canPlan || plans.isEmpty)
            .accessibilityIdentifier("tools.batchClone.create")

            if isWorking { ProgressView() }

            ForEach(producedURLs, id: \.self) { url in
                Label(url.lastPathComponent, systemImage: "checkmark.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let statusMessage {
                Text(statusMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Create")
        }
    }

    // MARK: - Work

    @MainActor
    private func loadMetadata(from url: URL) async {
        errorMessage = nil
        producedURLs = []
        statusMessage = nil
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let inspector = environment.inspector
            let info = try await Task.detached(priority: .userInitiated) {
                try inspector.inspect(contentsOf: url)
            }.value
            metadata = info
            existingSuffixes = BatchCloner.existingSuffixes(
                bundleIdentifier: info.bundleIdentifier,
                clones: libraryStore.entries.map(\.bundleIdentifier))
            refreshPlans()
        } catch {
            metadata = nil
            plans = []
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func refreshPlans() {
        guard let metadata else {
            plans = []
            return
        }
        do {
            plans = try BatchCloner.plans(
                appName: metadata.displayName,
                bundleIdentifier: metadata.bundleIdentifier,
                baseSuffix: baseSuffix,
                count: count,
                existingSuffixes: existingSuffixes)
            errorMessage = nil
        } catch {
            plans = []
            errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func createClones() async {
        guard let packageURL, let metadata, !plans.isEmpty, !isWorking else { return }
        isWorking = true
        errorMessage = nil
        producedURLs = []
        let requested = plans
        let appName = metadata.displayName
        let workspace = AppEnvironment.workspaceDirectory
            .appendingPathComponent("BatchClones-\(UUID().uuidString)", isDirectory: true)
        let scoped = packageURL.startAccessingSecurityScopedResource()
        do {
            let written = try await Task.detached(priority: .userInitiated) {
                try BatchCloner.write(
                    archiveURL: packageURL,
                    appName: appName,
                    plans: requested,
                    workspaceRoot: workspace,
                    outputDirectory: workspace.appendingPathComponent("output", isDirectory: true))
            }.value
            if scoped { packageURL.stopAccessingSecurityScopedResource() }
            producedURLs = written
            for url in written {
                await libraryStore.importStagedPackage(at: url)
            }
            statusMessage = "Imported \(written.count) clone(s) into the library."
            existingSuffixes.append(contentsOf: requested.map(\.suffix))
        } catch {
            if scoped { packageURL.stopAccessingSecurityScopedResource() }
            errorMessage = error.localizedDescription
        }
        isWorking = false
        refreshPlans()
    }
}
