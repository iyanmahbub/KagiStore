// Copyright (c) KagiStore. All rights reserved.

import KagiStoreNetwork
import Storage
import SwiftUI
import UIKit

extension AppDetailView {
    var isWatchlisted: Bool {
        DiscoverPreferenceStore.identifiers(from: watchlistStorage)
            .contains(normalizedBundleIdentifier(current.bundleIdentifier))
    }

    var hasUpdateAlert: Bool {
        DiscoverPreferenceStore.identifiers(from: alertsStorage)
            .contains(normalizedBundleIdentifier(current.bundleIdentifier))
    }

    var shareText: String {
        let link = current.appStoreURL?.absoluteString ?? current.downloadURL?.absoluteString
        let details = "\(current.name) · \(current.version)\n\(current.bundleIdentifier)"
        return link.map { "\(details)\n\($0)" } ?? details
    }

    func queueCurrentArchive() {
        guard current.requiresPatreon != true, let url = current.downloadURL else { return }
        if let requestDownload {
            requestDownload(current)
        } else if cellularMonitor.isUsingCellular || !cellularMonitor.isConnected,
                  (current.fileSizeBytes ?? 0) > 200 * 1_024 * 1_024 {
            pendingCellularPackage = current
            showingCellularConfirmation = true
        } else {
            _ = manager.enqueue(
                name: current.name,
                from: url,
                expectedBytes: current.fileSizeBytes,
                expectedSHA256: current.sha256
            )
        }
    }

    func performInstallMode(_ mode: StoreInstallMode) {
        if mode == .customize {
            isShowingVersionHistory = true
            return
        }
        guard current.requiresPatreon != true else { return }
        if let requestInstall {
            requestInstall(current, mode)
        } else {
            queueCurrentArchive()
            if mode != .downloadOnly {
                container.tabs.select(.library)
                dismiss()
            }
        }
    }

    func queuePendingCellularPackage() {
        guard let package = pendingCellularPackage, let url = package.downloadURL else { return }
        _ = manager.enqueue(
            name: package.name,
            from: url,
            expectedBytes: package.fileSizeBytes,
            expectedSHA256: package.sha256
        )
        pendingCellularPackage = nil
    }

    func deferPendingPackageForWiFi() {
        wifiDeferredPackage = pendingCellularPackage
        pendingCellularPackage = nil
        enqueueWiFiDeferredPackage()
    }

    func enqueueWiFiDeferredPackage() {
        guard cellularMonitor.isUsingWiFi,
              let package = wifiDeferredPackage,
              let url = package.downloadURL else {
            return
        }
        _ = manager.enqueue(
            name: package.name,
            from: url,
            expectedBytes: package.fileSizeBytes,
            expectedSHA256: package.sha256
        )
        wifiDeferredPackage = nil
    }

    func cancelCurrentDownload() {
        guard let download = currentDownload else { return }
        manager.cancel(download.id)
    }

    func openLibrary() {
        container.tabs.select(.library)
        dismiss()
    }

    func openInstalledApp() {
        Task { @MainActor in
            let didOpen = await container.installationCoordinator.openApp(bundleIdentifier: current.bundleIdentifier)
            if !didOpen {
                ConfirmedInstallationRegistry.remove(current.bundleIdentifier)
                openLibrary()
            }
        }
    }

    func toggleWatchlist() {
        watchlistStorage = toggled(current.bundleIdentifier, in: watchlistStorage)
    }

    func toggleUpdateAlert() {
        let bundleIdentifier = current.bundleIdentifier
        if hasUpdateAlert {
            alertsStorage = toggled(bundleIdentifier, in: alertsStorage)
            return
        }
        Task { @MainActor in
            await DiscoverUpdateNotifications.requestAuthorization()
            alertsStorage = toggled(bundleIdentifier, in: alertsStorage)
            await DiscoverUpdateNotifications.checkForUpdates(
                libraryApps: libraryApps,
                cachedApps: cachedApps,
                storedIdentifiers: alertsStorage
            )
        }
    }

    func recordRecentlyViewed() {
        var identifiers = DiscoverPreferenceStore.identifiers(from: recentlyViewedStorage)
        let currentID = current.bundleIdentifier.lowercased()
        identifiers.removeAll { $0 == currentID }
        identifiers.insert(currentID, at: 0)
        recentlyViewedStorage = DiscoverPreferenceStore.encodedIdentifiers(Array(identifiers.prefix(12)))
    }

    func detailDestination(for related: GroupedAppListing) -> some View {
        AppDetailView(
            listing: related,
            container: container,
            manager: manager,
            relatedListings: allCatalogListings,
            usesCellular: usesCellular,
            requestDownload: requestDownload,
            requestInstall: requestInstall
        )
    }

    func developerDirectory(_ name: String) -> some View {
        DeveloperAppsView(
            name: name,
            listings: developerListings,
            container: container,
            manager: manager,
            relatedListings: allCatalogListings,
            usesCellular: usesCellular,
            requestDownload: requestDownload,
            requestInstall: requestInstall
        )
    }

    private func toggled(_ identifier: String, in storedValue: String) -> String {
        var identifiers = DiscoverPreferenceStore.identifiers(from: storedValue)
        let normalized = normalizedBundleIdentifier(identifier)
        if identifiers.contains(normalized) {
            identifiers.removeAll { $0 == normalized }
        } else {
            identifiers.insert(normalized, at: 0)
        }
        return DiscoverPreferenceStore.encodedIdentifiers(identifiers)
    }

    private func normalizedBundleIdentifier(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
