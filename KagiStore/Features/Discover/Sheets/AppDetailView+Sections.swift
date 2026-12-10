// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Storage
import SwiftUI
import UIKit

extension AppDetailView {
    var descriptionSection: some View {
        ProductTextSection(title: "About", text: current.appDescription ?? current.subtitle)
    }

    @ViewBuilder
    var screenshotSection: some View {
        if let screenshotURLs = current.screenshotURLs, !screenshotURLs.isEmpty {
            AppScreenshotStrip(urls: screenshotURLs)
        }
    }

    var releaseNotesSection: some View {
        ProductTextSection(title: "What’s New", text: current.releaseNotes)
    }

    @ViewBuilder
    var capabilitiesSection: some View {
        if let capabilities = current.capabilities, !capabilities.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Capabilities")
                    .font(.title3.bold())
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(capabilities, id: \.self) { capability in
                            Label(capability, systemImage: "checkmark.shield")
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(.thinMaterial, in: Capsule())
                        }
                    }
                }
            }
        }
    }

    var bundleInspectionSection: some View {
        DisclosureGroup("Bundle inspection") {
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    UIPasteboard.general.string = current.bundleIdentifier
                } label: {
                    LabeledContent("Bundle identifier", value: current.bundleIdentifier)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                LabeledContent("Version", value: current.version)
                LabeledContent("Source", value: sourceName(for: current))
                if let category = current.category, !category.isEmpty {
                    LabeledContent("Category", value: category)
                }
                if let appStoreID = current.appStoreID, !appStoreID.isEmpty {
                    LabeledContent("App Store ID", value: appStoreID)
                }
                if let sha256 = current.sha256 {
                    LabeledContent("Declared SHA-256", value: sha256)
                        .font(.caption.monospaced())
                }
                if let downloadURL = current.downloadURL {
                    LabeledContent("Archive host", value: downloadURL.host ?? "Local file")
                }
                if let schemes = current.urlSchemes, !schemes.isEmpty {
                    LabeledContent("URL schemes", value: schemes.joined(separator: ", "))
                }
                if let extensionIDs = current.embeddedExtensionIdentifiers, !extensionIDs.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Embedded extensions")
                            .foregroundStyle(.secondary)
                        ForEach(extensionIDs, id: \.self) { identifier in
                            Text(identifier)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                        }
                    }
                }
            }
            .font(.footnote)
            .padding(.top, 8)
        }
        .font(.headline)
        .padding(14)
        .crystalSurface(cornerRadius: 18, tint: AppTheme.accent)
    }

    var privacySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Privacy")
                .font(.title3.bold())
            if let privacyURL = current.privacyURL {
                Link(destination: privacyURL) {
                    Label("View source privacy policy", systemImage: "hand.raised")
                }
            } else {
                Text("This source did not provide a privacy policy link.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    var informationSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Information")
                .font(.title3.bold())
            LabeledContent("Developer", value: current.developerName ?? "Not provided")
            LabeledContent("Bundle ID", value: current.bundleIdentifier)
            LabeledContent("Version", value: current.version)
            LabeledContent("Source", value: sourceName(for: current))
            if let category = current.category {
                LabeledContent("Category", value: category)
            }
            if let appStoreID = current.appStoreID {
                LabeledContent("App Store ID", value: appStoreID)
            }
            if let releaseDate = current.releaseDate {
                LabeledContent("Released", value: releaseDate.formatted(date: .abbreviated, time: .omitted))
            }
            if let fileSizeBytes = current.fileSizeBytes {
                LabeledContent(
                    "Package size",
                    value: ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
                )
            }
            if let minimumOSVersion = current.minimumOSVersion {
                LabeledContent("Minimum iOS", value: minimumOSVersion)
            }
        }
        .font(.footnote)
    }

    @ViewBuilder
    var developerShelf: some View {
        if let developerName = current.developerName, !developerListings.isEmpty {
            AppProductShelf(title: "More from \(developerName)", listings: developerListings) { related in
                detailDestination(for: related)
            }
        }
    }

    @ViewBuilder
    var similarAppsShelf: some View {
        if !similarListings.isEmpty {
            AppProductShelf(title: "Similar Apps", listings: similarListings) { related in
                detailDestination(for: related)
            }
        }
    }

    var developerListings: [GroupedAppListing] {
        guard let developerName = current.developerName else { return [] }
        return allCatalogListings.filter { candidate in
            candidate.id != listing.id
                && candidate.apps.first?.developerName?.localizedCaseInsensitiveCompare(developerName) == .orderedSame
        }
    }

    var similarListings: [GroupedAppListing] {
        let namespace = current.bundleIdentifier.split(separator: ".").prefix(2).joined(separator: ".")
        guard !namespace.isEmpty else { return [] }
        return allCatalogListings.filter { candidate in
            candidate.id != listing.id && candidate.bundleIdentifier.hasPrefix("\(namespace).")
        }.prefix(12).map { $0 }
    }

    var source: StoredRepoSource? {
        guard let sourceID = current.sourceID else { return nil }
        return sources.first { $0.id == sourceID }
    }

    var isInLibrary: Bool {
        let baseIdentifier = current.bundleIdentifier.components(separatedBy: ".clone.").first?.lowercased()
            ?? current.bundleIdentifier.lowercased()
        return libraryApps.contains { app in
            let libraryIdentifier = app.bundleIdentifier.components(separatedBy: ".clone.").first?.lowercased()
                ?? app.bundleIdentifier.lowercased()
            return libraryIdentifier == baseIdentifier
        }
    }

    func sourceName(for package: AppPackage) -> String {
        guard let id = package.sourceID, let source = sources.first(where: { $0.id == id }) else {
            return "Repository"
        }
        return source.name
    }
}
