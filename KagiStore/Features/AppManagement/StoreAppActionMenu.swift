//
//  StoreAppActionMenu.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// One context-menu implementation shared by the feed-backed catalog surfaces
/// and Search. Every menu item is filtered by the same action resolver.
struct StoreAppActionMenu: ViewModifier {
    let app: StoreApp?
    let sourceURL: URL?
    let onOpenDetails: () -> Void

    @EnvironmentObject private var sourceStore: SourceStore
    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var downloadStore: DownloadStore
    @EnvironmentObject private var signingStore: SigningStore
    @EnvironmentObject private var environment: AppEnvironment
    @State private var showingRemovalConfirmation = false

    private var libraryEntry: LibraryEntry? {
        guard let app else { return nil }
        return libraryStore.entries.first { $0.bundleIdentifier == app.bundleIdentifier }
    }

    private var matchingDownload: DownloadStore.Item? {
        guard let app else { return nil }
        return downloadStore.items.last { item in
            item.libraryBundleIdentifier == app.bundleIdentifier
                || item.librarySourceProvenance?.appRecordID == app.bundleIdentifier
        }
    }

    private var matchingSigningHistory: SigningHistoryRecord? {
        guard let app else { return nil }
        return downloadStore.signingHistory.first { $0.bundleIdentifier == app.bundleIdentifier }
    }

    private var facts: AppManagementFacts? {
        guard let app else { return nil }
        let candidates = sourceStore.catalog.publications(
            bundleIdentifier: app.bundleIdentifier,
            versionString: app.latestVersion?.versionString ?? "")
        let downloadable = candidates.contains {
            $0.link.platform == .device && $0.link.url.scheme?.lowercased() == "https"
        }
        let item = matchingDownload
        let operation: AppManagementOperation? = item.map { item in
            switch item.state {
            case .queued: .queued
            case .running, .paused, .verifying: .downloading
            case .failed: .failed
            case .cancelled: .cancelled
            case .finished: .downloaded
            }
        }
        let history = matchingSigningHistory
        let entry = libraryEntry
        let hasUpdate = entry.map {
            VersionNumber(app.latestVersion?.versionString ?? "0") > $0.parsedVersion
        } ?? false
        let localPackage = entry?.packageURL.map { url in
            FileManager.default.fileExists(atPath: url.path)
                && ["ipa", "tipa"].contains(url.pathExtension.lowercased())
        } ?? false
        let installed = entry?.status == .installed && entry?.installedVersionString != nil
            || history?.deliveryStatus == .deviceInstallConfirmed
        let source = sourceURL ?? candidates.first?.source.id
        let activityID = item?.id.uuidString ?? history?.id.uuidString
        let canAdd: Bool
        if let item, case .finished(let url) = item.state {
            canAdd = Self.isSafeManagedDownload(url)
        } else {
            canAdd = false
        }
        return AppManagementFacts(
            bundleIdentifier: app.bundleIdentifier,
            isPublished: true,
            sourceAvailable: source != nil,
            exactDevicePackageAvailable: downloadable,
            isInLibrary: entry != nil,
            localPackageAvailable: localPackage,
            operation: operation,
            hasUpdate: hasUpdate,
            deviceConfirmedInstalled: installed,
            hasSigningInputs: signingStore.hasUsableIdentity
                && signingStore.hasProfileForSigning(bundleIdentifier: app.bundleIdentifier),
            hasActivity: activityID != nil,
            canOpen: false,
            canAddToLibrary: canAdd,
            canRemoveFromLibrary: entry != nil,
            canRetry: item?.canRetry == true,
            canCancel: item?.state.isActive == true,
            requiresReplaceConfirmation: canAdd && entry != nil,
            sourceURL: source,
            activityID: activityID)
    }

