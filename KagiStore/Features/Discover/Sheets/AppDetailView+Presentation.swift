// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Signing
import Storage
import SwiftUI
import UIKit

extension AppDetailView {
    var hero: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 16) {
                ProductAppIcon(url: current.iconURL, seed: current.bundleIdentifier)
                    .frame(width: 100, height: 100)
                    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                VStack(alignment: .leading, spacing: 5) {
                    Text(current.name)
                        .font(.title2.bold())
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    NavigationLink {
                        developerDirectory(developerDisplayName)
                    } label: {
                        Text(productSubtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .accessibilityLabel(developerDisplayName)
                    }
                    .buttonStyle(.plain)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            primaryAcquisitionControl
            if usesCellular, let size = current.fileSizeBytes, size > 200 * 1_024 * 1_024 {
                Label("Large package · cellular confirmation required", systemImage: "antenna.radiowaves.left.and.right")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
    }

    @ViewBuilder
    private var primaryAcquisitionControl: some View {
        if installStage.isDownloading {
            OneViewInstallButton(
                stage: installStage,
                install: queueCurrentArchive,
                cancel: cancelCurrentDownload,
                open: openLibrary
            )
        } else if current.requiresPatreon != true && isConfirmedInstalled {
            Button(action: openInstalledApp) {
                Label("OPEN", systemImage: "arrow.up.forward.app.fill")
                    .font(.headline)
                    .frame(minWidth: 116, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityLabel("Open")
            .accessibilityHint("Opens the installed app's Signer details")
        } else {
            Button {
                if current.requiresPatreon == true {
                    if let patreonURL = current.patreonURL { openURL(patreonURL) }
                } else {
                    performInstallMode(.downloadSignAndInstall)
                }
            } label: {
                Label(primaryActionTitle, systemImage: primaryActionSymbol)
                    .font(.headline)
                    .frame(minWidth: 116, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .disabled(
                current.requiresPatreon == true
                    ? current.patreonURL == nil
                    : (!installStage.isActionable && !isInLibrary)
            )
            .accessibilityLabel(primaryActionAccessibilityLabel)
            .accessibilityHint(primaryActionAccessibilityHint)
        }
    }

    var productStatusBadges: some View {
        HStack(spacing: 8) {
            if isWatchlisted {
                ProductBadge(title: "In Watchlist", symbol: "bookmark.fill", tint: .orange)
            }
            if hasUpdateAlert {
                ProductBadge(title: "Update Alerts On", symbol: "bell.badge.fill", tint: .blue)
            }
            if current.isTweaked == true {
                ProductBadge(title: "Tweaked build", symbol: "slider.horizontal.3", tint: .purple)
            }
        }
    }

    @ViewBuilder
    var productContextActions: some View {
        if let url = current.downloadURL,
           !url.isFileURL,
           ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
           url.host != nil {
            Button("Download & Sign", systemImage: "signature") {
                performInstallMode(.downloadAndSign)
            }
            .disabled(current.requiresPatreon == true)
            Button("Send to Container", systemImage: "shippingbox") {
                container.tabs.requestSandboxImport(url)
                container.tabs.select(.discover)
            }
            .disabled(current.requiresPatreon == true)
        }
        Button("Choose Version / Source", systemImage: "list.bullet.rectangle") {
            isShowingSourceChooser = true
        }
        Button(
            isWatchlisted ? "Remove from Watchlist" : "Add to Watchlist",
            systemImage: isWatchlisted ? "bookmark.slash" : "bookmark"
        ) {
            toggleWatchlist()
        }
        .accessibilityLabel(isWatchlisted ? "Remove from Watchlist" : "Add to Watchlist")
        Button(
            hasUpdateAlert ? "Turn off update alerts" : "Notify on updates",
            systemImage: hasUpdateAlert ? "bell.slash" : "bell"
        ) {
            toggleUpdateAlert()
        }
        .accessibilityLabel(hasUpdateAlert ? "Turn off update alerts" : "Notify on updates")
        Divider()
        Button("Copy Bundle ID", systemImage: "doc.on.doc") {
            UIPasteboard.general.string = current.bundleIdentifier
        }
        Button("Clone in Library", systemImage: "square.on.square") {
            showingCloneGuidance = true
        }
        if let developerURL = current.developerURL {
            Link(destination: developerURL) {
                Label("Developer website", systemImage: "safari")
            }
        }
        if let appStoreURL = current.appStoreURL {
            Link(destination: appStoreURL) {
                Label("App Store listing", systemImage: "arrow.up.right.square")
            }
        }
    }

    var moreActions: some View {
        Menu {
            productContextActions
        } label: {
            Image(systemName: "ellipsis")
                .font(.headline)
                .frame(width: 42, height: 42)
                .background(.thinMaterial, in: Circle())
        }
        .accessibilityLabel("More app actions")
    }

    var primaryActionTitle: String {
        if current.requiresPatreon == true { return "SUPPORT" }
        if isConfirmedInstalled { return "OPEN" }
        if isUpdateAvailable || isInLibrary || installStage.isCompleted { return "SIGN & INSTALL" }
        if case .failed = installStage { return "RETRY" }
        return "GET"
    }

    var primaryActionSymbol: String {
        if current.requiresPatreon == true { return "heart.fill" }
        if isConfirmedInstalled { return "arrow.up.forward.app.fill" }
        if isUpdateAvailable || isInLibrary || installStage.isCompleted { return "arrow.down.app" }
        if case .failed = installStage { return "arrow.clockwise" }
        return "arrow.down.circle.fill"
    }

    var primaryActionAccessibilityLabel: String {
        if current.requiresPatreon == true { return "Support \(current.name)" }
        if isConfirmedInstalled { return "Open \(current.name)" }
        if isUpdateAvailable || isInLibrary || installStage.isCompleted { return "Sign and install \(current.name)" }
        if case .failed = installStage { return "Retry download for \(current.name)" }
        if case .unavailable = installStage { return "Unavailable" }
        return "Get and install \(current.name)"
    }

    var primaryActionAccessibilityHint: String {
        if current.requiresPatreon == true { return "Opens the source's creator support page." }
        if isConfirmedInstalled { return "Opens this app's Signer details. iOS does not expose a public API for launching arbitrary installed apps." }
        if isUpdateAvailable || isInLibrary || installStage.isCompleted {
            return "Starts signing and installation. A trusted pairing enables the silent device-tunnel route; otherwise iOS shows its install prompt."
        }
        switch installStage {
        case .available: return "Downloads the archive and continues to signing and installation."
        case .completed: return "The archive is ready; signing and installation will start next."
        case .failed(let message): return message
        case .unavailable(let reason): return reason
        case .downloading: return "Transfer in progress."
        }
    }

    var productSubtitle: String {
        guard let subtitle = current.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines), !subtitle.isEmpty else {
            return developerDisplayName
        }
        return subtitle
    }

    var installedLibraryApp: StoredLibraryApp? {
        let baseIdentifier = current.bundleIdentifier.components(separatedBy: ".clone.").first?.lowercased()
            ?? current.bundleIdentifier.lowercased()
        return libraryApps.first { app in
            let identifier = app.bundleIdentifier.components(separatedBy: ".clone.").first?.lowercased()
                ?? app.bundleIdentifier.lowercased()
            return identifier == baseIdentifier
        }
    }

    var isUpdateAvailable: Bool {
        guard let installedLibraryApp else { return false }
        return PreSignValidator.compareVersions(installedLibraryApp.version, isLessThan: current.version)
    }

    @ViewBuilder
    var sourceAndVariantSelection: some View {
        if listing.apps.count > 1 || supportsVariantSelection {
            VStack(alignment: .leading, spacing: 12) {
                if supportsVariantSelection {
                    Picker("Variant", selection: $selectedVariant) {
                        ForEach(AppPackageVariant.allCases) { variant in
                            Text(variant.title).tag(variant)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                if visiblePackages.count > 1 {
                    Picker("Source and version", selection: $selectedVersion) {
                        ForEach(visiblePackages) { package in
                            Text("\(package.version) · \(sourceName(for: package))")
                                .tag(Optional(package))
                        }
                    }
                    .pickerStyle(.menu)
                }
                Text("Available from \(listing.sourceCount) source\(listing.sourceCount == 1 ? "" : "s")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(14)
            .background(StorefrontStyle.surface())
        }
    }

    var trustAndCompatibilityBadges: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if let source {
                    if source.isVerifiedOfficial == true {
                        ProductBadge(
                            title: "Official source · \(source.name)",
                            symbol: "checkmark.seal.fill",
                            tint: .green
                        )
                    } else {
                        ProductBadge(
                            title: "Independent source · review publisher",
                            symbol: "person.2.fill",
                            tint: .secondary
                        )
                    }
                    let health = SourceHealthState(source: source)
                    ProductBadge(title: "\(health.title) · \(source.name)", symbol: health.symbol, tint: health.tint)
                }
                if let compatibility {
                    ProductBadge(
                        title: compatibility
                            ? "Compatible with this iOS version"
                            : "Requires iOS \(current.minimumOSVersion ?? "?")",
                        symbol: compatibility ? "checkmark.circle.fill" : "iphone.slash",
                        tint: compatibility ? .green : .orange
                    )
                }
                if let freeAccount = current.isFreeAccountCompatible {
                    ProductBadge(
                        title: freeAccount
                            ? "Free account compatible · source declared"
                            : "Capabilities may need a paid team",
                        symbol: freeAccount
                            ? "person.crop.circle.badge.checkmark"
                            : "person.crop.circle.badge.exclamationmark",
                        tint: freeAccount ? .green : .orange
                    )
                } else if !accounts.isEmpty {
                    ProductBadge(title: "Saved Apple ID", symbol: "person.crop.circle.badge.checkmark", tint: .secondary)
                }
                if current.isTweaked == true {
                    ProductBadge(title: "Tweaked build", symbol: "slider.horizontal.3", tint: .purple)
                }
                if isInLibrary {
                    ProductBadge(title: "In Library", symbol: "checkmark.circle.fill", tint: .green)
                }
                if let sha256 = current.sha256, !sha256.isEmpty {
                    ProductBadge(title: "SHA-256 declared", symbol: "number", tint: .blue)
                }
            }
        }
    }

    var compatibility: Bool? {
        guard let minimumOSVersion = current.minimumOSVersion else { return nil }
        return !PreSignValidator.compareVersions(UIDevice.current.systemVersion, isLessThan: minimumOSVersion)
    }
}

extension View {
    @ViewBuilder
    func appDetailInlineNavigationTitleDisplayMode() -> some View {
        if #available(iOS 26.0, *) {
            toolbarTitleDisplayMode(.inline)
        } else {
            navigationBarTitleDisplayMode(.inline)
        }
    }
}
