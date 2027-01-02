//
//  SourceDiscoveryView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Live GitHub repository search is a discovery index, not a vetted source catalog.
struct SourceDiscoveryView: View {
    @EnvironmentObject private var sourceStore: SourceStore
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @State private var candidates: [SourceDiscoveryCandidate] = []
    @State private var selectedCandidate: SourceDiscoveryCandidate?
    @State private var isSearching = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(
                        "Searches GitHub’s public repository index for possible AltStore-compatible sources. Results are community repositories, not a curated or verified catalog. Nothing is added until you review and confirm it."
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
                Section("Search GitHub") {
                    HStack {
                        TextField("App, publisher, or repository", text: $query)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.search)
                            .onSubmit { Task { await search() } }
                        Button("Search") { Task { await search() } }
                            .disabled(isSearching)
                    }
                }
                if isSearching {
                    Section { ProgressView("Searching GitHub…") }
                }
                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
                if !candidates.isEmpty {
                    Section("Repository candidates") {
                        ForEach(candidates) { candidate in
                            Button {
                                selectedCandidate = candidate
                            } label: {
                                candidateRow(candidate)
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Review repository details and check its source before adding")
                        }
                    }
                } else if !isSearching && errorMessage == nil {
                    Section {
                        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            ContentUnavailableView(
                                "Search for a source",
                                systemImage: "magnifyingglass",
                                description: Text("GitHub results are unverified candidates. Check the publisher and feed before adding.")
                            )
                        } else {
                            ContentUnavailableView(
                                "No repositories found",
                                systemImage: "magnifyingglass",
                                description: Text("Try another search term. GitHub may not have matching public repositories.")
                            )
                        }
                    }
                }
            }
            .navigationTitle("Discover Sources")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                }
            }
            .task { await search() }
            .sheet(item: $selectedCandidate) { candidate in
                DiscoveredSourceDetailView(candidate: candidate)
                    .environmentObject(sourceStore)
                    .kagiEnvironment()
            }
        }
    }

    @MainActor
    private func search() async {
        guard !isSearching else { return }
        isSearching = true
        errorMessage = nil
        defer { isSearching = false }
        do {
            candidates = try await sourceStore.searchDiscoveredSources(query)
        } catch {
            candidates = []
            errorMessage = error.localizedDescription
        }
    }

    private func candidateRow(_ candidate: SourceDiscoveryCandidate) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(candidate.repository.slug)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer()
                if candidate.isArchived {
                    Label("Archived", systemImage: "archivebox")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
                Label("\(candidate.stars)", systemImage: "star")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if let summary = candidate.summary {
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            HStack(spacing: 8) {
                Text(candidate.language ?? "GitHub repository")
                if let license = candidate.license { Text("· \(license)") }
                if sourceStore.containsSource(candidate.releasesURL) {
                    Text("· Already added")
                        .foregroundStyle(.orange)
                }
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
    }
}

private struct DiscoveredSourceDetailView: View {
    let candidate: SourceDiscoveryCandidate
    @EnvironmentObject private var sourceStore: SourceStore
    @Environment(\.dismiss) private var dismiss

    @State private var validation: ValidatedSourceCandidate?
    @State private var validationError: String?
    @State private var isValidating = false
    @State private var showAddConfirmation = false
    @State private var didAdd = false

    var body: some View {
        NavigationStack {
            List {
                Section("Repository") {
                    LabeledContent("Publisher", value: candidate.repository.owner)
                    LabeledContent("Repository", value: candidate.repository.name)
                    LabeledContent("Stars", value: String(candidate.stars))
                    if let language = candidate.language {
                        LabeledContent("Language", value: language)
                    }
                    if let license = candidate.license {
                        LabeledContent("License", value: license)
                    }
                    if let updatedAt = candidate.updatedAt {
                        LabeledContent("Updated", value: updatedAt)
                    }
                    if let summary = candidate.summary {
                        Text(summary).font(.footnote).foregroundStyle(.secondary)
                    }
                    Link("Open GitHub repository", destination: candidate.repository.webURL)
                }
                Section("Feed check") {
                    Text(
                        "KagiStore will fetch this public GitHub Releases feed and check that it parses as a compatible source with an HTTPS IPA or TIPA download. This is a technical compatibility check, not a security endorsement of the publisher or its apps."
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    if let validation {
                        Label("Compatible feed: \(validation.source.apps.count) app(s)", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                        Text("Feed: \(validation.feedURL.absoluteString)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    if let validationError {
                        Text(validationError)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                    Button {
                        Task { await validate() }
                    } label: {
                        if isValidating {
                            ProgressView("Checking feed…")
                        } else {
                            Label(validation == nil ? "Check compatibility" : "Check again", systemImage: "checkmark.shield")
                        }
                    }
                    .disabled(isValidating || sourceStore.containsSource(candidate.releasesURL))
                    if sourceStore.containsSource(candidate.releasesURL) {
                        Text("This repository already matches a source in your list.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                if validation != nil {
                    Section {
                        Button("Add this source…", systemImage: "plus.circle.fill") {
                            showAddConfirmation = true
                        }
                        .disabled(sourceStore.containsSource(candidate.releasesURL))
                    } footer: {
                        Text("Adding only registers the feed. It does not install or run its apps.")
                    }
                }
            }
            .navigationTitle(candidate.repository.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog(
                "Add \(validation?.source.name ?? candidate.repository.slug)?",
                isPresented: $showAddConfirmation,
                titleVisibility: .visible
            ) {
                Button("Add Source") {
                    Task { await addValidatedSource() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This adds the validated feed to Your Sources. It will be enabled for catalog refresh; no app is installed.")
            }
            .alert("Source added", isPresented: $didAdd) {
                Button("Done") { dismiss() }
            } message: {
                Text("The source is now in Your Sources. You can disable or remove it there.")
            }
        }
    }

    @MainActor
    private func validate() async {
        isValidating = true
        validationError = nil
        validation = nil
        defer { isValidating = false }
        do {
            validation = try await sourceStore.validateSource(url: candidate.releasesURL)
        } catch {
            validationError = error.localizedDescription
        }
    }

    @MainActor
    private func addValidatedSource() async {
        guard let validation else { return }
        let added = await sourceStore.addValidatedSource(
            validation,
            origin: .discovered,
            discoveryProvider: candidate.provider,
            discoveryReference: candidate.repository.webURL)
        if added {
            didAdd = true
        } else {
            validationError = sourceStore.importError ?? "This source could not be added. Validate it again."
        }
    }
}