    private static func isSafeManagedDownload(_ url: URL) -> Bool {
        guard url.isFileURL,
            ["ipa", "tipa"].contains(url.pathExtension.lowercased()),
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
            values.isRegularFile == true, values.isSymbolicLink != true
        else { return false }
        let workspace = AppEnvironment.workspaceDirectory.standardizedFileURL
            .resolvingSymlinksInPath()
        let downloads = workspace.appendingPathComponent("Downloads", isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath()
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        return downloads.path.hasPrefix(workspace.path + "/")
            && resolved.path.hasPrefix(downloads.path + "/")
    }

    private var eligibleActions: Set<AppManagementAction> {
        guard let facts else { return [] }
        return Set(AppManagementActionResolver.resolve(facts).map(\.action))
    }

    private func openActivity(_ identifier: String) {
        environment.pendingDownloadActivityID = identifier
        environment.pendingDownloadsOpen = true
        environment.pendingRoute = .library
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if app == nil {
            content
        } else {
            content
                .contextMenu {
                    if eligibleActions.contains(.get) {
                        Button { onOpenDetails() } label: {
                            Label("Get / Download options", systemImage: "arrow.down.circle")
                        }
                    }
                    if eligibleActions.contains(.update) {
                        Button { onOpenDetails() } label: {
                            Label("Update options", systemImage: "arrow.down.to.line")
                        }
                    }
                    if eligibleActions.contains(.redownload) {
                        Button { onOpenDetails() } label: {
                            Label("Re-download options", systemImage: "arrow.clockwise")
                        }
                    }
                    Button { onOpenDetails() } label: {
                        Label("View Details", systemImage: "info.circle")
                    }
                    if eligibleActions.contains(.viewSource), let source = facts?.sourceURL {
                        Button {
                            environment.pendingSourceDetail = source
                            environment.pendingRoute = .sources
                        } label: {
                            Label("View Source", systemImage: "antenna.radiowaves.left.and.right")
                        }
                    }
                    if eligibleActions.contains(.viewLibrary), let app {
                        Button {
                            environment.pendingLibraryDetail = app.bundleIdentifier
                            environment.pendingRoute = .library
                        } label: {
                            Label("View in Library", systemImage: "square.stack")
                        }
                    }
                    if eligibleActions.contains(.viewActivity), let activityID = facts?.activityID {
                        Button {
                            openActivity(activityID)
                        } label: {
                            Label("View Activity", systemImage: "clock.arrow.circlepath")
                        }
                    }
                    if eligibleActions.contains(.addToLibrary), let activityID = facts?.activityID {
                        Button { openActivity(activityID) } label: {
                            Label("Add to Library", systemImage: "folder.badge.plus")
                        }
                    }
                    if eligibleActions.contains(.replacePackage), let activityID = facts?.activityID {
                        Button { openActivity(activityID) } label: {
                            Label("Replace Package…", systemImage: "arrow.triangle.2.circlepath")
                        }
                    }
                    if eligibleActions.contains(.sign), let app {
                        Button {
                            if libraryEntry?.packageURL != nil {
                                environment.pendingLibraryDetail = app.bundleIdentifier
                                environment.pendingRoute = .library
                            } else {
                                onOpenDetails()
                            }
                        } label: {
                            Label("Sign", systemImage: "signature")
                        }
                    }
                    if eligibleActions.contains(.export), let app {
                        Button {
                            if libraryEntry?.packageURL != nil {
                                environment.pendingLibraryDetail = app.bundleIdentifier
                                environment.pendingRoute = .library
                            } else {
                                onOpenDetails()
                            }
                        } label: {
                            Label("Export signed package", systemImage: "square.and.arrow.down")
                        }
                    }
                    if eligibleActions.contains(.inspectPackage), let app {
                        Button {
                            environment.pendingLibraryDetail = app.bundleIdentifier
                            environment.pendingRoute = .library
                        } label: {
                            Label("Inspect Package", systemImage: "doc.text.magnifyingglass")
                        }
                    }
                    if eligibleActions.contains(.retry), let item = matchingDownload {
                        Button { downloadStore.retry(id: item.id) } label: {
                            Label("Retry", systemImage: "arrow.clockwise")
                        }
                    }
                    if eligibleActions.contains(.cancel), let item = matchingDownload {
                        Button(role: .destructive) { downloadStore.cancel(id: item.id) } label: {
                            Label("Cancel", systemImage: "xmark.circle")
                        }
                    }
                    if eligibleActions.contains(.removeFromLibrary) {
                        Button(role: .destructive) {
                            showingRemovalConfirmation = true
                        } label: {
                            Label("Remove from Library…", systemImage: "trash")
                        }
                    }
                }
                .confirmationDialog(
                    "Remove this app from the Library?",
                    isPresented: $showingRemovalConfirmation,
                    titleVisibility: .visible
                ) {
                    if let app {
                        Button("Remove Library Record", role: .destructive) {
                            libraryStore.remove(bundleIdentifier: app.bundleIdentifier)
                        }
                        if libraryEntry?.packageURL != nil {
                            Button("Remove Record and Managed Package", role: .destructive) {
                                libraryStore.remove(
                                    bundleIdentifier: app.bundleIdentifier,
                                    deleteManagedPackage: true)
                            }
                        }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("This does not uninstall an app from a device. Managed package deletion is available only for packages KagiStore owns.")
                }
        }
    }
}

extension View {
    func storeAppActions(
        for app: StoreApp?, sourceURL: URL? = nil,
        onOpenDetails: @escaping () -> Void
    ) -> some View {
        modifier(StoreAppActionMenu(app: app, sourceURL: sourceURL, onOpenDetails: onOpenDetails))
    }
}
