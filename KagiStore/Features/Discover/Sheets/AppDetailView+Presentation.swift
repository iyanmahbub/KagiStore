// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Signing
import SwiftUI
import UIKit

extension AppDetailView {
    var hero: some View {
        HStack(alignment: .center, spacing: 18) {
            ProductAppIcon(url: current.iconURL, seed: current.bundleIdentifier)
                .frame(width: 108, height: 108)
                .clipShape(RoundedRectangle(cornerRadius: 25, style: .continuous))
            VStack(alignment: .leading, spacing: 8) {
                Text(current.name)
                    .font(.largeTitle.bold())
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                NavigationLink {
                    developerDirectory(developerDisplayName)
                } label: {
                    Text(developerDisplayName)
                        .font(.subheadline)
                        .foregroundStyle(.tint)
                }
                .buttonStyle(.plain)
                Text(current.subtitle ?? current.bundleIdentifier)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            DiscoverAdaptiveGradient(seed: current.bundleIdentifier, iconURL: current.iconURL)
                .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        }
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
    }

    var acquisitionActions: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                OneViewInstallButton(
                    stage: installStage,
                    install: queueCurrentArchive,
                    cancel: cancelCurrentDownload,
                    open: openLibrary
                )
                Button(action: toggleWatchlist) {
                    Image(systemName: isWatchlisted ? "bookmark.fill" : "bookmark")
                        .frame(width: 42, height: 42)
                        .background(.tint.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isWatchlisted ? "Remove from Watchlist" : "Add to Watchlist")
                Button(action: toggleUpdateAlert) {
                    Image(systemName: hasUpdateAlert ? "bell.badge.fill" : "bell")
                        .frame(width: 42, height: 42)
                        .background(.tint.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(hasUpdateAlert ? "Turn off update alerts" : "Notify on updates")
                ShareLink(item: shareText) {
                    Label("Share", systemImage: "square.and.arrow.up")
                        .font(.subheadline.weight(.semibold))
                        .labelStyle(.iconOnly)
                        .frame(width: 42, height: 42)
                        .background(.thinMaterial, in: Circle())
                }
                .accessibilityLabel("Share app")
                moreActions
            }
            if usesCellular, let size = current.fileSizeBytes, size > 200 * 1_024 * 1_024 {
                Label(
                    "Large package · cellular confirmation required",
                    systemImage: "antenna.radiowaves.left.and.right"
                )
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var signingAndQuickActions: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if let identity = accounts.first {
                    ProductBadge(
                        title: "Signing · \(identity.teamName)",
                        symbol: "signature",
                        tint: .purple
                    )
                } else {
                    ProductBadge(title: "Signing identity not set", symbol: "signature", tint: .secondary)
                }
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
    }

    var moreActions: some View {
        Menu {
            ShareLink(item: shareText) {
                Label("Share app", systemImage: "square.and.arrow.up")
            }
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
        } label: {
            Image(systemName: "ellipsis")
                .font(.headline)
                .frame(width: 42, height: 42)
                .background(.thinMaterial, in: Circle())
        }
        .accessibilityLabel("More app actions")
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
                Text(
                    "\(listing.sourceCount) source\(listing.sourceCount == 1 ? "" : "s") "
                        + "· highest semantic version selected by default"
                )
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(14)
            .crystalSurface(cornerRadius: 18, tint: AppTheme.accent)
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
                    ProductBadge(title: "Signing available", symbol: "signature", tint: .secondary)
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
