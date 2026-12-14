// Copyright (c) KagiStore. All rights reserved.

import KagiFoundation
import KagiStoreNetwork
import Storage
import SwiftData
import SwiftUI

/// Six compact launch destinations for the Home command center.
struct HomeCommandCenterSection: View {
    enum Action: String, CaseIterable, Identifiable {
        case studio, sources, updates, files, games, downloads

        var id: String { rawValue }
        var title: String { rawValue.capitalized }
        var detail: String {
            switch self {
            case .studio: "Inspect and sign"
            case .sources: "Manage repositories"
            case .updates: "Review app versions"
            case .files: "Local and WebDAV files"
            case .games: "JIT and device tools"
            case .downloads: "Transfers and installs"
            }
        }
        var symbol: String {
            switch self {
            case .studio: "slider.horizontal.3"
            case .sources: "antenna.radiowaves.left.and.right"
            case .updates: "arrow.triangle.2.circlepath"
            case .files: "folder"
            case .games: "gamecontroller"
            case .downloads: "arrow.down.circle"
            }
        }
        var tint: Color {
            switch self {
            case .studio: .purple
            case .sources: .blue
            case .updates: .orange
            case .files: .teal
            case .games: .indigo
            case .downloads: .green
            }
        }
    }

    let container: AppContainer
    @Binding var hidesRootAvatarForUtility: Bool

    @Query(sort: \StoredLibraryApp.addedAt, order: .reverse) private var libraryApps: [StoredLibraryApp]
    @Query(sort: \StoredDiscoverApp.updatedAt, order: .reverse) private var catalog: [StoredDiscoverApp]
    @Query(sort: \StoredRepoSource.name) private var sources: [StoredRepoSource]

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 2)

    private var pendingUpdateCount: Int {
        AppUpdateTracker().summary(installed: libraryApps, catalog: catalog, sources: sources).badgeCount
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.rowVerticalSpacing) {
            SectionHeader(title: "Quick Actions", systemImage: "square.grid.2x2.fill")
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(Action.allCases) { action in
                    NavigationLink {
                        destination(for: action)
                            .onAppear {
                                hidesRootAvatarForUtility = action == .games || action == .downloads
                            }
                            .onDisappear {
                                if action == .games || action == .downloads {
                                    hidesRootAvatarForUtility = false
                                }
                            }
                    } label: {
                        actionTile(action)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal)
    }

    private func actionTile(_ action: Action) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                ToolTileArt(symbol: action.symbol, tint: action.tint)
                Spacer(minLength: 0)
                if action == .updates, pendingUpdateCount > 0 {
                    Text(pendingUpdateCount.formatted())
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(action.tint, in: Capsule())
                        .accessibilityLabel("\(pendingUpdateCount) pending updates")
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(action.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(action.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 92, alignment: .leading)
        .padding(12)
        .crystalSurface(cornerRadius: 18, tint: action.tint)
    }

    @ViewBuilder
    private func destination(for action: Action) -> some View {
        switch action {
        case .studio: StudioView(container: container)
        case .sources: SourcesRootView(container: container)
        case .updates: UpdatesView(container: container)
        case .files: FilesView(container: container)
        case .games: GamesView(container: container)
        case .downloads: DownloadsView(container: container)
        }
    }
}

private struct ToolTileArt: View {
    let symbol: String
    let tint: Color

    @AppStorage(AppTheme.toolTileArtStyleStorageKey)
    private var artStyleRawValue = ThemeVisualProfile.ToolTileArtStyle.glassGlyph.rawValue

    private var artStyle: ThemeVisualProfile.ToolTileArtStyle {
        ThemeVisualProfile.ToolTileArtStyle(rawValue: artStyleRawValue) ?? .glassGlyph
    }

    var body: some View {
        Image(systemName: symbol)
            .font(.headline.weight(.semibold))
            .foregroundStyle(tint)
            .frame(width: 38, height: 38)
            .background { background }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay { border }
    }

    @ViewBuilder
    private var background: some View {
        switch artStyle {
        case .glassGlyph:
            tint.opacity(0.12).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        case .patternedBadge:
            LinearGradient(colors: [tint.opacity(0.22), tint.opacity(0.07)], startPoint: .topLeading, endPoint: .bottomTrailing)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "circle.grid.2x2.fill").font(.system(size: 11)).opacity(0.16).padding(4)
                }
        case .classicBevel:
            tint.opacity(0.14)
        }
    }

    @ViewBuilder
    private var border: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        switch artStyle {
        case .glassGlyph:
            shape.strokeBorder(.white.opacity(0.22), lineWidth: 0.8)
        case .patternedBadge:
            shape.strokeBorder(tint.opacity(0.3), lineWidth: 1)
        case .classicBevel:
            shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                .shadow(color: .black.opacity(0.12), radius: 1, y: 1)
        }
    }
}
