// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Storage
import SwiftUI
import UIKit

/// Visual tokens shared by the new storefront roots.
enum StorefrontStyle {
    static let canvas = Color(red: 6.0 / 255, green: 7.0 / 255, blue: 11.0 / 255)
    static let card = Color(red: 18.0 / 255, green: 21.0 / 255, blue: 30.0 / 255)
    static let hairline = Color.white.opacity(0.09)
    static let blue = Color(red: 55.0 / 255, green: 132.0 / 255, blue: 1)
    static let green = Color(red: 48.0 / 255, green: 209.0 / 255, blue: 105.0 / 255)
    static let amber = Color(red: 1, green: 184.0 / 255, blue: 77.0 / 255)
    static let red = Color(red: 1, green: 69.0 / 255, blue: 78.0 / 255)
    static let screenSpacing: CGFloat = 16
    static let rowSpacing: CGFloat = 12

    static func surface(radius: CGFloat = 16) -> some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(card)
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(hairline, lineWidth: 1)
            }
    }
}

struct StorefrontScreen<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: StorefrontStyle.screenSpacing) {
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
        .background(StorefrontStyle.canvas.ignoresSafeArea())
        .preferredColorScheme(.dark)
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
    var onDownloadAndSign: () -> Void
    var onSendToContainer: () -> Void
    var onChooseVersion: () -> Void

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
            if showsCatalogActions {
                Button(action: onDownloadAndSign) {
                    Text("Get")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(StorefrontStyle.blue)
                        .padding(.horizontal, 15)
                        .padding(.vertical, 7)
                        .background(StorefrontStyle.blue.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Download and sign \(package.name)")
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
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .bottomLeading) {
                StorefrontStyle.card
                if let url = package.iconURL {
                    DownsampledRemoteImage(url: url, pixelSize: CGSize(width: 700, height: 500)) { image in
                        if let image {
                            Image(uiImage: image).resizable().scaledToFill().overlay(.black.opacity(0.58))
                        } else {
                            StorefrontStyle.card
                        }
                    }
                }
                LinearGradient(colors: [.clear, .black.opacity(0.84)], startPoint: .center, endPoint: .bottom)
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
            .frame(height: 250)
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
    let listings: [GroupedAppListing]
    let open: (GroupedAppListing) -> Void

    var body: some View {
        if !listings.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                StorefrontSectionTitle(title: title)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(Array(stride(from: 0, to: listings.count, by: 3)), id: \.self) { start in
                            VStack(spacing: 10) {
                                ForEach(listings[start..<min(start + 3, listings.count)]) { listing in
                                    let package = listing.apps.first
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
                                            Spacer(minLength: 0)
                                            Image(systemName: "chevron.right")
                                                .font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                                        }
                                        .padding(10)
                                        .frame(width: 284, alignment: .leading)
                                        .background(StorefrontStyle.surface())
                                    }
                                    .buttonStyle(.plain)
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
