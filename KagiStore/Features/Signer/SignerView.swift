// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import SwiftData
import SwiftUI

private struct SignerArchiveProbe: Sendable {
    let appID: UUID
    let archiveURL: URL?
    let originalArchiveURL: URL?
    let archiveRelativePath: String?
    let originalArchiveRelativePath: String?

    var hasAvailableArchive: Bool {
        resolvedArchiveURL != nil || resolvedOriginalArchiveURL != nil
    }

    private var resolvedArchiveURL: URL? {
        resolveArchiveURL(for: archiveURL) ?? resolveArchiveURL(for: originalArchiveURL)
    }

    private var resolvedOriginalArchiveURL: URL? {
        LibraryArchiveURLResolver.resolve(relativePath: originalArchiveRelativePath)
            ?? LibraryArchiveURLResolver.resolve(originalArchiveURL)
            ?? LibraryArchiveURLResolver.resolve(relativePath: archiveRelativePath)
            ?? LibraryArchiveURLResolver.resolve(archiveURL)
    }

    private func resolveArchiveURL(for storedURL: URL?) -> URL? {
        guard let storedURL else {
            return LibraryArchiveURLResolver.resolve(relativePath: originalArchiveRelativePath)
                ?? LibraryArchiveURLResolver.resolve(relativePath: archiveRelativePath)
        }
        if storedURL == archiveURL,
           let current = LibraryArchiveURLResolver.resolve(relativePath: archiveRelativePath) {
            return current
        }
        if storedURL == originalArchiveURL,
           let original = LibraryArchiveURLResolver.resolve(relativePath: originalArchiveRelativePath) {
            return original
        }
        return LibraryArchiveURLResolver.resolve(storedURL)
    }
}

struct SignerView: View {
    let container: AppContainer

    @Query(sort: \StoredLibraryApp.addedAt, order: .reverse) private var libraryApps: [StoredLibraryApp]
    @State private var selectedFilter = SignerFilter.all
    @State private var searchText = ""
    @State private var appToSign: StoredLibraryApp?
    @State private var startsWithInstall = false
    @State private var statusMessage: String?
    @State private var availableArchiveIDs: Set<UUID> = []
    @State private var hasResolvedArchiveAvailability = false

