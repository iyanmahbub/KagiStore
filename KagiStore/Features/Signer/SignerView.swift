// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import SwiftData
import SwiftUI

struct SignerView: View {
    let container: AppContainer

    @Query(sort: \StoredLibraryApp.addedAt, order: .reverse) private var libraryApps: [StoredLibraryApp]
    @State private var selectedFilter = SignerFilter.all
    @State private var searchText = ""
    @State private var appToSign: StoredLibraryApp?
    @State private var startsWithInstall = false
    @State private var statusMessage: String?

    private enum SignerFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case installed = "Installed"
        case signed = "Signed"
        case downloaded = "Downloaded"
        case containers = "Containers"
        var id: String { rawValue }
    }

    private var managedApps: [StoredLibraryApp] {
        libraryApps.filter { app in
            let archiveURLs = [app.resolvedArchiveURL, app.resolvedOriginalArchiveURL].compactMap { $0 }
            return archiveURLs.contains { FileManager.default.fileExists(atPath: $0.path) }
        }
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
                    if filteredApps.isEmpty {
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
        .background(StorefrontStyle.canvas.ignoresSafeArea())
        .navigationTitle("Signer")
        .searchable(text: $searchText, prompt: "Search apps and bundle IDs")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Downloads", systemImage: "arrow.down.circle") {
                        container.tabs.downloadsPresented = true
                    }
                    Button("Account & Legacy Destinations", systemImage: "person.crop.circle") {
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
                    Button(filter.rawValue) { selectedFilter = filter }
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 13)
                        .padding(.vertical, 9)
                        .background(selectedFilter == filter ? StorefrontStyle.blue.opacity(0.22) : StorefrontStyle.card, in: Capsule())
                        .overlay(Capsule().strokeBorder(selectedFilter == filter ? StorefrontStyle.blue.opacity(0.45) : StorefrontStyle.hairline))
                        .accessibilityAddTraits(selectedFilter == filter ? .isSelected : [])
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
                Button("Open Account & Legacy Destinations", systemImage: "person.crop.circle") {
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
        VStack(alignment: .leading, spacing: 10) {
            StorefrontAppRow(
                package: AppPackage(
                    name: app.name,
                    bundleIdentifier: app.bundleIdentifier,
                    version: app.version,
                    downloadURL: app.resolvedArchiveURL ?? app.resolvedOriginalArchiveURL
                ),
                sourceCount: nil,
                status: "\(app.originKind.capitalized)\(app.isFairPlayEncrypted ? " · Encrypted" : "") · \(app.bundleIdentifier)",
                statusTint: app.isFairPlayEncrypted ? StorefrontStyle.red : (app.originKind == "signed" ? StorefrontStyle.green : StorefrontStyle.amber),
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
