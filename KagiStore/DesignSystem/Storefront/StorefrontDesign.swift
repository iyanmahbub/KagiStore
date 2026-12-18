// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Storage
import SwiftUI
import UIKit

/// Visual tokens shared by the new storefront roots.
enum StorefrontStyle {
    /// Semantic colors keep the storefront aligned with the app's selected light/dark appearance.
    static let card = Color(uiColor: .secondarySystemBackground)
    static let hairline = Color.primary.opacity(0.10)
    static let blue = Color.accentColor
    static let green = Color.green
    static let amber = Color.orange
    static let red = Color.red
    static let screenSpacing: CGFloat = 16
    static let rowSpacing: CGFloat = 12

    /// Uses the shared adaptive Liquid Glass treatment and its accessibility-safe fallback.
    @MainActor
    static func surface(radius: CGFloat = 16) -> some View {
        Color.clear.crystalSurface(cornerRadius: radius, tint: .accentColor)
    }
}

struct StorefrontScreen<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: StorefrontStyle.screenSpacing) {
                content
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 32)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabledIfAvailable()
    }
}

struct StorefrontSectionTitle: View {
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.title3.weight(.bold))
            if let subtitle {
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct StorefrontAppIcon: View {
    let url: URL?
    let seed: String
    var size: CGFloat = 56

    var body: some View {
        DownsampledRemoteImage(url: url, pixelSize: CGSize(width: size, height: size)) { image in
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                RoundedRectangle(cornerRadius: size * 0.23, style: .continuous)
                    .fill(StorefrontStyle.blue.opacity(0.18))
                    .overlay {
                        Image(systemName: "app.fill")
                            .font(.system(size: size * 0.38, weight: .medium))
                            .foregroundStyle(StorefrontStyle.blue)
                    }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.23, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: size * 0.23, style: .continuous)
                .strokeBorder(StorefrontStyle.hairline, lineWidth: 1)
        }
        .accessibilityHidden(true)
    }
}

/// The shared catalog row deliberately limits its menu to the three supported catalog actions.
struct StorefrontAppRow: View {
    let package: AppPackage
    var sourceCount: Int? = nil
    var status: String? = nil
    var statusTint: Color? = nil
    var showsCatalogActions = true
    var isEmbedded = false
    var onOpen: () -> Void
    var onOpenInstalled: (() -> Void)? = nil
    var onDownloadAndSign: () -> Void
    var onSendToContainer: () -> Void
    var onChooseVersion: () -> Void
    @AppStorage(ConfirmedInstallationRegistry.storageKey) private var confirmedInstallBundleIdentifiers = ""

    private var isConfirmedInstalled: Bool {
        ConfirmedInstallationRegistry.contains(package.bundleIdentifier, in: confirmedInstallBundleIdentifiers)
    }

    var body: some View {
        if showsCatalogActions {
            row.contextMenu {
                Button("Download & Sign", systemImage: "signature", action: onDownloadAndSign)
                Button("Send to Container", systemImage: "shippingbox", action: onSendToContainer)
                Button("Choose Version / Source", systemImage: "list.bullet.rectangle", action: onChooseVersion)
            }
        } else {
            row
        }
    }

    private var row: some View {
        HStack(spacing: StorefrontStyle.rowSpacing) {
            StorefrontAppIcon(url: package.iconURL, seed: package.bundleIdentifier)
            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(package.name)
                        .font(.body.weight(.semibold))
                        .lineLimit(1)
                        .foregroundStyle(.primary)
                    HStack(spacing: 5) {
                        Text("Version \(package.version)")
                        if let sourceCount, sourceCount > 1 {
                            Text("· \(sourceCount) sources")
                        }
                        if let status { Text("· \(status)") }
                    }
                    .font(.system(.subheadline, design: .rounded).monospacedDigit())
                    .foregroundStyle(statusTint ?? Color.secondary)
                    .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("storefront.app.\(package.bundleIdentifier)")
            if showsCatalogActions {
                Button {
                    if isConfirmedInstalled {
                        (onOpenInstalled ?? onOpen)()
                    } else {
                        onDownloadAndSign()
                    }
                } label: {
                    Text(isConfirmedInstalled ? "Open" : "Get")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(StorefrontStyle.blue)
                        .padding(.horizontal, 15)
                        .padding(.vertical, 7)
                        .background(StorefrontStyle.blue.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!isConfirmedInstalled && (package.downloadURL == nil || package.requiresPatreon == true))
                .accessibilityLabel(isConfirmedInstalled ? "Open \(package.name)" : "Get and install \(package.name)")
            }
        }
        .padding(isEmbedded ? 0 : 12)
        .background {
            if !isEmbedded { StorefrontStyle.surface() }
        }
    }
}

struct StorefrontHeroCard: View {
    let package: AppPackage
    let eyebrow: String
    var height: CGFloat = 300
    let action: () -> Void