    private enum SignerFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case installed = "Installed"
        case signed = "Signed"
        case downloaded = "Downloaded"
        case containers = "Containers"
        var id: String { rawValue }
    }

    private var archiveAvailabilityKey: String {
        libraryApps.map { app in
            [
                app.id.uuidString,
                app.archiveURL?.absoluteString ?? "",
                app.originalArchiveURL?.absoluteString ?? "",
                app.archiveRelativePath ?? "",
                app.originalArchiveRelativePath ?? ""
            ].joined(separator: "|")
        }
        .joined(separator: "\n")
    }

    private var managedApps: [StoredLibraryApp] {
        libraryApps.filter { availableArchiveIDs.contains($0.id) }
    }

    @MainActor
    private func refreshArchiveAvailability() async {
        hasResolvedArchiveAvailability = false
        let probes = libraryApps.map { app in
            SignerArchiveProbe(
                appID: app.id,
                archiveURL: app.archiveURL,
                originalArchiveURL: app.originalArchiveURL,
                archiveRelativePath: app.archiveRelativePath,
                originalArchiveRelativePath: app.originalArchiveRelativePath
            )
        }
        let availableIDs = await Task.detached(priority: .utility) {
            Set(probes.compactMap { $0.hasAvailableArchive ? $0.appID : nil })
        }.value
        guard !Task.isCancelled else { return }
        availableArchiveIDs = availableIDs
        hasResolvedArchiveAvailability = true
    }

    private var filteredApps: [StoredLibraryApp] {
        managedApps.filter { app in
            let matchesFilter: Bool = switch selectedFilter {
            case .all: true
            case .installed: app.signedAt != nil
            case .signed: app.originKind == "signed"
            case .downloaded: app.originKind == "downloaded" || app.originKind == "imported"
            case .containers: false
            }
            let matchesSearch = searchText.isEmpty
                || app.name.localizedCaseInsensitiveContains(searchText)
                || app.bundleIdentifier.localizedCaseInsensitiveContains(searchText)
            return matchesFilter && matchesSearch
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            filterPicker
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 8)
            if selectedFilter == .containers {
                VirtualContainerListView(container: container, searchText: searchText)
            } else {
                StorefrontScreen {
                    if !hasResolvedArchiveAvailability {
                        VStack(spacing: 12) {
                            ProgressView()
                            Text("Checking saved app archives…")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 180)
                    } else if filteredApps.isEmpty {
                        emptyState
                    } else {
                        VStack(alignment: .leading, spacing: 12) {
                            StorefrontSectionTitle(title: "Your Apps", subtitle: "\(filteredApps.count) available archives")
                            ForEach(filteredApps) { app in
                                signerRow(app)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Signer")
        .searchable(text: $searchText, prompt: "Search apps and bundle IDs")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Downloads", systemImage: "arrow.down.circle") {
                        container.tabs.downloadsPresented = true
                    }
                    Button("Account & Settings", systemImage: "person.crop.circle") {
                        container.tabs.accountPresented = true
                    }
                    Button("Signing Identities", systemImage: "checkmark.seal") {
                        container.tabs.accountShowsCertificates = true
                        container.tabs.accountPresented = true
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("Signer actions")
            }
        }
        .task(id: archiveAvailabilityKey) {
            await refreshArchiveAvailability()
        }
        .sheet(item: $appToSign, onDismiss: { startsWithInstall = false }) { app in
            SigningSheetView(app: app, container: container, startsWithInstall: startsWithInstall)
        }
        .alert("Signer", isPresented: Binding(
            get: { statusMessage != nil },
            set: { if !$0 { statusMessage = nil } }
        )) {
            Button("OK", role: .cancel) { statusMessage = nil }
        } message: {
            Text(statusMessage ?? "")
        }
    }

    private var filterPicker: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(SignerFilter.allCases) { filter in
                    StorefrontFilterChip(filter.rawValue, isSelected: selectedFilter == filter) {
                        selectedFilter = filter
                    }
                }
            }
        }
        .scrollTargetBehavior(.viewAligned)
        .scrollClipDisabledIfAvailable()
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: "signature").font(.title2).foregroundStyle(StorefrontStyle.blue)
            Text(searchText.isEmpty
                 ? (libraryApps.isEmpty ? "No app archives yet" : "No available app archives")
                 : "No matching apps")
                .font(.headline)
            Text(searchText.isEmpty
                 ? (libraryApps.isEmpty
                    ? "Download an app from Apps or open Full Library Tools to import an IPA."
                    : "Entries whose current and original archive files are both missing are hidden safely. Review them in Full Library Tools.")
                 : "Try another app name or bundle identifier.")
                .font(.subheadline).foregroundStyle(.secondary)
            if searchText.isEmpty {
                Button("Open Account & Settings", systemImage: "person.crop.circle") {
                    container.tabs.accountPresented = true
                }
                .font(.subheadline.weight(.semibold))
                .padding(.top, 3)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(StorefrontStyle.surface(radius: 22))
    }

    private func signerRow(_ app: StoredLibraryApp) -> some View {
        let encryptionLabel = app.isFairPlayEncrypted ? "Encrypted" : nil
        let appStatus = [app.originKind.capitalized, encryptionLabel, app.bundleIdentifier]
            .compactMap { $0 }
            .joined(separator: " · ")
        let statusTint = app.isFairPlayEncrypted
            ? StorefrontStyle.red
            : (app.originKind == "signed" ? StorefrontStyle.green : StorefrontStyle.amber)

        return VStack(alignment: .leading, spacing: 10) {
            StorefrontAppRow(
                package: AppPackage(
                    name: app.name,
                    bundleIdentifier: app.bundleIdentifier,
                    version: app.version,
                    downloadURL: app.resolvedArchiveURL ?? app.resolvedOriginalArchiveURL
                ),
                sourceCount: nil,
                status: appStatus,
                statusTint: statusTint,
                showsCatalogActions: false,
                isEmbedded: true,
                onOpen: { appToSign = app },
                onDownloadAndSign: {},
                onSendToContainer: {},
                onChooseVersion: {}
            )
            HStack(spacing: 10) {
                Button {
                    startsWithInstall = false
                    appToSign = app
                } label: {
                    Label(app.originKind == "signed" ? "Re-Sign" : "Sign", systemImage: "signature")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                Button {
                    startsWithInstall = true
                    appToSign = app
                } label: {
                    Label("Sign & Install", systemImage: "arrow.down.app")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
            .controlSize(.regular)
        }
        .padding(14)
        .background(StorefrontStyle.surface())
        .accessibilityElement(children: .contain)
    }
}
