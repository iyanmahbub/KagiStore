// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Storage
import SwiftUI

/// Entry namespace for the Settings domain.
public enum SettingsFeature {
    /// Destination for the in-app about screen.
    public static let supportURL = URL(string: "https://github.com/iyanmahbub/KagiStore")
        ?? URL(fileURLWithPath: "/")
}

/// Eight searchable preference groups with focused detail pages.
struct SettingsFeatureView: View {
    let container: AppContainer

    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""
    @State private var logEntries: [String] = []
    @State private var logExportURL: URL?
    @State private var showingLogs = false

    private var visibleGroups: [SettingsGroup] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return SettingsGroup.allCases }
        return SettingsGroup.allCases.filter { $0.matches(query) }
    }

    var body: some View {
        List {
            if searchText.isEmpty {
                SettingsAccountOverviewSection(container: container)
            }
            if visibleGroups.isEmpty {
                ContentUnavailableView.search(text: searchText)
            } else {
                ForEach(visibleGroups) { group in
                    NavigationLink {
                        SettingsGroupDetailView(
                            group: group,
                            container: container,
                            logEntries: $logEntries,
                            logExportURL: $logExportURL,
                            showingLogs: $showingLogs
                        )
                    } label: {
                        SettingsGroupRow(
                            group: group,
                            breadcrumb: group.breadcrumb(for: searchText)
                        )
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Settings")
        .tint(AppTheme.accent)
        .searchable(
            text: $searchText,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Search Settings"
        )
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
                    .tint(AppTheme.accent)
            }
        }
        .sheet(isPresented: $showingLogs) {
            DiagnosticLogView(entries: $logEntries, logger: container.logger) {
                showingLogs = false
            }
        }
        .onChange(of: logEntries) { _, _ in
            removeLogExport()
        }
        .onDisappear {
            removeLogExport()
        }
    }

    private func removeLogExport() {
        if let logExportURL {
            try? FileManager.default.removeItem(at: logExportURL)
            self.logExportURL = nil
        }
    }
}
