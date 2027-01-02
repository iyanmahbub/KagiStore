//
//  SearchResultsView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Result rows preserve domain identity so a hit can open the relevant
/// Store, Library, source, or Profile Hub destination.
struct SearchResultsView: View {
    @EnvironmentObject private var sourceStore: SourceStore
    let results: [SearchResult]
    let query: String
    let hasActiveFilters: Bool
    let onSelect: (SearchResult) -> Void
    let onResetFilters: () -> Void

    private func storeApp(for result: SearchResult) -> StoreApp? {
        let bundleIdentifier: String
        switch result.destination {
        case .app(let id), .game(let id): bundleIdentifier = id
        default: return nil
        }
        if let sourceID = result.sourceID {
            return sourceStore.catalog.sources.first { $0.id == sourceID }?
                .app(withBundleIdentifier: bundleIdentifier)
        }
        return sourceStore.catalog.entry(bundleIdentifier: bundleIdentifier)?.app
    }

    var body: some View {
        if results.isEmpty {
            VStack(spacing: Theme.Spacing.small) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 26, weight: .regular))
                    .foregroundStyle(Theme.tertiary)
                    .accessibilityHidden(true)
                Text("No Results")
                    .font(.headline)
                    .foregroundStyle(Theme.primary)
                Text(
                    query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? "No items match the selected filters."
                        : "Try a different search term or adjust your filters."
                )
                .font(.subheadline)
                .foregroundStyle(Theme.secondary)
                .multilineTextAlignment(.center)
                if hasActiveFilters {
                    Button("Clear Filters", action: onResetFilters)
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: Theme.Control.minimumHitTarget)
                        .accessibilityIdentifier("search.empty.clearFilters")
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, Theme.Spacing.large)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("search.empty")
        } else {
            ForEach(results) { result in
                let app = storeApp(for: result)
                Button {
                    onSelect(result)
                } label: {
                    HStack(spacing: Theme.Spacing.medium) {
                        if let app {
                            AppIconView(url: app.iconURL, size: 42)
                                .accessibilityHidden(true)
                        } else {
                            Image(systemName: icon(for: result.destination))
                                .font(.title3)
                                .foregroundStyle(Theme.accent)
                                .frame(width: 42, height: 42)
                                .background(Theme.tintSoft, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
                                .accessibilityHidden(true)
                        }
                        VStack(alignment: .leading, spacing: Theme.Spacing.xSmall) {
                            Text(result.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.primary)
                                .lineLimit(2)
                            Text(result.localizedSubtitle)
                                .font(.caption)
                                .foregroundStyle(Theme.secondary)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.tertiary)
                            .accessibilityHidden(true)
                    }
                    .padding(Theme.Spacing.small)
                    .frame(maxWidth: .infinity, minHeight: Theme.Control.minimumHitTarget, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .storeAppActions(for: app, sourceURL: result.sourceID) {
                    onSelect(result)
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel("\(result.title), \(result.localizedSubtitle)")
                .accessibilityHint(accessibilityHint(for: result.destination))
                .accessibilityIdentifier("search.result.\(result.id)")
            }
        }
    }

    private func accessibilityHint(for destination: SearchResultDestination) -> String {
        switch destination {
        case .app: "Opens this app's details in Apps."
        case .game: "Opens this game’s details in Games."
        case .library: "Opens this package in your Library."
        case .source: "Opens this repository in Sources."
        case .certificate: "Opens signing certificates in Profile."
        case .activity: "Opens this activity in Library downloads."
        }
    }

    private func icon(for destination: SearchResultDestination) -> String {
        switch destination {
        case .app: "app.dashed"
        case .game: "gamecontroller.fill"
        case .library: "square.stack"
        case .source: "antenna.radiowaves.left.and.right"
        case .certificate: "person.badge.key"
        case .activity: "clock.arrow.circlepath"
        }
    }
}
