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
    @AppStorage("activeCertificateIdentityID") private var activeCertificateIdentityID = ""
    @AppStorage(AppTheme.preferredImportActionStorageKey)
    var preferredImportActionRawValue = ThemeVisualProfile.PreferredImportAction.browseFiles.rawValue

    @State var selectedMode: LibraryMode = .apps
    @State var selectedFilter: LibraryBucket = .all
    @State var searchText = ""
    @State var onlyReadyContainerGuests = false
    @State var showingCertificateBundleImport = false
    @State var pendingCertificateBundleURL: URL?
    @State var showingURLPrompt = false
    @State var downloadURLText = ""
    @State var shareItems: [URL] = []
    @State var showingShareSheet = false
    @State var showingFilesConsole = false
    @State var showingIPAExporter = false
    @State var ipaExportDocument = ExportedIPADocument(sourceURL: URL(fileURLWithPath: "/"))
    @State var ipaExportFilename = "SignedApp.ipa"

    @State var sortByName = false
    @State var appToSign: StoredLibraryApp?
    @State var appToDelete: StoredLibraryApp?
    @State var signAndInstallOnOpen = false
    @State var appToClone: StoredLibraryApp?
    @State var appToJIT: StoredLibraryApp?
    @State var profileRenewalApp: StoredLibraryApp?
    @State var isSelfHealing = false
    @State var isCleaningLibrarySpace = false
    @State var liveContainerGuests: [LibraryContainerGuest] = []
    @State var assignedJITBundleIdentifiers: Set<String> = []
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
        case installed = "Installed"
        case archived = "Archived"
        case containers = "Containers"
        case signed = "Signed"
        case imported = "Imported"
        case updates = "Updates"

        var id: String { rawValue }
    }

    var filteredApps: [StoredLibraryApp] {
        apps.filter { app in
            let matchesBucket: Bool
            switch selectedFilter {
            case .all: matchesBucket = true
            case .installed, .signed: matchesBucket = app.originKind == "signed"
            case .archived: matchesBucket = app.deactivatedDataArchiveURL != nil
            case .containers: matchesBucket = false
            case .imported: matchesBucket = app.originKind == "imported"
            case .updates: matchesBucket = hasPendingOrAvailableUpdate(for: app)
            }
            let matchesSearch = searchText.isEmpty
                || app.name.localizedCaseInsensitiveContains(searchText)
                || app.bundleIdentifier.localizedCaseInsensitiveContains(searchText)
                || app.version.localizedCaseInsensitiveContains(searchText)
                || (app.signingIdentityName?.localizedCaseInsensitiveContains(searchText) ?? false)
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

    private var activeCertificate: StoredCertificate? {
        if let id = UUID(uuidString: activeCertificateIdentityID),
           let selected = certificates.first(where: { $0.id == id }) { return selected }
        return certificates.first(where: { $0.ocspStatusRaw == "valid" }) ?? certificates.first
    }

    private var searchPrompt: String {
        switch selectedMode {
        case .apps: "Search apps"
        case .files: "Search files"
        case .containers: "Search containers"
        }
    }

    private var searchAndFilterBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField(searchPrompt, text: $searchText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 42)
            .background(Color(uiColor: .tertiarySystemGroupedBackground), in: Capsule())

            Menu {
                if selectedMode == .apps {
                    Button(sortByName ? "Sort by Recently Added" : "Sort by Name", systemImage: "arrow.up.arrow.down") {
                        sortByName.toggle()
                    }
                    Divider()
                    ForEach(LibraryBucket.allCases) { bucket in
                        Button {
                            selectedFilter = bucket
                        } label: {
                            if selectedFilter == bucket {
                                Label(bucket.rawValue, systemImage: "checkmark")
                            } else {
                                Text(bucket.rawValue)
                            }
                        }
                    }
                } else {
                    Button {
                        onlyReadyContainerGuests.toggle()
                    } label: {
                        if onlyReadyContainerGuests {
                            Label("Ready guests only", systemImage: "checkmark")
                        } else {
                            Text("All guests")
                        }
                    }
                }
            } label: {
                Image(systemName: "line.3.horizontal.decrease")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 42, height: 42)
                    .background(Color(uiColor: .tertiarySystemGroupedBackground), in: Circle())
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
            }
            .accessibilityLabel("Filter Library")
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

    private var modePicker: some View {
        HStack(spacing: 4) {
            ForEach(LibraryMode.allCases) { mode in
                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        selectedMode = mode
                        searchText = ""
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: symbol(for: mode))
                            .font(.system(size: 13, weight: .semibold))
                        Text(mode.rawValue)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(selectedMode == mode ? Color.primary : Color.secondary)
                    .frame(maxWidth: .infinity, minHeight: 38)
                    .background {
                        if selectedMode == mode {
                            Capsule().fill(Color(uiColor: .secondarySystemGroupedBackground))
                                .shadow(color: .black.opacity(0.08), radius: 3, y: 1)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(mode.rawValue)
                .accessibilityAddTraits(selectedMode == mode ? .isSelected : [])
                .accessibilityIdentifier("library-mode.\(mode.id.lowercased())")
            }
        }
        .padding(4)
        .background(Color(uiColor: .tertiarySystemGroupedBackground).opacity(0.82), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.06), lineWidth: 1))
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    private func symbol(for mode: LibraryMode) -> String {
        switch mode {
        case .apps: "square.grid.2x2.fill"
        case .files: "folder.fill"
        case .containers: "shippingbox.fill"
        }
    }

    @ViewBuilder
    private var activeCertificateBanner: some View {
        Button {
            container.tabs.settingsPresented = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(AppTheme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Active Certificate")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text(activeCertificate?.name ?? "No certificate selected")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if let activeCertificate {
                    OCSPBadgePill(status: activeCertificate.revocationStatus)
                } else {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 10)
            .crystalSurface(cornerRadius: 15, tint: AppTheme.accent)
            .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens certificate and signing settings.")
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
    }

    @ViewBuilder
    private var libraryModeContent: some View {
        if selectedMode != .files {
            searchAndFilterBar
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 8)
        }
        switch selectedMode {
        case .apps:
            appsContent
        case .files:
            LibraryFilesBrowserView(container: container, searchText: searchText)
        case .containers:
            VirtualContainerListView(
                container: container,
                searchText: searchText,
                onlyReady: onlyReadyContainerGuests
            )
        }
    }

    @ToolbarContentBuilder
    private var libraryToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Menu {
                Section {
                    Button("Browse Files", systemImage: "folder") {
                        presentLibraryFilePicker()
                    }
                    Button("Download from URL", systemImage: "link") {
                        showingURLPrompt = true
                    }
                    Button("Wi-Fi / WebDAV Transfer", systemImage: "wifi.router") {
                        showingFilesConsole = true
                    }
                } header: {
                    Text("Import")
                }
                Section {
                    ForEach(ThemeVisualProfile.PreferredImportAction.allCases) { action in
                        Button {
                            preferredImportActionRawValue = action.rawValue
                        } label: {
                            Label(
                                action.title,
                                systemImage: preferredImportActionRawValue == action.rawValue
                                    ? "checkmark.circle.fill" : "circle"
                            )
                        }
                    }
                    Button {
                        performPreferredImportAction()
                    } label: {
                        Label("Run Preferred Action", systemImage: "plus.circle")
                    }
                } header: {
                    Text("Preferred + Action")
                }
                Section {
                    Button("App Containers", systemImage: "shippingbox") { selectedMode = .containers }
                    Button("Downloads", systemImage: "arrow.down.circle") {
                        container.tabs.downloadsPresented = true
                    }
                    Button("Signing Studio", systemImage: "slider.horizontal.3") {
                        container.tabs.studioPresented = true
                    }
                    Button("Free Up Space", systemImage: "sparkles") {
                        freeUpLibrarySpace()
                    }
                    .disabled(isCleaningLibrarySpace || !FreeSpaceCleanupPolicy.mayRun(
                        activeSigningOperationCount: activeSigningJobCount
                    ))
                } header: {
                    Text("Library Tools")
                }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 36, height: 36)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .accessibilityLabel("Import")
            .accessibilityHint("Opens Library import actions and tools.")
        }
        ToolbarItem(placement: .topBarTrailing) {
            ProfileAvatarButton {
                container.tabs.settingsPresented = true
            }
        }
    }

    var body: some View {
        let content = libraryScaffold
        let navigated = applyLibraryNavigation(to: content)
        let exported = applyLibraryExporters(to: navigated)
        let presented = applyLibrarySheets(to: exported)
        let observed = applyLibraryLifecycle(to: presented)
        return applyLibraryStatusAlert(to: observed)
    }

    private var libraryScaffold: some View {
        VStack(spacing: 0) {
            modePicker
            activeCertificateBanner
            libraryModeContent
        }
        .background {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(uiColor: .secondarySystemGroupedBackground).opacity(0.72))
                .overlay {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                }
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
        .background { AppTheme.canvasBackground.ignoresSafeArea() }
    }

    private func applyLibraryNavigation<Content: View>(to content: Content) -> some View {
        content
            .navigationTitle("Library")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { libraryToolbar }
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarBackground(.bar, for: .navigationBar)
    }

    private func applyLibraryExporters<Content: View>(to content: Content) -> some View {
        content
            .fileExporter(
                isPresented: $showingIPAExporter,
                document: ipaExportDocument,
                contentType: UTType(filenameExtension: "ipa") ?? .data,
                defaultFilename: ipaExportFilename
            ) { result in
                if case .failure(let error) = result {
                    statusMessage = "Could not export IPA: \(error.localizedDescription)"
                }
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
    }

    private func applyLibrarySheets<Content: View>(to content: Content) -> some View {
        content
            .sheet(item: $appToSign, onDismiss: { signAndInstallOnOpen = false }) { targetApp in
                SigningSheetView(
                    app: targetApp,
                    container: container,
                    startsWithInstall: signAndInstallOnOpen
                )
            }
            .sheet(item: $appToClone) { targetApp in
                BatchCloneSheet(app: targetApp, existingApps: apps, container: container)
            }
            .sheet(item: $appToJIT, onDismiss: {
                Task { await refreshAssignedJITScripts() }
            }) { targetApp in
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
    }

    private func applyLibraryLifecycle<Content: View>(to content: Content) -> some View {
        content
            .task {
                refreshLiveContainerGuests()
                await refreshAssignedJITScripts()
                ingestCompletedDownloads()
                ingestTransferredIPAs()
            }
            .onAppear {
                refreshLiveContainerGuests()
                consumeLibraryImportRequest()
                consumeDownloadCopiedLinkRequest()
                consumeSignLatestIPARequest()
            }
            .onChange(of: showingFilesConsole) { wasShowing, isShowing in
                if wasShowing && !isShowing { ingestTransferredIPAs() }
            }
            .onChange(of: container.tabs.libraryImportRequested) { _, isRequested in
                if isRequested { consumeLibraryImportRequest() }
            }
            .onChange(of: container.tabs.libraryDownloadCopiedLinkRequested) { _, isRequested in
                if isRequested { consumeDownloadCopiedLinkRequest() }
            }
            .onChange(of: container.tabs.librarySignLatestIPARequested) { _, isRequested in
                if isRequested { consumeSignLatestIPARequest() }
            }
            .onChange(of: container.downloads.downloads) { _, _ in ingestCompletedDownloads() }
            .onChange(of: apps.map(\.bundleIdentifier)) { _, _ in
                Task { await refreshAssignedJITScripts() }
            }
    }

    private func applyLibraryStatusAlert<Content: View>(to content: Content) -> some View {
        content.alert("Library", isPresented: Binding(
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
        presentLibraryFilePicker()
    }

    private func consumeDownloadCopiedLinkRequest() {
        guard container.tabs.consumeDownloadCopiedLinkRequest() else { return }
        let copiedValue = UIPasteboard.general.url?.absoluteString ?? UIPasteboard.general.string ?? ""
        guard !copiedValue.isEmpty else {
            statusMessage = "Copy an HTTPS IPA link before using Download Copied Link."
            return
        }
        downloadURLText = copiedValue
        showingURLPrompt = true
    }

    private func consumeSignLatestIPARequest() {
        guard container.tabs.consumeSignLatestIPARequest() else { return }
        selectedMode = .apps
        guard let latestImportedApp = apps.first(where: {
            ["imported", "downloaded"].contains($0.originKind)
                && !$0.isFairPlayEncrypted
                && $0.resolvedArchiveURL.map { FileManager.default.fileExists(atPath: $0.path) } == true
        }) else {
            statusMessage = "Import an unencrypted IPA before using Sign Latest IPA."
            return
        }
        signAndInstallOnOpen = false
        appToSign = latestImportedApp
    }
}
