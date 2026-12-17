// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiFoundation
import KagiStoreNetwork
import Signing
import Storage
import SwiftUI

extension LibraryView {
    private var filteredLiveContainerGuests: [LibraryContainerGuest] {
        liveContainerGuests.filter { entry in
            let matchesSearch = searchText.isEmpty
                || entry.guest.name.localizedCaseInsensitiveContains(searchText)
                || entry.guest.bundleIdentifier.localizedCaseInsensitiveContains(searchText)
                || entry.profile.name.localizedCaseInsensitiveContains(searchText)
            return matchesSearch && (!onlyReadyContainerGuests || entry.guest.isReady)
        }
    }

    var appsContent: some View {
        List {
            TabBarScrollMarker()
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            LibraryOverviewCard(
                appCount: apps.count,
                installedCount: apps.filter { $0.originKind == "signed" }.count,
                archivedCount: apps.filter { $0.deactivatedDataArchiveURL != nil }.count,
                containerCount: liveContainerGuests.count,
                importedCount: apps.filter { $0.originKind == "imported" }.count,
                updateCount: availableUpdateCount,
                selection: $selectedFilter
            )
            ForEach(activeImports) { importJob in
                LibraryImportProgressRow(controller: importJob)
                    .listRowBackground(Color.clear)
            }
            if selectedFilter == .containers {
                Section {
                    NavigationLink {
                        VirtualContainerListView(container: container)
                    } label: {
                        Label("Manage App Containers", systemImage: "shippingbox")
                    }
                    Text("Container-installed apps are isolated from your signed and imported library.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Containers")
                }
            }
            if selectedFilter == .containers || (selectedFilter == .all && !liveContainerGuests.isEmpty) {
                Section {
                    if filteredLiveContainerGuests.isEmpty {
                        if !searchText.isEmpty {
                            ContentUnavailableView.search(text: searchText)
                        } else if onlyReadyContainerGuests, !liveContainerGuests.isEmpty {
                            ContentUnavailableView(
                                "No ready guests",
                                systemImage: "checkmark.seal",
                                description: Text("No container guests are currently ready to launch.")
                            )
                        } else {
                            Text("No container guests are available.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        ForEach(filteredLiveContainerGuests) { guest in
                            LiveContainerGuestRow(entry: guest, container: container)
                        }
                    }
                } header: {
                    Text("In LiveContainer")
                }
            }
            if selectedFilter != .containers, !affectedSignedApps.isEmpty {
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
            if selectedFilter != .containers {
                Section {
                    if orderedApps.isEmpty {
                        StatusCardView(
                            title: apps.isEmpty
                                ? "Library is empty"
                                : (searchText.isEmpty ? "No \(selectedFilter.rawValue.lowercased()) apps" : "No matching apps"),
                            detail: "Import an .ipa archive or download apps from Discover to sign, clone, "
                                + "and inject tweaks."
                        )
                    } else {
                        ForEach(orderedApps) { app in
                            LibraryAppRow(
                                app: app,
                                availableUpdateVersion: availableUpdate(for: app),
                                certificateRevoked: isSignedCertificateRevoked(for: app),
                                certificateOCSPStatus: certificateOCSPStatus(for: app),
                                hasAssignedJITScript: assignedJITBundleIdentifiers.contains(app.bundleIdentifier),
                                onJITTap: { launchAssignedJIT(for: app) },
                                onSignTap: {
                                    SigningSheetPresentationTrace.record("tap-trigger", appID: app.id)
                                    signAndInstallOnOpen = false
                                    appToSign = app
                                },
                                onSignAndInstallTap: {
                                    SigningSheetPresentationTrace.record("tap-trigger", appID: app.id)
                                    signAndInstallOnOpen = true
                                    appToSign = app
                                },
                                onUpdateTap: { Task { await installPendingUpdate(for: app) } },
                                onQueueUpdateTap: { queueAvailableUpdate(for: app) },
                                onRemovePendingUpdateTap: { removePendingUpdate(for: app) },
                                onCloneTap: { appToClone = app },
                                onFastRenewTap: { profileRenewalApp = app },
                                onExportTap: { prepareIPAExport(for: app) },
                                onDeactivateDataTap: {
                                    do {
                                        statusMessage = try container.deactivateLibraryData(for: app, in: modelContext)
                                    } catch {
                                        statusMessage = "Could not archive app data: \(error.localizedDescription)"
                                    }
                                },
                                onActivateDataTap: {
                                    do {
                                        statusMessage = try container.activateLibraryData(for: app, in: modelContext)
                                    } catch {
                                        statusMessage = "Could not restore app data: \(error.localizedDescription)"
                                    }
                                }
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
                                if let update = availableUpdatePackage(for: app), update.downloadURL != nil {
                                    Button {
                                        queueAvailableUpdate(for: app)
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
                                    Label(
                                        app.originKind == "signed" ? "Export Signed IPA" : "Export IPA",
                                        systemImage: "square.and.arrow.up"
                                    )
                                }
                                .tint(.indigo)
                                Button {
                                    appToJIT = app
                                } label: {
                                    Label("JIT", systemImage: "bolt.fill")
                                }
                                .tint(.purple)
                                Button(role: .destructive) {
                                    appToDelete = app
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
        .confirmationDialog(
            appToDelete?.originKind == "signed" ? "Delete app and renewal source?" : "Delete Library app?",
            isPresented: Binding(
                get: { appToDelete != nil },
                set: { if !$0 { appToDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let appToDelete { deleteLibraryApp(appToDelete) }
                appToDelete = nil
            }
            Button("Cancel", role: .cancel) { appToDelete = nil }
        } message: {
            if appToDelete?.originKind == "signed" {
                Text("Deleting this signed app removes its Library record and retained signing files. The retained source bundle may be required for future in-place certificate renewal; export or keep a separate copy before continuing.")
            } else {
                Text("This removes the app from your Library.")
            }
        }
    }

    private func exportArchive(for app: StoredLibraryApp) {
        guard let archiveURL = app.resolvedArchiveURL,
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
            candidate.bundleIdentifier.caseInsensitiveCompare(baseBundleID) == .orderedSame
                && PreSignValidator.compareVersions(app.version, isLessThan: candidate.version)
        }
    }

    func hasPendingOrAvailableUpdate(for app: StoredLibraryApp) -> Bool {
        app.hasPendingUpdate || availableUpdatePackage(for: app) != nil
    }

    func queueAvailableUpdate(for app: StoredLibraryApp) {
        guard !app.hasPendingUpdate, let update = availableUpdatePackage(for: app) else {
            statusMessage = "No downloadable update is currently available for \(app.name)."
            return
        }
        guard update.requiresPatreon != true else {
            statusMessage = "This update requires creator support. Review its support details in Discover before downloading."
            return
        }
        guard let downloadURL = update.downloadURL,
              downloadURL.scheme?.lowercased() == "https",
              downloadURL.host != nil,
              !downloadURL.isFileURL else {
            statusMessage = "This update does not have a valid HTTPS download URL."
            return
        }
        if update.sha256 != nil, DownloadIntegrity.normalizedSHA256(update.sha256) == nil {
            statusMessage = "This update published an invalid SHA-256 checksum and was not queued."
            return
        }
        _ = container.downloads.enqueue(
            name: update.name,
            from: downloadURL,
            iconURL: update.iconURL,
            expectedBytes: update.fileSizeBytes,
            expectedSHA256: update.sha256
        )
        statusMessage = update.sha256 == nil
            ? "Version \(update.version) was added to Downloads. The source did not publish a SHA-256 checksum."
            : "Version \(update.version) was added to Downloads with SHA-256 verification."
    }

    func certificateOCSPStatus(for app: StoredLibraryApp) -> RevocationStatus {
        signingCertificate(for: app)?.revocationStatus ?? .unknown
    }

    private func isSignedCertificateRevoked(for app: StoredLibraryApp) -> Bool {
        guard let certificate = signingCertificate(for: app) else { return false }
        return !certificate.revocationStatus.isUsableForSigning
    }

    private func signingCertificate(for app: StoredLibraryApp) -> StoredCertificate? {
        app.signedCertificateID.flatMap { id in certificates.first { $0.id == id } }
            ?? app.signingIdentityName.flatMap { name in
                certificates.first { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
            }
    }
}
