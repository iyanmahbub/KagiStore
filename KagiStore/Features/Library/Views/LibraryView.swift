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
    @Environment(\.appReduceMotionEnabled) private var reduceMotion
    @Query(sort: \StoredLibraryApp.addedAt, order: .reverse) var apps: [StoredLibraryApp]
    @Query(sort: \StoredDiscoverApp.updatedAt, order: .reverse) var discoverApps: [StoredDiscoverApp]
    @Query(sort: \StoredCertificate.importedAt, order: .reverse) var certificates: [StoredCertificate]
    @Query(sort: \StoredAppleIDAccount.updatedAt, order: .reverse) var appleIDAccounts: [StoredAppleIDAccount]
    @Query(sort: \StoredTweak.name) var tweaks: [StoredTweak]
    @AppStorage("deviceUDID") var deviceUDID = ""
    @AppStorage("activeCertificateIdentityID") private var activeCertificateIdentityID = ""
    @AppStorage("activeVaultIdentityID") private var activeVaultIdentityID = ""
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
    @State var cachedFilteredApps: [StoredLibraryApp] = []
    @State var cachedOrderedApps: [StoredLibraryApp] = []
    @State var cachedAffectedSignedApps: [StoredLibraryApp] = []
    @State var availableArchiveAppIDs: Set<UUID> = []
    @State var availableUpdateCount = 0
    @State var statusMessage: String?
    @State var activeImports: [LibraryImportController] = []

    enum LibraryMode: String, CaseIterable, Identifiable {
        case apps = "Apps"
        case files = "Files"
        case containers = "Containers"
        var id: String { rawValue }
    }

    enum LibraryBucket: String, CaseIterable, Identifiable, Sendable {
        case all = "All"
        case installed = "Installed"
        case archived = "Archived"
        case containers = "Containers"
        case signed = "Signed"
        case imported = "Imported"
        case updates = "Updates"

        var id: String { rawValue }
    }

    var filteredApps: [StoredLibraryApp] { cachedFilteredApps }

    var orderedApps: [StoredLibraryApp] { cachedOrderedApps }

    private var activeCertificate: StoredCertificate? {
        if let id = UUID(uuidString: activeCertificateIdentityID),
           let selected = certificates.first(where: { $0.id == id }) { return selected }
        return certificates.first(where: { $0.ocspStatusRaw == "valid" }) ?? certificates.first
    }

    private var activeAppleIDAccount: StoredAppleIDAccount? {
        guard activeVaultIdentityID.hasPrefix("apple-id:"),
              let id = UUID(uuidString: String(activeVaultIdentityID.dropFirst("apple-id:".count))) else {
            return nil
        }
        return appleIDAccounts.first { $0.id == id }
    }

    private var activeSigningIdentityName: String {
        activeAppleIDAccount?.appleIDEmail ?? activeCertificate?.name ?? "No signing identity selected"
    }

    private var activeSigningIdentityKind: String {
        activeAppleIDAccount == nil ? "Active Certificate" : "Active Apple ID"
    }

    private func isActive(_ certificate: StoredCertificate) -> Bool {
        activeVaultIdentityID == "certificate:\(certificate.id.uuidString)"
            || (activeVaultIdentityID.isEmpty && activeCertificate?.id == certificate.id)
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

    var affectedSignedApps: [StoredLibraryApp] { cachedAffectedSignedApps }

    private var modePicker: some View {
        HStack(spacing: 4) {
            ForEach(LibraryMode.allCases) { mode in
                Button {
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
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
        Menu {
            Section {
                if certificates.isEmpty {
                    Button("Import a Certificate", systemImage: "plus") {
                        container.tabs.select(.certificates)
                    }
                } else {
                    ForEach(certificates) { certificate in
                        Button {
                            activeCertificateIdentityID = certificate.id.uuidString
                            activeVaultIdentityID = "certificate:\(certificate.id.uuidString)"
                            container.refreshCertificateHealthWidget()
                            AppHaptics.buttonTap()
                        } label: {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(certificate.name)
                                        .font(.subheadline.weight(.semibold))
                                    Text("\(certificate.teamName ?? certificate.teamIdentifier ?? "Developer team") · "
                                        + (certificate.expirationDate?.formatted(date: .abbreviated, time: .omitted)
                                            ?? "Expiry unavailable"))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 6)
                                if isActive(certificate) {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.tint)
                                }
                            }
                        }
                    }
                }
            } header: {
                Text("Certificates")
            }
            if !appleIDAccounts.isEmpty {
                Section {
                    ForEach(appleIDAccounts) { account in
                        Button {
                            activeVaultIdentityID = "apple-id:\(account.id.uuidString)"
                            container.refreshCertificateHealthWidget()
                            AppHaptics.buttonTap()
                        } label: {
                            Label(
                                account.appleIDEmail,
                                systemImage: activeVaultIdentityID == "apple-id:\(account.id.uuidString)"
                                    ? "checkmark.circle.fill" : "person.crop.circle"
                            )
                        }
                    }
                } header: {
                    Text("Apple ID")
                }
            }
            Divider()
            Button("Manage Certificates & Accounts", systemImage: "checkmark.seal") {
                container.tabs.select(.certificates)
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: activeAppleIDAccount == nil ? "checkmark.seal.fill" : "person.crop.circle.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(AppTheme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(activeSigningIdentityKind)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text(activeSigningIdentityName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if activeAppleIDAccount == nil, let activeCertificate {
                    OCSPBadgePill(status: activeCertificate.revocationStatus)
                }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 10)
            .crystalSurface(cornerRadius: 15, tint: AppTheme.accent)
            .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Switch signing identity")
        .accessibilityHint("Choose an Apple Developer certificate or Apple ID, or manage identities.")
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
                    Button("Import IPA from Files…", systemImage: "square.and.arrow.down") {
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
        .padding(.bottom, 12)
        .background { AppTheme.canvasBackground.ignoresSafeArea() }
    }

    private func applyLibraryNavigation<Content: View>(to content: Content) -> some View {
        content
            .navigationTitle("Signer")
            .toolbar { libraryToolbar }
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
            .task(id: libraryListInputSignature) {
                await rebuildLibraryLists()
            }
            .task {
                await Task.yield()
                refreshLiveContainerGuests()
                await refreshAssignedJITScripts()
                ingestCompletedDownloads()
                ingestTransferredIPAs()
            }
            .onAppear {
                refreshLiveContainerGuests()
                _ = consumePendingStoreInstallIfReady()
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
                && availableArchiveAppIDs.contains($0.id)
        }) else {
            statusMessage = "Import an unencrypted IPA before using Sign Latest IPA."
            return
        }
        SigningSheetPresentationTrace.record("tap-trigger", appID: latestImportedApp.id)
        signAndInstallOnOpen = false
        appToSign = latestImportedApp
    }

    @MainActor
    func consumePendingStoreInstallIfReady(from newlyIngested: [StoredLibraryApp] = []) -> UUID? {
        guard let targetIdentifier = container.tabs.pendingStoreInstallBundleIdentifier else { return nil }
        let candidates = newlyIngested + apps
        guard let target = candidates.first(where: { app in
            let baseIdentifier = app.bundleIdentifier.components(separatedBy: ".clone.").first?
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                ?? app.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return baseIdentifier == targetIdentifier && !app.isFairPlayEncrypted
        }), container.tabs.consumeStoreInstallRequest(for: target.bundleIdentifier) else {
            return nil
        }
        selectedMode = .apps
        signAndInstallOnOpen = true
        SigningSheetPresentationTrace.record("tap-trigger", appID: target.id)
        appToSign = target
        return target.id
    }
}
