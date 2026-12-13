// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Signing
import Storage
import SwiftUI

extension LibraryView {
    var appsContent: some View {
        List {
            TabBarScrollMarker()
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            LibraryOverviewCard(
                appCount: apps.count,
                signedCount: apps.filter { $0.originKind == "signed" }.count,
                importedCount: apps.filter { $0.originKind == "imported" }.count
            )
            categoryFilterBar
            ForEach(activeImports) { importJob in
                LibraryImportProgressRow(controller: importJob)
                    .listRowBackground(Color.clear)
            }
            if selectedFilter == .container {
                Section {
                    NavigationLink {
                        VirtualContainerListView(container: container)
                    } label: {
                        Label("Manage App Containers", systemImage: "shippingbox")
                    }
                    Text("Container-installed apps are isolated from your signed and imported library.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            if selectedFilter != .container, !affectedSignedApps.isEmpty {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: "bolt.heart.fill")
                            .font(.title2)
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Certificate Renewal Available (\(affectedSignedApps.count))")
                                .font(.headline)
                            Text("Renew eligible apps while preserving bundle IDs, tweaks, and entitlements.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Button {
                            Task { await performSelfHeal() }
                        } label: {
                            if isSelfHealing {
                                ProgressView()
                            } else {
                                Text("Renew").font(.subheadline.weight(.semibold))
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .disabled(isSelfHealing)
                    }
                    .padding(.vertical, 4)
                }
            }
            if selectedFilter != .container {
                Section {
                    if orderedApps.isEmpty {
                        StatusCardView(
                            title: searchText.isEmpty ? "Library is empty" : "No matching apps",
                            detail: "Import an .ipa archive or download apps from Discover to sign, clone, "
                                + "and inject tweaks."
                        )
                    } else {
                        ForEach(orderedApps) { app in
                            LibraryAppRow(
                                app: app,
                                availableUpdateVersion: availableUpdate(for: app),
                                certificateRevoked: isSignedCertificateRevoked(for: app),
                                onSignTap: { appToSign = app },
                                onCloneTap: { appToClone = app },
                                onFastRenewTap: { profileRenewalApp = app }
                            )
                            .listRowBackground(Color.clear)
                            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                if app.originKind == "signed" && app.signedViaAppleID {
                                    Button {
                                        profileRenewalApp = app
                                    } label: {
                                        Label("2s Refresh", systemImage: "bolt.clock")
                                    }
                                    .tint(.orange)
                                }
                                if let update = availableUpdatePackage(for: app), let url = update.downloadURL {
                                    Button {
                                        _ = container.downloads.enqueue(name: app.name, from: url)
                                    } label: {
                                        Label("Update", systemImage: "arrow.down.circle")
                                    }
                                    .tint(.green)
                                }
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button {
                                    appToClone = app
                                } label: {
                                    Label("Clone 1–20", systemImage: "plus.square.on.square")
                                }
                                .tint(.blue)
                                Button {
                                    exportArchive(for: app)
                                } label: {
                                    Label("Export", systemImage: "square.and.arrow.up")
                                }
                                .tint(.indigo)
                                Button {
                                    appToJIT = app
                                } label: {
                                    Label("JIT", systemImage: "bolt.fill")
                                }
                                .tint(.purple)
                                Button(role: .destructive) {
                                    deleteLibraryApp(app)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .tracksTabBarScroll(for: .library)
    }

    private var categoryFilterBar: some View {
        LibraryCategoryFilterBar(selection: $selectedFilter)
    }

    private func exportArchive(for app: StoredLibraryApp) {
        guard let archiveURL = app.archiveURL ?? app.originalArchiveURL,
              FileManager.default.fileExists(atPath: archiveURL.path) else {
            statusMessage = "The app archive is no longer available."
            return
        }
        shareItems = [archiveURL]
        showingShareSheet = true
    }

    func downloadFromURL() {
        let value = downloadURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: value), url.scheme?.lowercased() == "https", url.host != nil else {
            statusMessage = "Enter a valid HTTPS archive URL."
            return
        }
        container.downloads.enqueue(name: url.deletingPathExtension().lastPathComponent, from: url)
        downloadURLText = ""
    }

    private func availableUpdate(for app: StoredLibraryApp) -> String? {
        availableUpdatePackage(for: app)?.version
    }

    func availableUpdatePackage(for app: StoredLibraryApp) -> StoredDiscoverApp? {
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
