// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Signing
import Storage
import SwiftUI
import UIKit

extension AppDetailView {
    var descriptionSection: some View {
        let text = current.appDescription ?? current.subtitle
        return Group {
            if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("About")
                        .font(.title3.bold())
                    Text(text)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .lineSpacing(3)
                        .lineLimit(isDescriptionExpanded ? nil : 5)
                        .textSelection(.enabled)
                    if text.count > 240 {
                        Button(isDescriptionExpanded ? "Show Less" : "More") {
                            isDescriptionExpanded.toggle()
                        }
                        .font(.subheadline.weight(.semibold))
                    }
                }
            }
        }
    }

    @ViewBuilder
    var screenshotSection: some View {
        if let screenshotURLs = current.screenshotURLs, !screenshotURLs.isEmpty {
            AppScreenshotStrip(urls: screenshotURLs) { url in
                previewScreenshot = ScreenshotPreview(url: url)
            }
        }
    }

    var releaseNotesSection: some View {
        Button { isShowingVersionHistory = true } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("What’s New")
                        .font(.title3.bold())
                        .foregroundStyle(.primary)
                    Text("Version \(current.version) · View version history")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if let notes = current.releaseNotes, !notes.isEmpty {
                        Text(notes)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.tertiary)
            }
            .padding(15)
            .frame(maxWidth: .infinity, alignment: .leading)
            .crystalSurface(cornerRadius: 18, tint: AppTheme.accent)
        }
        .buttonStyle(.plain)
    }

    var versionHistorySheet: some View {
        NavigationStack {
            List {
                let history = allCatalogListings.first {
                    $0.bundleIdentifier.caseInsensitiveCompare(listing.bundleIdentifier) == .orderedSame
                }?.apps ?? listing.apps
                ForEach(history.sorted(by: { versionIsNewer($0.version, than: $1.version) })) { package in
                    Button {
                        selectedVariant = .all
                        selectedVersion = package
                        isShowingVersionHistory = false
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text("Version \(package.version)")
                                    .font(.headline)
                                Spacer()
                                if package.id == current.id {
                                    Text("CURRENT")
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(.tint)
                                }
                            }
                            HStack(spacing: 8) {
                                Text(package.releaseDate?.formatted(date: .long, time: .omitted) ?? "Release date unavailable")
                                if let sourceID = package.sourceID,
                                   let sourceName = sources.first(where: { $0.id == sourceID })?.name {
                                    Text("· \(sourceName)")
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            if let notes = package.releaseNotes, !notes.isEmpty {
                                Text(notes)
                                    .font(.subheadline)
                                    .padding(.top, 3)
                                    .foregroundStyle(.primary)
                            }
                        }
                        .padding(.vertical, 5)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .navigationTitle("Version History")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { isShowingVersionHistory = false }
                }
            }
        }
    }

    private func versionIsNewer(_ lhs: String, than rhs: String) -> Bool {
        PreSignValidator.compareVersions(rhs, isLessThan: lhs)
    }

    @ViewBuilder
    var capabilitiesSection: some View {
        if let capabilities = current.capabilities, !capabilities.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Label("Capabilities", systemImage: "checkmark.shield")
                    .font(.title3.bold())
                Text("Declared by the app source. Review capabilities before signing.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 8) {
                    ForEach(capabilities, id: \.self) { capability in
                        Label(capability, systemImage: "checkmark.shield")
                            .font(.caption.weight(.medium))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(9)
                            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 11))
                    }
                }
            }
            .padding(15)
            .crystalSurface(cornerRadius: 18, tint: AppTheme.accent)
        }
    }

    @ViewBuilder
    var patreonSection: some View {
        if current.requiresPatreon == true || current.patreonURL != nil {
            VStack(alignment: .leading, spacing: 9) {
                Label(
                    current.requiresPatreon == true ? "Creator Support Required" : "Support the Developer",
                    systemImage: "heart.fill"
                )
                .font(.title3.bold())
                .foregroundStyle(.pink)
                if current.requiresPatreon == true {
                    Text("This source marks the archive as requiring creator support. KagiStore cannot verify membership; check the creator’s page before continuing.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if let url = current.patreonURL {
                    Link(destination: url) {
                        Label("Open creator support page", systemImage: "arrow.up.right.square")
                            .font(.subheadline.weight(.semibold))
                    }
                }
            }
            .padding(15)
            .frame(maxWidth: .infinity, alignment: .leading)
            .crystalSurface(cornerRadius: 18, tint: .pink)
        }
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
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .crystalSurface(cornerRadius: 18, tint: AppTheme.accent)
    }

    var informationSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Information")
                .font(.title3.bold())
            LabeledContent("Developer", value: developerDisplayName)
            Button {
                UIPasteboard.general.string = current.bundleIdentifier
            } label: {
                LabeledContent("Bundle ID", value: current.bundleIdentifier)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            LabeledContent("Version", value: current.version)
            LabeledContent("Source", value: sourceName(for: current))
            LabeledContent("Signer", value: activeSignerName)
            if let category = current.category, !category.isEmpty {
                LabeledContent("Category", value: category)
            }
            if let appStoreID = current.appStoreID, !appStoreID.isEmpty {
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
            if let sha256 = current.sha256, !sha256.isEmpty {
                Button {
                    UIPasteboard.general.string = sha256
                    AppHaptics.buttonTap()
                } label: {
                    LabeledContent("Declared SHA-256") {
                        Text(sha256)
                            .font(.caption.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Copy declared SHA-256")
                .accessibilityHint("Copies the digest to the clipboard")
                Text("A valid declared digest is checked after the archive downloads.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            if let downloadURL = current.downloadURL {
                LabeledContent("Archive host", value: downloadURL.host ?? "Local file")
            }
            if let schemes = current.urlSchemes, !schemes.isEmpty {
                LabeledContent("URL schemes", value: schemes.joined(separator: ", "))
            }
            if let extensionIDs = current.embeddedExtensionIdentifiers, !extensionIDs.isEmpty {
                LabeledContent("Embedded extensions", value: extensionIDs.joined(separator: ", "))
            }
        }
        .font(.footnote)
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .crystalSurface(cornerRadius: 18, tint: AppTheme.accent)
    }

    var activeSignerName: String {
        let selectedAccount = accounts.first { $0.teamIdentifier == defaultSigningTeamID }
        return (selectedAccount ?? accounts.first)?.teamName ?? "Not configured"
    }

    var developerDisplayName: String {
        if let developer = current.developerName, !developer.isEmpty { return developer }
        let segments = current.bundleIdentifier.split(separator: ".")
        return segments.last.map(String.init) ?? current.bundleIdentifier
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
        let currentIdentifier = current.bundleIdentifier.lowercased()
        let namespace = currentIdentifier.split(separator: ".").prefix(2).joined(separator: ".")
        guard !namespace.isEmpty else { return [] }
        var seenBundleIdentifiers: Set<String> = [currentIdentifier]
        return allCatalogListings.filter { candidate in
            let identifier = candidate.bundleIdentifier.lowercased()
            guard identifier != currentIdentifier,
                  identifier.hasPrefix("\(namespace)."),
                  !seenBundleIdentifiers.contains(identifier) else {
                return false
            }
            seenBundleIdentifiers.insert(identifier)
            return true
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
