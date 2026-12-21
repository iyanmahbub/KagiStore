//
//  AppDetailsView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// App detail sheet: description, versions, and install entry points.
struct AppDetailsView: View {
    let app: StoreApp

    @EnvironmentObject private var sourceStore: SourceStore
    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var downloadStore: DownloadStore
    @EnvironmentObject private var packageOptionsStore: PackageOptionsStore
    @Environment(\.dismiss) private var dismiss

    @State private var selectedVersion: AppVersion?
    @State private var isInstalling = false
    @State private var showPackageOptions = false
    @State private var isDescriptionExpanded = false

    private var sources: [AppSource] {
        sourceStore.sources(publishing: app.bundleIdentifier)
    }

    private var chosenVersion: AppVersion {
        selectedVersion ?? app.latestVersion ?? AppVersion(versionString: "0", links: [])
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    if let description = app.appDescription, !description.isEmpty {
                        descriptionSection(description)
                    }
                    versionsSection
                    if let releaseNotes = chosenVersion.localizedDescription,
                        !releaseNotes.isEmpty
                    {
                        whatsNewSection(releaseNotes)
                    }
                    if !appNews.isEmpty {
                        appNewsSection
                    }
                    sourcesSection
                }
                .padding()
            }
            .screenBackground()
            .navigationTitle(app.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showPackageOptions = true
                    } label: {
                        Label("Package options", systemImage: "slider.horizontal.3")
                            .labelStyle(.iconOnly)
                            .foregroundStyle(
                                packageOptionsStore.isCustomized
                                    ? Theme.accent : Color.secondary)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $showPackageOptions) {
                PackageOptionsSheet()
            }
            .safeAreaInset(edge: .bottom) {
                installBar
            }
            .onAppear {
                selectedVersion = app.latestVersion
            }
        }
    }

    // MARK: - Sections

    private var header: some View {
        HStack(spacing: 16) {
            AppIconView(url: app.iconURL, size: 84)
            VStack(alignment: .leading, spacing: 6) {
                Text(app.name)
                    .font(.title2.weight(.bold))
                    .lineLimit(2)
                if let developer = app.developerName {
                    Text(developer)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 8) {
                    StatusPill(text: app.category.displayName, color: Theme.accentSoft)
                    Text(chosenVersion.versionString)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer()
        }
    }

    private func descriptionSection(_ description: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "About")
            Text(description)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineSpacing(3)
                .lineLimit(isDescriptionExpanded ? nil : 5)
            if description.count > 160 {
                Button(isDescriptionExpanded ? "Show less" : "Show more") {
                    isDescriptionExpanded.toggle()
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.accent)
            }
            if let website = app.websiteURL {
                Link(destination: website) {
                    Label(
                        website.host ?? website.absoluteString,
                        systemImage: "safari"
                    )
                    .font(.subheadline)
                }
            }
        }
    }

    /// News stories the feeds attach to this bundle identifier.
    private var appNews: [SourceNewsItem] {
        sourceStore.catalog.news().filter {
            $0.appIdentifier == app.bundleIdentifier
        }
    }

    private var appNewsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "News")
            ForEach(appNews.prefix(5)) { item in
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    if let caption = item.caption {
                        Text(caption)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                    }
                    HStack(spacing: 8) {
                        if let date = item.date {
                            Text(Theme.shortDate(date))
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        if let url = item.url {
                            Link("Read more", destination: url)
                                .font(.caption2.weight(.medium))
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardStyle()
            }
        }
    }

    private func whatsNewSection(_ notes: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "What's New")
            Text(notes)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardStyle()
        }
    }

    private var versionsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Versions")
            ForEach(app.versions, id: \.self) { version in
                Button {
                    selectedVersion = version
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(version.versionString)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            if let date = version.date {
                                Text(Theme.shortDate(date))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if let size = version.preferredLink?.size {
                            Text(Theme.byteCount(size))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if version == chosenVersion {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(Theme.accent)
                        }
                    }
                    .cardStyle()
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var sourcesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Available from")
            ForEach(sources) { source in
                HStack {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .foregroundStyle(Theme.accent)
                    Text(source.name)
                        .font(.subheadline)
                    Spacer()
                }
                .cardStyle()
            }
        }
    }

    private var installBar: some View {
        VStack(spacing: 8) {
            PrimaryButton(
                title: isInstalling ? "Starting…" : installTitle,
                systemImage: "arrow.down.circle.fill",
                isEnabled: !isInstalling && !chosenVersion.links.isEmpty
            ) {
                startInstall()
            }
            if let link = chosenVersion.preferredLink {
                Text(Theme.byteCount(link.size))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding()
        .background(.ultraThinMaterial)
    }

    private var installTitle: String {
        if libraryStore.entries.contains(where: { $0.bundleIdentifier == app.bundleIdentifier }) {
            return "Install Update"
        }
        return "Get"
    }

    private func startInstall() {
        guard let link = chosenVersion.preferredLink else { return }
        isInstalling = true
        let custom = packageOptionsStore
        let request = InstallRequest(
            source: .remote(link.url),
            channel: .export,
            workspaceDirectory: AppEnvironment.workspaceDirectory,
            deviceUDID: UserDefaults.standard.string(forKey: "deviceUDID"),
            edits: custom.installEdits,
            injections: custom.injections,
            injectionOptions: custom.injectionOptions,
            appGroups: custom.installAppGroups)
        Task {
            await downloadStore.startInstall(request, title: app.name)
            isInstalling = false
            dismiss()
        }
    }
}