    private var artworkURL: URL? {
        package.screenshotURLs?.first ?? package.iconURL
    }

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .bottomLeading) {
                StorefrontStyle.card
                if let url = artworkURL {
                    DownsampledRemoteImage(url: url, pixelSize: CGSize(width: 900, height: 700)) { image in
                        if let image {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                                .overlay(.black.opacity(package.screenshotURLs?.isEmpty == false ? 0.38 : 0.58))
                        } else {
                            StorefrontStyle.card
                        }
                    }
                }
                LinearGradient(colors: [.clear, .black.opacity(0.88)], startPoint: .center, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 7) {
                    Text(eyebrow.uppercased())
                        .font(.caption.weight(.bold)).tracking(1.1)
                        .foregroundStyle(.white.opacity(0.78))
                    Text(package.name)
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                    Text(package.subtitle ?? package.developerName ?? "Version \(package.version)")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.82))
                        .lineLimit(2)
                }
                .padding(20)
            }
            .frame(height: height)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(StorefrontStyle.hairline, lineWidth: 1)
            }
        }
        .buttonStyle(StorefrontPressStyle())
        .accessibilityHint("Opens the Product Page for \(package.name)")
    }
}

/// Horizontally paged shelves with three compact app rows per page.
struct StorefrontHorizontalShelf: View {
    let title: String
    var subtitle: String? = nil
    let listings: [GroupedAppListing]
    let open: (GroupedAppListing) -> Void
    var onGet: ((AppPackage) -> Void)? = nil
    var onOpenInstalled: ((AppPackage) -> Void)? = nil
    @AppStorage(ConfirmedInstallationRegistry.storageKey) private var confirmedInstallBundleIdentifiers = ""

    private func isInstalled(_ package: AppPackage?) -> Bool {
        guard let package else { return false }
        return ConfirmedInstallationRegistry.contains(
            package.bundleIdentifier,
            in: confirmedInstallBundleIdentifiers
        )
    }

    var body: some View {
        if !listings.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                StorefrontSectionTitle(title: title, subtitle: subtitle)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(Array(stride(from: 0, to: listings.count, by: 3)), id: \.self) { start in
                            VStack(spacing: 10) {
                                ForEach(listings[start..<min(start + 3, listings.count)]) { listing in
                                    let package = listing.apps.first
                                    HStack(spacing: 8) {
                                        Button { open(listing) } label: {
                                            HStack(spacing: 10) {
                                                StorefrontAppIcon(url: package?.iconURL, seed: listing.bundleIdentifier, size: 46)
                                                VStack(alignment: .leading, spacing: 3) {
                                                    Text(package?.name ?? listing.bundleIdentifier)
                                                        .font(.subheadline.weight(.semibold)).lineLimit(1)
                                                        .foregroundStyle(.primary)
                                                    Text("Version \(package?.version ?? "—")")
                                                        .font(.caption).foregroundStyle(.secondary)
                                                }
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                            }
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        if let package, let onGet {
                                            let installed = isInstalled(package)
                                            Button {
                                                if installed {
                                                    (onOpenInstalled ?? { _ in open(listing) })(package)
                                                } else {
                                                    onGet(package)
                                                }
                                            } label: {
                                                Text(installed ? "OPEN" : "GET")
                                                    .font(.caption.weight(.bold))
                                                    .foregroundStyle(StorefrontStyle.blue)
                                                    .padding(.horizontal, 11)
                                                    .padding(.vertical, 7)
                                                    .background(StorefrontStyle.blue.opacity(0.14), in: Capsule())
                                            }
                                            .buttonStyle(.plain)
                                            .disabled(!installed && (package.downloadURL == nil || package.requiresPatreon == true))
                                            .accessibilityLabel(installed ? "Open \(package.name)" : "Get \(package.name)")
                                        }
                                    }
                                    .padding(10)
                                    .frame(width: 284, alignment: .leading)
                                    .background(StorefrontStyle.surface())
                                }
                            }
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.viewAligned)
                .scrollClipDisabledIfAvailable()
            }
        }
    }
}

extension View {
    @ViewBuilder
    func scrollClipDisabledIfAvailable() -> some View {
        if #available(iOS 17.0, *) { self.scrollClipDisabled() } else { self }
    }
}
