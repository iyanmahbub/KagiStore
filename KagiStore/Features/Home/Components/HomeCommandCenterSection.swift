// Copyright (c) KagiStore. All rights reserved.

import KagiFoundation
import KagiStoreNetwork
import Storage
import SwiftData
import SwiftUI

/// Full-width launch rows for Home utilities; these remain destinations, not root tabs.
struct HomeCommandCenterSection: View {
    enum Action: String, CaseIterable, Identifiable {
        case quickSign, updates, studio, sources, files, games, downloads
        var id: String { rawValue }
        var title: String {
            switch self {
            case .quickSign: "Quick Sign"
            case .updates: "Updates"
            default: rawValue.capitalized
            }
        }
        var symbol: String {
            switch self {
            case .quickSign: "bolt.fill"
            case .updates: "arrow.triangle.2.circlepath"
            case .studio: "slider.horizontal.3"
            case .sources: "antenna.radiowaves.left.and.right"
            case .files: "folder"
            case .games: "gamecontroller"
            case .downloads: "arrow.down.circle"
            }
        }
    }

    let container: AppContainer
    @Binding var hidesRootAvatarForUtility: Bool
    @Query(sort: \StoredLibraryApp.addedAt, order: .reverse) private var libraryApps: [StoredLibraryApp]
    @Query(sort: \StoredDiscoverApp.updatedAt, order: .reverse) private var catalog: [StoredDiscoverApp]
    @Query(sort: \StoredRepoSource.name) private var sources: [StoredRepoSource]

    private var pendingUpdateCount: Int {
        AppUpdateTracker().summary(installed: libraryApps, catalog: catalog, sources: sources).badgeCount
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            SectionHeader(title: "Tools", systemImage: "square.grid.2x2.fill")
            ForEach(Action.allCases) { action in
                NavigationLink {
                    destination(for: action)
                        .onAppear { hidesRootAvatarForUtility = action == .games || action == .downloads }
                        .onDisappear {
                            if action == .games || action == .downloads { hidesRootAvatarForUtility = false }
                        }
                } label: {
                    HStack(spacing: 13) {
                        Image(systemName: action.symbol)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.accent)
                            .frame(width: 34, height: 34)
                            .background(AppTheme.accent.opacity(0.11), in: RoundedRectangle(cornerRadius: 10))
                        Text(action.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                        if action == .sources {
                            Text(sources.count == 1 ? "1 feed" : "\(sources.count) feeds")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if action == .updates, pendingUpdateCount > 0 {
                            Text(pendingUpdateCount.formatted())
                                .font(.caption2.weight(.bold)).foregroundStyle(.white)
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(AppTheme.accent, in: Capsule())
                                .accessibilityLabel("\(pendingUpdateCount) pending updates")
                        }
                        Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 13).padding(.vertical, 9)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 15, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.09))
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 15))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal)
    }

    @ViewBuilder
    private func destination(for action: Action) -> some View {
        switch action {
        case .quickSign, .studio: StudioView(container: container)
        case .sources: SourcesRootView(container: container)
        case .updates: UpdatesView(container: container)
        case .files: FilesView(container: container)
        case .games: GamesView(container: container)
        case .downloads: DownloadsView(container: container)
        }
    }
}
