//
//  AutomationView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

/// Shows the App Intents shipped with KagiStore and offers a direct source
/// refresh backed by the same SourceStore used by the catalog.
struct AutomationView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @State private var isRefreshing = false
    @State private var refreshResult: String?

    var body: some View {
        List {
            Section {
                Button {
                    Task { await refreshSources() }
                } label: {
                    Label(
                        isRefreshing ? "Refreshing sources…" : "Refresh sources now",
                        systemImage: "arrow.clockwise")
                }
                .disabled(isRefreshing)

                if let refreshResult {
                    Text(refreshResult)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Quick action")
            }

            Section {
                AutomationActionRow(
                    title: "Refresh KagiStore Sources",
                    detail: "Refresh enabled sources and rebuild the app catalog.",
                    symbol: "square.stack.3d.up")
                AutomationActionRow(
                    title: "Download KagiStore App",
                    detail: "Find a catalog app by bundle identifier and queue its package.",
                    symbol: "arrow.down.app")
                AutomationActionRow(
                    title: "KagiStore Queue Status",
                    detail: "Report the current download and installation queue.",
                    symbol: "list.bullet.rectangle")
                AutomationActionRow(
                    title: "Sign KagiStore IPA",
                    detail: "Stage a selected IPA for the app's existing signing flow.",
                    symbol: "signature")
            } header: {
                Text("App Intents")
            } footer: {
                Text("These actions are implemented by KagiStore's App Intents target.")
            }

            Section("Live queue") {
                LabeledContent(
                    "Active downloads and installs",
                    value: String(environment.downloadStore.activeCount))
                if environment.downloadStore.hasFailures {
                    Label("One or more queue items failed", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Theme.warning)
                }
            }
        }
        .navigationTitle("Automation Center")
        .navigationBarTitleDisplayMode(.inline)
    }

    @MainActor
    private func refreshSources() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        await environment.sourceStore.refreshAll()
        refreshResult = "Catalog now contains \(environment.sourceStore.catalog.appCount) apps."
    }
}

private struct AutomationActionRow: View {
    let title: String
    let detail: String
    let symbol: String

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(Theme.accent)
        }
        .padding(.vertical, 3)
    }
}
