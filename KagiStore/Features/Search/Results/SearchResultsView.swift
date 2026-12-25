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
    let onSelect: (SearchResult) -> Void

    private func storeApp(for result: SearchResult) -> StoreApp? {
        let bundleIdentifier: String
        switch result.destination {
        case .app(let id), .game(let id): bundleIdentifier = id
        default: return nil
        }
        return sourceStore.catalog.entry(bundleIdentifier: bundleIdentifier)?.app
    }

    var body: some View {
        if results.isEmpty {
            ContentUnavailableView("No Results", systemImage: "questionmark.circle")
        } else {
            ForEach(results) { result in
                Button {
                    onSelect(result)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Label(result.title, systemImage: icon(for: result.destination))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        Text(result.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.leading, 25)
                    }
                }
                .buttonStyle(.plain)
                .storeAppActions(for: storeApp(for: result), sourceURL: result.sourceID) {
                    onSelect(result)
                }
                .accessibilityLabel("\(result.title), \(result.subtitle)")
            }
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
