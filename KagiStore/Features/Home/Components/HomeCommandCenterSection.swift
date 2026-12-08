// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// High-frequency destinations surfaced as a compact Home command center.
struct HomeCommandCenterSection: View {
    enum Action: String, CaseIterable, Identifiable {
        case discover, library, updates, downloads, transfer, certificates

        var id: String { rawValue }
        var title: String {
            switch self {
            case .discover: "Discover"
            case .library: "Library"
            case .updates: "Updates"
            case .downloads: "Downloads"
            case .transfer: "Files & Transfer"
            case .certificates: "Certificates"
            }
        }
        var detail: String {
            switch self {
            case .discover: "Browse trusted sources"
            case .library: "Import, sign, and manage"
            case .updates: "Review app versions"
            case .downloads: "Queue and progress"
            case .transfer: "Local Wi-Fi tools"
            case .certificates: "Identity health and quota"
            }
        }
        var symbol: String {
            switch self {
            case .discover: "safari"
            case .library: "square.stack.3d.up"
            case .updates: "arrow.triangle.2.circlepath"
            case .downloads: "arrow.down.circle"
            case .transfer: "wifi.router"
            case .certificates: "checkmark.seal"
            }
        }
        var tint: Color {
            switch self {
            case .discover: .blue
            case .library: .indigo
            case .updates: .purple
            case .downloads: .teal
            case .transfer: .orange
            case .certificates: .green
            }
        }
    }

    let container: AppContainer
    private let columns = [GridItem(.flexible()), GridItem(.flexible())]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Command Center", systemImage: "square.grid.2x2.fill")
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(Action.allCases) { action in
                    NavigationLink {
                        destination(for: action)
                    } label: {
                        VStack(alignment: .leading, spacing: 9) {
                            Image(systemName: action.symbol)
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(action.tint)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(action.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(action.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 82, alignment: .leading)
                        .padding(12)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal)
    }

    @ViewBuilder
    private func destination(for action: Action) -> some View {
        switch action {
        case .discover: DiscoverView(container: container)
        case .library: LibraryView(container: container)
        case .updates: UpdatesView(container: container)
        case .downloads: DownloadsView(container: container)
        case .transfer: FilesView(container: container)
        case .certificates: CertificatesView(container: container)
        }
    }
}
