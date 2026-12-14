// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// Searchable, keyboard-first shortcuts to the app's primary destinations and common actions.
@MainActor
struct CommandPaletteView: View {
    let onCommand: (CommandPaletteAction) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var filteredCommands: [CommandPaletteAction] {
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedQuery.isEmpty else { return CommandPaletteAction.allCases }
        return CommandPaletteAction.allCases.filter { $0.matches(normalizedQuery) }
    }

    var body: some View {
        NavigationStack {
            List {
                if filteredCommands.isEmpty {
                    ContentUnavailableView.search(text: query)
                        .listRowBackground(Color.clear)
                } else {
                    Section {
                        ForEach(filteredCommands) { command in
                            Button {
                                perform(command)
                            } label: {
                                commandRow(command)
                            }
                            .buttonStyle(.plain)
                            .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                        }
                    } header: {
                        Text(query.isEmpty ? "Quick Actions" : "Matching Actions")
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(AppTheme.backgroundGradient.ignoresSafeArea())
            .navigationTitle("Command Palette")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "Search actions")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func commandRow(_ command: CommandPaletteAction) -> some View {
        HStack(spacing: 12) {
            Image(systemName: command.symbol)
                .font(.title3.weight(.semibold))
                .foregroundStyle(AppTheme.accent)
                .frame(width: 40, height: 40)
                .background(AppTheme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))

            VStack(alignment: .leading, spacing: 3) {
                Text(command.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(command.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 8)
            Image(systemName: "arrow.up.left")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .crystalSurface(cornerRadius: 18)
    }

    private func perform(_ command: CommandPaletteAction) {
        onCommand(command)
        dismiss()
    }
}

enum CommandPaletteAction: String, CaseIterable, Identifiable {
    case discover
    case library
    case home
    case certificates
    case search
    case settings
    case studio
    case downloads
    case importIPA

    var id: String { rawValue }

    var title: String {
        switch self {
        case .discover: "Open Discover"
        case .library: "Open Library"
        case .home: "Open Home"
        case .certificates: "Open Certificates"
        case .search: "Search KagiStore"
        case .settings: "Open Settings"
        case .studio: "Open Studio"
        case .downloads: "Open Downloads"
        case .importIPA: "Import an IPA"
        }
    }

    var detail: String {
        switch self {
        case .discover: "Browse apps and repository sources."
        case .library: "Manage apps, files, and containers."
        case .home: "View signing health and recent activity."
        case .certificates: "Review identities and provisioning profiles."
        case .search: "Find apps, tweaks, identities, and settings."
        case .settings: "Adjust appearance, signing, and privacy."
        case .studio: "Open developer and tweak tools."
        case .downloads: "Review active and completed transfers."
        case .importIPA: "Choose an app archive from Files."
        }
    }

    var symbol: String {
        switch self {
        case .discover: "safari"
        case .library: "square.stack"
        case .home: "house"
        case .certificates: "checkmark.seal"
        case .search: "magnifyingglass"
        case .settings: "gearshape"
        case .studio: "slider.horizontal.3"
        case .downloads: "arrow.down.circle"
        case .importIPA: "square.and.arrow.down"
        }
    }

    func matches(_ query: String) -> Bool {
        "\(title) \(detail)".localizedCaseInsensitiveContains(query)
    }
}
