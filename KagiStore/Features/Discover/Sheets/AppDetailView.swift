// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Storage
import SwiftData
import SwiftUI
import UIKit

struct AppDetailView: View {
    let listing: GroupedAppListing
    let container: AppContainer
    @Bindable var manager: DownloadManager
    var relatedListings: [GroupedAppListing] = []
    var usesCellular = false
    var requestDownload: ((AppPackage) -> Void)?
    var requestInstall: ((AppPackage, StoreInstallMode) -> Void)?
    var isPresentedModallyFromDeepLink = false

    @Environment(\.dismiss) var dismiss
    @Environment(\.openURL) var openURL
    @Query(sort: \StoredRepoSource.name) var sources: [StoredRepoSource]
    @Query(sort: \StoredDiscoverApp.name) var cachedApps: [StoredDiscoverApp]
    @Query(sort: \StoredLibraryApp.addedAt, order: .reverse) var libraryApps: [StoredLibraryApp]
    @Query(sort: \StoredAppleIDAccount.updatedAt, order: .reverse) var accounts: [StoredAppleIDAccount]
    @State var selectedVersion: AppPackage?
    @State var selectedVariant: AppPackageVariant = .all
    @State var showingCloneGuidance = false
    @State var showingCellularConfirmation = false
    @State var pendingCellularPackage: AppPackage?
    @State var wifiDeferredPackage: AppPackage?
    @State var cellularMonitor = CellularDownloadMonitor()
    @State var isDescriptionExpanded = false
    @State var isShowingVersionHistory = false
    @State var isShowingSourceChooser = false
    @State var previewScreenshot: ScreenshotPreview?
    @AppStorage(DiscoverPreferenceStore.watchlistKey) var watchlistStorage = ""
    @AppStorage(DiscoverPreferenceStore.alertsKey) var alertsStorage = ""
    @AppStorage(DiscoverPreferenceStore.recentlyViewedKey) var recentlyViewedStorage = ""
    @AppStorage("defaultSigningTeamID") var defaultSigningTeamID = ""
    @AppStorage(ConfirmedInstallationRegistry.storageKey) var confirmedInstallBundleIdentifiers = ""

    var isConfirmedInstalled: Bool {
        ConfirmedInstallationRegistry.contains(current.bundleIdentifier, in: confirmedInstallBundleIdentifiers)
    }

    var current: AppPackage {
        selectedVersion ?? visiblePackages.first ?? listing.apps.first ?? AppPackage(
            name: listing.bundleIdentifier,
            bundleIdentifier: listing.bundleIdentifier,
            version: "Unknown"
        )
    }

    var visiblePackages: [AppPackage] {
        switch selectedVariant {
        case .all:
            listing.apps
        case .stock:
            listing.apps.filter { $0.isTweaked == false }
        case .tweaked:
            listing.apps.filter { $0.isTweaked == true }
        }
    }

    var supportsVariantSelection: Bool {
        listing.apps.contains { $0.isTweaked == false } && listing.apps.contains { $0.isTweaked == true }
    }

    var currentDownload: ManagedDownload? {
        guard let url = current.downloadURL, !url.isFileURL else { return nil }
        return manager.downloads.first { $0.remoteURL == url }
    }

    var installStage: OneViewInstallButton.Stage {
        if current.requiresPatreon == true {
            return .unavailable("This source requires creator support before the archive can be downloaded.")
        }
        guard current.downloadURL?.isFileURL != true else {
            return .unavailable("This archive is already in your Library.")
        }
        guard current.downloadURL != nil else {
            return .unavailable("No downloadable IPA is available from this source.")
        }
        return OneViewInstallButton.Stage(download: currentDownload)
    }

    var allCatalogListings: [GroupedAppListing] {
        let cachedListings = SourceFeedParser().groupAppsByBundleID(cachedApps.map(\.storefrontPackage))
        return cachedListings.isEmpty ? relatedListings : cachedListings
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: StorefrontStyle.screenSpacing) {
                hero
                trustAndCompatibilityBadges
                sourceAndVariantSelection
                StorefrontProductFacts(package: current, sourceCount: listing.sourceCount)
                releaseNotesSection
                screenshotSection
                descriptionSection
                developerShelf
                patreonSection
                capabilitiesSection
                privacySection
                informationSection
                similarAppsShelf
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 16)
        }
        .modifier(AppScrollEdgeFade())
        .background { AppTheme.canvasBackground.ignoresSafeArea() }
        .navigationTitle(current.name)
        .appDetailInlineNavigationTitleDisplayMode()
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                ShareLink(item: shareText) {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel("Share app")
                moreActions
                if isPresentedModallyFromDeepLink {
                    Button("Done") { dismiss() }
                }
            }
        }
        .sheet(isPresented: $isShowingVersionHistory) {
            versionHistorySheet
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .confirmationDialog("Choose Version / Source", isPresented: $isShowingSourceChooser, titleVisibility: .visible) {
            ForEach(listing.apps) { package in
                Button("v\(package.version) · \(sources.first(where: { $0.id == package.sourceID })?.name ?? "Source")") {
                    selectedVersion = package
                }
            }
        }
        .fullScreenCover(item: $previewScreenshot) { preview in
            NavigationStack {
                DownsampledRemoteImage(url: preview.url, pixelSize: CGSize(width: 430, height: 930)) { image in
                    if let image {
                        Image(uiImage: image).resizable().scaledToFit()
                    } else {
                        ProgressView()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .background(.black)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { previewScreenshot = nil }
                            .tint(.white)
                    }
                }
            }
            .preferredColorScheme(.dark)
        }
        .alert("Clone this app", isPresented: $showingCloneGuidance) {
            Button("Open Library") {
                container.tabs.select(.library)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("After the archive is in your Library, open signing options and enable App Cloner.")
        }
        .confirmationDialog(
            cellularMonitor.isConnected
                ? "Download on Cellular or Queue for Wi-Fi?"
                : "No Internet Connection",
            isPresented: $showingCellularConfirmation,
            titleVisibility: .visible
        ) {
            Button(cellularMonitor.isConnected ? "Download on Cellular" : "Download When Connected") {
                queuePendingCellularPackage()
            }
            Button("Queue for Wi-Fi") { deferPendingPackageForWiFi() }
            Button("Cancel", role: .cancel) { pendingCellularPackage = nil }
        } message: {
            Text(cellularMonitor.isConnected
                ? "This package is over 200 MB."
                : "The download will wait for a network connection.")
        }
        .onAppear {
            selectedVersion = listing.apps.first
            recordRecentlyViewed()
            cellularMonitor.start()
        }
        .onChange(of: selectedVariant) { _, _ in selectedVersion = visiblePackages.first }
        .onChange(of: cellularMonitor.isUsingWiFi) { _, isUsingWiFi in
            if isUsingWiFi { enqueueWiFiDeferredPackage() }
        }
    }
}

struct ScreenshotPreview: Identifiable, Sendable {
    let id = UUID()
    let url: URL
}

enum AppPackageVariant: String, CaseIterable, Identifiable, Sendable {
    case all, stock, tweaked

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}
