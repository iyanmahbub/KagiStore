// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import SwiftUI

/// Storefront-aware App Store search plus an explicit external Version ID history resolver.
@MainActor
struct AppStoreHistoryLookupSheet: View {
    enum QueryKind: String, CaseIterable, Identifiable {
        case name, bundleIdentifier, storeLink
        var id: String { rawValue }
        var title: String {
            switch self {
            case .name: "Name"
            case .bundleIdentifier: "Bundle ID"
            case .storeLink: "Store Link"
            }
        }
    }

    let downloads: DownloadManager

    @Environment(\.dismiss) private var dismiss
    @AppStorage("appStore.externalVersionHistoryEndpoint") private var savedHistoryEndpoint = ""
    @State private var kind: QueryKind = .name
    @State private var query = ""
    @State private var storefrontCode = "US"
    @State private var historyEndpoint = ""
    @State private var apps: [AppStoreCatalogApp] = []
    @State private var selectedApp: AppStoreCatalogApp?
    @State private var versions: [AppStoreHistoricalVersion] = []
    @State private var selectedVersionID = ""
    @State private var isSearching = false
    @State private var isLoadingHistory = false
    @State private var message: String?

    private struct StorefrontChoice: Identifiable, Sendable {
        let code: String
        let name: String

        var id: String { code }
    }

    private static let storefrontChoices: [StorefrontChoice] = Locale.Region.isoRegions.compactMap { region in
        let code = region.identifier
        guard (try? AppStoreStorefront(countryCode: code)) != nil else { return nil }
        return StorefrontChoice(
            code: code.uppercased(),
            name: Locale.current.localizedString(forRegionCode: code) ?? code
        )
    }
    .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Search by", selection: $kind) {
                        ForEach(QueryKind.allCases) { item in Text(item.title).tag(item) }
                    }
                    TextField(queryPlaceholder, text: $query)
                        .textInputAutocapitalization(kind == .name ? .words : .never)
                        .autocorrectionDisabled()
                        .keyboardType(kind == .storeLink ? .URL : .default)
                    Picker("Storefront", selection: $storefrontCode) {
                        ForEach(Self.storefrontChoices) { storefront in
                            Text("\(storefront.name) (\(storefront.code))")
                                .tag(storefront.code)
                        }
                    }
                    .pickerStyle(.menu)
                    .accessibilityLabel("Storefront country")
                    Button {
                        Task { await searchCatalog() }
                    } label: {
                        if isSearching { Label("Searching…", systemImage: "hourglass") } else { Label("Search App Store", systemImage: "magnifyingglass") }
                    }
                    .disabled(isSearching || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } header: { Text("App Store Search") }

                if !apps.isEmpty {
                    Section {
                        ForEach(apps) { app in
                            Button {
                                Task { await choose(app) }
                            } label: {
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(app.name).font(.subheadline.weight(.semibold))
                                        Text("\(app.bundleIdentifier) · v\(app.version) · \(app.storefront.countryCode)")
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 4)
                                    if selectedApp?.id == app.id { Image(systemName: "checkmark.circle.fill") }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    } header: { Text("Storefront Results") }
                }

                if let selectedApp {
                    Section {
                        TextField("External version-history HTTPS endpoint", text: $historyEndpoint)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .onChange(of: historyEndpoint) { _, value in savedHistoryEndpoint = value }
                        Button {
                            Task { await loadHistory(for: selectedApp) }
                        } label: {
                            if isLoadingHistory { Label("Loading versions…", systemImage: "hourglass") } else { Label("Load Version History", systemImage: "clock.arrow.circlepath") }
                        }
                        .disabled(isLoadingHistory || historyEndpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        ForEach(versions) { version in
                            Button {
                                selectedVersionID = version.versionID
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("Version \(version.version)")
                                        Text("External Version ID · \(version.versionID)")
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if selectedVersionID == version.versionID { Image(systemName: "checkmark.circle.fill") }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                        TextField("Exact external Version ID", text: $selectedVersionID)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button {
                            Task { await queueHistoricalVersion(for: selectedApp) }
                        } label: {
                            Label("Resolve & Download Historical IPA", systemImage: "arrow.down.app")
                        }
                        .disabled(selectedVersionID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        Text("The selected external Version ID is sent to the configured history endpoint. Downloaded packages appear in Downloads.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } header: { Text("Historical Versions") }
                }

                if let message {
                    Section { Text(message).font(.footnote).textSelection(.enabled) } header: { Text("Status") }
                }
            }
            .navigationTitle("App Store Versions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
            .onAppear { historyEndpoint = savedHistoryEndpoint }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private var queryPlaceholder: String {
        switch kind {
        case .name: "App name"
        case .bundleIdentifier: "com.example.app"
        case .storeLink: "https://apps.apple.com/.../id123"
        }
    }

    private func searchCatalog() async {
        isSearching = true
        defer { isSearching = false }
        message = nil
        do {
            let storefront = try AppStoreStorefront(countryCode: storefrontCode)
            let lookup: AppStoreLookupQuery
            switch kind {
            case .name: lookup = .name(query)
            case .bundleIdentifier: lookup = .bundleIdentifier(query)
            case .storeLink:
                guard let url = URL(string: query) else { throw AppStoreLookupError.invalidStoreLink }
                lookup = .storeLink(url)
            }
            apps = try await AppStoreVersionHistoryCoordinator().lookup(lookup, storefront: storefront)
            selectedApp = nil
            versions = []
            selectedVersionID = ""
            if apps.isEmpty { message = "No App Store results matched this query in \(storefront.countryCode)." }
        } catch {
            message = error.localizedDescription
        }
    }

    private func choose(_ app: AppStoreCatalogApp) async {
        selectedApp = app
        selectedVersionID = ""
        versions = []
        if !historyEndpoint.isEmpty { await loadHistory(for: app) }
    }

    private func loadHistory(for app: AppStoreCatalogApp) async {
        guard let endpoint = URL(string: historyEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            message = AppStoreLookupError.invalidHistoryEndpoint.localizedDescription
            return
        }
        isLoadingHistory = true
        defer { isLoadingHistory = false }
        do {
            versions = try await AppStoreVersionHistoryCoordinator().versions(
                endpoint: endpoint,
                appID: app.appID,
                storefront: app.storefront
            )
            message = versions.isEmpty ? "The history service returned no versions." : nil
        } catch {
            message = error.localizedDescription
        }
    }

    private func queueHistoricalVersion(for app: AppStoreCatalogApp) async {
        guard let endpoint = URL(string: historyEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            message = AppStoreLookupError.invalidHistoryEndpoint.localizedDescription
            return
        }
        do {
            let version = try await AppStoreVersionHistoryCoordinator().resolveVersion(
                externalVersionID: selectedVersionID,
                endpoint: endpoint,
                appID: app.appID,
                storefront: app.storefront
            )
            guard let url = version.downloadURL,
                  url.scheme?.lowercased() == "https", url.host != nil else {
                throw AppStoreLookupError.unusableDownloadURL
            }
            let safeBundle = app.bundleIdentifier.replacingOccurrences(of: ".", with: "-")
            let safeVersion = version.version.replacingOccurrences(of: "/", with: "-")
            _ = downloads.enqueue(
                name: "\(app.name) · \(version.version) · Version ID \(version.versionID)",
                from: url,
                fileName: "\(safeBundle)-\(safeVersion)-\(version.versionID).ipa"
            )
            message = "Version \(version.version) was added to Downloads."
        } catch {
            message = error.localizedDescription
        }
    }
}
