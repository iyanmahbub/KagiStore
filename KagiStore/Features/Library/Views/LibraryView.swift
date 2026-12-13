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
    @Query(sort: \StoredDiscoverApp.updatedAt, order: .reverse) var discoverApps: [StoredDiscoverApp]
    @Query(sort: \StoredCertificate.importedAt, order: .reverse) var certificates: [StoredCertificate]
    @Query(sort: \StoredAppleIDAccount.updatedAt, order: .reverse) var appleIDAccounts: [StoredAppleIDAccount]
    @Query(sort: \StoredTweak.name) var tweaks: [StoredTweak]
    @AppStorage("deviceUDID") var deviceUDID = ""

    @State var selectedMode: LibraryMode = .apps
    @State var selectedFilter: LibraryBucket = .all
    @State var searchText = ""
    @State var showingIPAPicker = false
    @State var showingCertificateBundleImport = false
    @State var pendingCertificateBundleURL: URL?
    @State var showingURLPrompt = false
    @State var downloadURLText = ""
    @State var shareItems: [URL] = []
    @State var showingShareSheet = false
    @State var showingFilesConsole = false

    @State var sortByName = false
    @State var appToSign: StoredLibraryApp?
    @State var appToClone: StoredLibraryApp?
    @State var appToJIT: StoredLibraryApp?
    @State var profileRenewalApp: StoredLibraryApp?
    @AppStorage("floatingActionDestination")
    private var floatingActionRawValue = FloatingActionDestination.search.rawValue
    @State var isSelfHealing = false
    @State var statusMessage: String?
    @State var activeImports: [LibraryImportController] = []

    enum LibraryMode: String, CaseIterable, Identifiable {
        case apps = "Apps"
        case files = "Files"
        case containers = "Containers"
        var id: String { rawValue }
    }

    enum LibraryBucket: String, CaseIterable, Identifiable {
        case all = "All"
        case signed = "Signed"
        case imported = "Imported"
        case container = "Container"
        case updates = "Updates"
        var id: String { rawValue }
    }

    var filteredApps: [StoredLibraryApp] {
        apps.filter { app in
            let matchesBucket: Bool
            switch selectedFilter {
            case .all: matchesBucket = true
            case .signed: matchesBucket = app.originKind == "signed"
            case .imported: matchesBucket = app.originKind == "imported"
            case .container: matchesBucket = false
            case .updates: matchesBucket = availableUpdatePackage(for: app) != nil
            }
            let matchesSearch = searchText.isEmpty
                || app.name.localizedCaseInsensitiveContains(searchText)
                || app.bundleIdentifier.localizedCaseInsensitiveContains(searchText)
            return matchesBucket && matchesSearch
        }
    }

    var orderedApps: [StoredLibraryApp] {
        filteredApps.sorted { lhs, rhs in
            if sortByName {
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
            return lhs.addedAt > rhs.addedAt
        }
    }

    private var searchPrompt: String {
        switch selectedMode {
        case .apps: "Search apps"
        case .files: "Search files"
        case .containers: "Search containers"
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
        VStack(spacing: 0) {
            Picker("Library view", selection: $selectedMode) {
                ForEach(LibraryMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.top, 8)
            .padding(.bottom, 6)

            switch selectedMode {
            case .apps:
                appsContent
            case .files:
                LibraryFilesBrowserView(container: container, searchText: searchText)
            case .containers:
                VirtualContainerListView(container: container, searchText: searchText)
            }
        }
        .background(AppTheme.backgroundGradient.ignoresSafeArea())
        .navigationTitle("Library")
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: $searchText, prompt: searchPrompt)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                HStack(spacing: 2) {
                    LibraryToolbarIconButton(symbol: "arrow.down.to.line", label: "Download URL") {
                        showingURLPrompt = true
                    }
                    LibraryToolbarIconButton(symbol: "square.and.arrow.down", label: "Import File") {
                        showingIPAPicker = true
                    }
                    LibraryToolbarIconButton(symbol: "slider.horizontal.3", label: "Studio") {
                        container.tabs.studioPresented = true
                    }
                }
                .padding(3)
                .background(LibraryToolbarCapsuleSurface())
            }
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 2) {
                    Menu {
                        Button(
                            sortByName ? "Sort by Recently Added" : "Sort by Name",
                            systemImage: "arrow.up.arrow.down"
                        ) {
                            sortByName.toggle()
                        }
                        ForEach(LibraryBucket.allCases) { bucket in
                            Button {
                                selectedMode = .apps
                                selectedFilter = bucket
                            } label: {
                                if selectedFilter == bucket {
                                    Label(bucket.rawValue, systemImage: "checkmark")
                                } else {
                                    Text(bucket.rawValue)
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                            .frame(width: 34, height: 34)
                    }
                    .accessibilityLabel("Sort and filter Library")
                    Menu {
                        Button("App Containers", systemImage: "shippingbox") { selectedMode = .containers }
                        Button("LAN / WebDAV Transfer", systemImage: "wifi.router") { showingFilesConsole = true }
                        Button("Downloads", systemImage: "arrow.down.circle") {
                            container.tabs.downloadsPresented = true
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .frame(width: 34, height: 34)
                    }
                    .accessibilityLabel("More Library actions")
                    .accessibilityIdentifier("library.more-actions")
                    if floatingActionRawValue != FloatingActionDestination.settings.rawValue {
                        ProfileAvatarButton {
                            container.tabs.settingsPresented = true
                        }
                        .padding(2)
                    }
                }
                .padding(3)
                .background(LibraryToolbarCapsuleSurface())
            }
        }
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarBackground(.bar, for: .navigationBar)
        .fileImporter(
            isPresented: $showingIPAPicker,
            allowedContentTypes: [
                UTType(filenameExtension: "ipa") ?? .data,
                UTType(filenameExtension: "tipa") ?? .data,
                .archive,
                .data
            ],
            allowsMultipleSelection: false
        ) { result in
            guard case .success(let urls) = result, let url = urls.first else { return }
            importSelectedFile(from: url)
        }
        .alert("Download from URL", isPresented: $showingURLPrompt) {
            TextField("https://example.com/app.ipa", text: $downloadURLText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Cancel", role: .cancel) { downloadURLText = "" }
            Button("Download", action: downloadFromURL)
                .disabled(URL(string: downloadURLText)?.scheme?.lowercased() != "https")
        } message: {
            Text("Paste an HTTPS link to an app archive. The file will appear in your Library downloads.")
        }
        .sheet(item: $appToSign) { targetApp in
            SigningSheetView(app: targetApp, container: container)
        }
        .sheet(item: $appToClone) { targetApp in
            BatchCloneSheet(app: targetApp, existingApps: apps, container: container)
        }
        .sheet(item: $appToJIT) { targetApp in
            LibraryJITQuickActionSheet(app: targetApp, container: container)
        }
        .sheet(item: $profileRenewalApp) { targetApp in
            ProfileRenewalSheet(app: targetApp, container: container)
        }
        .sheet(isPresented: $showingCertificateBundleImport, onDismiss: cleanupPendingCertificateBundle) {
            ImportCertificateSheet(
                container: container,
                startsWithZIPImport: true,
                initialArchiveURL: pendingCertificateBundleURL
            )
        }
        .sheet(isPresented: $showingShareSheet) {
            LibraryActivitySheet(items: shareItems)
        }
        .sheet(isPresented: $showingFilesConsole) {
            NavigationStack {
                FilesView(container: container)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Done") { showingFilesConsole = false }
                        }
                    }
            }
        }
        .task {
            ingestCompletedDownloads()
            ingestTransferredIPAs()
        }
        .onAppear(perform: consumeLibraryImportRequest)
        .onChange(of: showingFilesConsole) { wasShowing, isShowing in
            if wasShowing && !isShowing { ingestTransferredIPAs() }
        }
        .onChange(of: container.tabs.libraryImportRequested) { _, isRequested in
            if isRequested { consumeLibraryImportRequest() }
        }
        .onChange(of: container.downloads.downloads) { _, _ in ingestCompletedDownloads() }
        .alert("Library", isPresented: Binding(
            get: { statusMessage != nil },
            set: { if !$0 { statusMessage = nil } }
        )) {
            Button("OK", role: .cancel) { statusMessage = nil }
        } message: {
            Text(statusMessage ?? "")
        }
    }

    private func consumeLibraryImportRequest() {
        guard container.tabs.consumeLibraryImportRequest() else { return }
        selectedMode = .apps
        showingIPAPicker = true
    }
}
