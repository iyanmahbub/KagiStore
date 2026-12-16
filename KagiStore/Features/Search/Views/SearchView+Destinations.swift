// Copyright (c) KagiStore. All rights reserved.

import Foundation
import KagiStoreNetwork
import Storage
import SwiftUI

extension SearchView {
    @ViewBuilder
    func destination(for result: SearchFeature.Result) -> some View {
        switch result.kind {
        case .catalogApp: catalogDestination(for: result)
        case .libraryApp: libraryDestination(for: result)
        case .tweak: tweakDestination(for: result)
        case .repository: sourceDestination(for: result)
        case .news: newsDestination(for: result)
        case .certificate: certificateDestination(for: result)
        case .account: accountDestination(for: result)
        case .setting: settingsDestination(for: result)
        }
    }

    @ViewBuilder
    func catalogDestination(for result: SearchFeature.Result) -> some View {
        if let bundleIdentifier = result.bundleIdentifier,
           let listing = catalogListing(for: bundleIdentifier) {
            AppDetailView(listing: listing, container: container, manager: container.downloads)
        } else {
            ContentUnavailableView("App no longer available", systemImage: "app.dashed")
        }
    }

    @ViewBuilder
    func libraryDestination(for result: SearchFeature.Result) -> some View {
        if let app = libraryApps.first(where: { result.id == "library-\($0.id.uuidString)" }) {
            LibrarySearchResultView(app: app, container: container)
        } else {
            ContentUnavailableView("App no longer in Library", systemImage: "square.stack")
        }
    }

    @ViewBuilder
    func tweakDestination(for result: SearchFeature.Result) -> some View {
        if let tweak = tweaks.first(where: { result.id == "tweak-\($0.id.uuidString)" }) {
            TweakDetailView(tweak: tweak, container: container)
        } else {
            ContentUnavailableView("Tweak no longer available", systemImage: "slider.horizontal.3")
        }
    }

    @ViewBuilder
    func sourceDestination(for result: SearchFeature.Result) -> some View {
        if let sourceID = result.context.flatMap(UUID.init(uuidString:)),
           let source = sources.first(where: { $0.id == sourceID }) {
            SourceDetailView(
                source: source,
                container: container,
                onRequestDownloads: { packages in
                    for package in packages {
                        guard package.requiresPatreon != true,
                              let url = package.downloadURL,
                              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                              url.host != nil else {
                            continue
                        }
                        _ = container.downloads.enqueue(
                            name: package.name,
                            from: url,
                            expectedBytes: package.fileSizeBytes,
                            expectedSHA256: package.sha256
                        )
                    }
                }
            )
        } else {
            ContentUnavailableView("Source no longer available", systemImage: "antenna.radiowaves.left.and.right")
        }
    }

    @ViewBuilder
    func newsDestination(for result: SearchFeature.Result) -> some View {
        if let story = cachedNews.first(where: { "news-\($0.id)" == result.id }) {
            RepoNewsStoryView(
                story: story,
                listings: SourceFeedParser().groupAppsByBundleID(cachedApps.map(\.storefrontPackage)),
                container: container,
                manager: container.downloads,
                usesCellular: connectivity.isUsingCellular,
                onRequestDownloads: { packages in
                    for package in packages {
                        guard package.requiresPatreon != true,
                              let url = package.downloadURL else { continue }
                        _ = container.downloads.enqueue(
                            name: package.name,
                            from: url,
                            expectedBytes: package.fileSizeBytes,
                            expectedSHA256: package.sha256
                        )
                    }
                }
            )
        } else {
            ContentUnavailableView("Release no longer available", systemImage: "newspaper")
        }
    }

    @ViewBuilder
    func certificateDestination(for result: SearchFeature.Result) -> some View {
        if let certificate = certificates.first(where: { result.id == "certificate-\($0.id.uuidString)" }) {
            CertificateDetailView(certificate: certificate, container: container)
        } else {
            ContentUnavailableView("Identity no longer available", systemImage: "checkmark.seal")
        }
    }

    @ViewBuilder
    func accountDestination(for result: SearchFeature.Result) -> some View {
        if let account = accounts.first(where: { result.id == "account-\($0.id.uuidString)" }) {
            AccountSearchDestination(account: account, container: container)
        } else {
            ContentUnavailableView("Account no longer available", systemImage: "person.crop.circle")
        }
    }

    @ViewBuilder
    func settingsDestination(for result: SearchFeature.Result) -> some View {
        if let group = result.context.flatMap({ SettingsGroup(rawValue: $0) }) {
            SearchSettingsDestination(container: container, group: group)
        } else {
            ContentUnavailableView("Setting no longer available", systemImage: "gearshape")
        }
    }
}

private struct AccountSearchDestination: View {
    let account: StoredAppleIDAccount
    let container: AppContainer

    private var remainingWeeklyIDs: Int {
        max(0, account.maxWeeklyAppIDs - account.registeredAppIDCount)
    }

    var body: some View {
        List {
            Section {
                AppleIDAccountRow(account: account)
            } header: {
                Text("Free Apple ID")
            }
            Section {
                LabeledContent("Team", value: account.teamName)
                LabeledContent("Team ID", value: account.teamIdentifier)
                LabeledContent("App IDs registered", value: "\(account.registeredAppIDCount)")
                LabeledContent("Weekly capacity remaining", value: "\(remainingWeeklyIDs)")
                LabeledContent(
                    "Certificate expires",
                    value: account.expirationDate.formatted(date: .abbreviated, time: .omitted)
                )
            } header: {
                Text("Account Health")
            }
            Section {
                Button("Manage Certificates & Accounts", systemImage: "checkmark.seal") {
                    container.tabs.select(.certificates)
                }
            }
        }
        .navigationTitle(account.appleIDEmail)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct SearchSettingsDestination: View {
    let container: AppContainer
    let group: SettingsGroup

    @State private var logEntries: [String] = []
    @State private var logExportURL: URL?
    @State private var showingLogs = false

    var body: some View {
        SettingsGroupDetailView(
            group: group,
            container: container,
            logEntries: $logEntries,
            logExportURL: $logExportURL,
            showingLogs: $showingLogs
        )
    }
}

extension View {
    @ViewBuilder
    func scrollClipDisabledIfAvailable() -> some View {
        if #available(iOS 17.0, *) {
            scrollClipDisabled()
        } else {
            self
        }
    }
}
