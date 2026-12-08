// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreArchives
import KagiStoreMachO
import KagiStoreNetwork
import Signing
import Storage
import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Entry namespace for the Library feature.
public enum LibraryFeature {}
/// Organizes Downloaded, Imported, and Signed apps with expiry pills, update badges,
/// a signing sheet, and one-tap certificate renewal.
struct LibraryView: View {
    let container: AppContainer
    @Environment(\.modelContext) var modelContext
    @Query(sort: \StoredLibraryApp.addedAt, order: .reverse) var apps: [StoredLibraryApp]
    @Query(sort: \StoredDiscoverApp.updatedAt, order: .reverse) private var discoverApps: [StoredDiscoverApp]
    @Query(sort: \StoredCertificate.importedAt, order: .reverse) var certificates: [StoredCertificate]
    @Query(sort: \StoredAppleIDAccount.updatedAt, order: .reverse) var appleIDAccounts: [StoredAppleIDAccount]
    @Query(sort: \StoredTweak.name) var tweaks: [StoredTweak]
    @AppStorage("deviceUDID") var deviceUDID = ""

    @State private var selectedFilter: LibraryBucket = .all
    @State private var searchText = ""
    @State private var showingIPAPicker = false
    @State private var appToSign: StoredLibraryApp?
    @State private var appToClone: StoredLibraryApp?
    @State private var profileRenewalApp: StoredLibraryApp?
    @State var isSelfHealing = false
    @State var statusMessage: String?

    enum LibraryBucket: String, CaseIterable, Identifiable {
        case all = "All"
        case downloaded = "Downloaded"
        case imported = "Imported"
        case signed = "Signed"
        var id: String { rawValue }
    }

    private var filteredApps: [StoredLibraryApp] {
        apps.filter { app in
            let matchesBucket = selectedFilter == .all || app.originKind == selectedFilter.rawValue.lowercased()
            let matchesSearch = searchText.isEmpty
                || app.name.localizedCaseInsensitiveContains(searchText)
                || app.bundleIdentifier.localizedCaseInsensitiveContains(searchText)
            return matchesBucket && matchesSearch
        }
    }

    var affectedSignedApps: [StoredLibraryApp] {
        apps.filter { app in
            guard app.originKind == "signed" else { return false }
            if let exp = app.expirationDate, exp.timeIntervalSinceNow <= 2 * 86_400 {
                return true
            }
            if let certID = app.signedCertificateID,
               let cert = certificates.first(where: { $0.id == certID }),
               !cert.revocationStatus.isUsableForSigning {
                return true
            }
            return false
        }
    }

    var body: some View {
        List {
            LibraryOverviewCard(
                appCount: apps.count,
                signedCount: apps.filter { $0.originKind == "signed" }.count,
                importedCount: apps.filter { $0.originKind == "imported" }.count
            )
            Section("Library Actions") {
                NavigationLink {
                    VirtualContainerListView(container: container)
                } label: {
                    Label("App Containers", systemImage: "shippingbox")
                }
                Button {
                    showingIPAPicker = true
                } label: {
                    Label("Import IPA", systemImage: "square.and.arrow.down")
                }
            }
            Section {
                Picker("Category", selection: $selectedFilter) {
                    ForEach(LibraryBucket.allCases) { bucket in
                        Text(bucket.rawValue).tag(bucket)
                    }
                }
                .pickerStyle(.segmented)
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                .listRowBackground(Color.clear)
            }

            if !affectedSignedApps.isEmpty {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: "bolt.heart.fill")
                            .font(.title2)
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Certificate Renewal Available (\(affectedSignedApps.count))")
                                .font(.headline)
                            Text("""
    Re-sign expiring or revoked apps with your healthiest active certificate or Free Apple ID,
    preserving bundle IDs, tweaks, and entitlements.
    """)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            Task { await performSelfHeal() }
                        } label: {
                            if isSelfHealing {
                                ProgressView()
                            } else {
                                Text("Renew")
                                    .font(.subheadline.weight(.semibold))
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .disabled(isSelfHealing)
                    }
                    .padding(.vertical, 4)
                }
            }

            Section {
                if filteredApps.isEmpty {
                    StatusCardView(
                        title: "Library is empty",
                        detail: "Import an .ipa archive or download apps from Discover to sign, clone, slim, "
                            + "and inject tweaks."
                    )
                } else {
                    ForEach(filteredApps) { app in
                        LibraryAppRow(
                            app: app,
                            availableUpdateVersion: availableUpdate(for: app),
                            certificateRevoked: isSignedCertificateRevoked(for: app),
                            onSignTap: { appToSign = app },
                            onCloneTap: { appToClone = app },
                            onFastRenewTap: { profileRenewalApp = app }
                        )
                        .swipeActions(edge: .leading) {
                            if let update = availableUpdatePackage(for: app), let url = update.downloadURL {
                                Button {
                                    _ = container.downloads.enqueue(name: app.name, from: url)
                                } label: {
                                    Label("Update", systemImage: "arrow.down.circle")
                                }
                                .tint(.green)
                            }
                            if app.originKind == "signed" && app.signedViaAppleID {
                                Button {
                                    profileRenewalApp = app
                                } label: {
                                    Label("Renew", systemImage: "arrow.clockwise")
                                }
                                .tint(.orange)
                            }
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                deleteLibraryApp(app)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            Button {
                                appToSign = app
                            } label: {
                                Label("Sign", systemImage: "signature")
                            }
                            .tint(.blue)
                        }
                    }
                }
            }
        }
        .navigationTitle("Library")
        .searchable(text: $searchText, prompt: "Search downloaded, imported, or signed apps")
        .fileImporter(
            isPresented: $showingIPAPicker,
            allowedContentTypes: [UTType(filenameExtension: "ipa") ?? .data, .archive, .data],
            allowsMultipleSelection: false
        ) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            importIPA(from: url)
        }
        .sheet(item: $appToSign) { targetApp in
            SigningSheetView(app: targetApp, container: container)
        }
        .sheet(item: $appToClone) { targetApp in
            BatchCloneSheet(app: targetApp, existingApps: apps, container: container)
        }
        .sheet(item: $profileRenewalApp) { targetApp in
            ProfileRenewalSheet(app: targetApp, container: container)
        }
        .task {
            ingestCompletedDownloads()
        }
        .onChange(of: container.downloads.downloads) { _, _ in
            ingestCompletedDownloads()
        }
        .alert("Library", isPresented: Binding(
            get: { statusMessage != nil },
            set: { if !$0 { statusMessage = nil } }
        )) {
            Button("OK", role: .cancel) { statusMessage = nil }
        } message: {
            Text(statusMessage ?? "")
        }
    }

    private func availableUpdate(for app: StoredLibraryApp) -> String? {
        availableUpdatePackage(for: app)?.version
    }

    private func availableUpdatePackage(for app: StoredLibraryApp) -> StoredDiscoverApp? {
        let baseBundleID = app.bundleIdentifier.components(separatedBy: ".clone.").first ?? app.bundleIdentifier
        return discoverApps.first { candidate in
            candidate.bundleIdentifier == baseBundleID
                && PreSignValidator.compareVersions(app.version, isLessThan: candidate.version)
        }
    }

    private func isSignedCertificateRevoked(for app: StoredLibraryApp) -> Bool {
        guard let certID = app.signedCertificateID,
              let cert = certificates.first(where: { $0.id == certID }) else {
            return false
        }
        return !cert.revocationStatus.isUsableForSigning
    }
}
