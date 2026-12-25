//
//  CategoriesView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Browses only categories represented by enabled source feeds.
struct CategoriesView: View {
    @EnvironmentObject private var sourceStore: SourceStore

    var body: some View {
        List {
            if sourceStore.catalog.availableCategories.isEmpty {
                ContentUnavailableView(
                    "No Categories Yet",
                    systemImage: "square.grid.3x3",
                    description: Text("Add or refresh a source to browse its published apps by category."))
            } else {
                ForEach(sourceStore.catalog.availableCategories, id: \.self) { category in
                    NavigationLink {
                        CategoryAppsView(category: category)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: icon(for: category))
                                .font(.title3)
                                .foregroundStyle(Theme.accent)
                                .frame(width: 38, height: 38)
                                .background(
                                    Theme.accentSoft,
                                    in: RoundedRectangle(cornerRadius: Theme.Radius.control))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(category.displayName)
                                    .font(.headline)
                                Text("\(sourceStore.catalog.entries(category: category).count) apps")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Theme.backdrop)
    }

    private func icon(for category: AppCategory) -> String {
        return switch category {
        case .games: "gamecontroller.fill"
        case .entertainment: "play.rectangle.fill"
        case .utilities: "wrench.and.screwdriver.fill"
        case .productivity: "checklist"
        case .development: "chevron.left.forwardslash.chevron.right"
        case .social: "person.2.fill"
        case .media: "play.square.stack.fill"
        case .customization: "slider.horizontal.3"
        case .education: "book.closed.fill"
        case .other: "square.grid.3x3.fill"
        }
    }
}

private struct CategoryAppsView: View {
    @EnvironmentObject private var sourceStore: SourceStore
    @State private var selectedApp: StoreApp?
    let category: AppCategory

    var body: some View {
        List {
            ForEach(sourceStore.catalog.entries(category: category), id: \.app.bundleIdentifier) { entry in
                Button {
                    selectedApp = entry.app
                } label: {
                    StoreAppRow(entry: entry)
                }
                .buttonStyle(.plain)
                .storeAppActions(for: entry.app, sourceURL: entry.sources.first) {
                    selectedApp = entry.app
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Theme.backdrop)
        .navigationTitle(category.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $selectedApp) { app in
            AppDetailsView(app: app)
        }
    }
}
