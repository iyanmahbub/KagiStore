//
//  SettingsView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import UIKit
import KagiStoreKit

/// Preferences: appearance, refresh, downloads, signing, and more.
struct SettingsView: View {
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var sourceStore: SourceStore
    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var signingStore: SigningStore
    @EnvironmentObject private var downloadStore: DownloadStore
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var appearance: AppearanceStore

    @State private var showResetConfirm = false
    @State private var shareItems: [Any]?
    @State private var statusMessage: String?
    @State private var githubTokenDraft = ""
    @State private var githubTokenSaved = false
    @State private var localServerRunning = false
    @State private var updateNotice: String?
    @State private var updateURL: URL?
    @State private var showAnisetteSheet = false

    var body: some View {
        NavigationStack {
            Form {
                SettingsHomeView()
                if let persistenceError = settingsStore.persistenceError {
                    Section {
                        Label(persistenceError, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(Theme.danger)
                    }
                }
                appearanceSection
                refreshSection
                downloadsSection
                signingSection
                installSection
                backupSection
                storageSection
                githubSection
                infoSection
            }
            .navigationTitle("Settings")
            .onAppear {
                if updateNotice == nil {
                    Task { await checkForUpdate() }
                }
            }
            .sheet(
                isPresented: Binding(
                    get: { shareItems != nil },
                    set: { if !$0 { shareItems = nil } }
                )
            ) {
                if let shareItems {
                    ShareSheet(items: shareItems)
                }
            }
            .alert(
                "Backup",
                isPresented: Binding(
                    get: { statusMessage != nil },
                    set: { if !$0 { statusMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(statusMessage ?? "")
            }
            .alert("Reset settings", isPresented: $showResetConfirm) {
                Button("Reset", role: .destructive) {
                    settingsStore.reset()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("All preferences return to their defaults. Sources, libraries, and certificates are untouched.")
            }
        }
    }

    private var appearanceSection: some View {
        Section {
            NavigationLink {
                AnyView(AppearanceView())
            } label: {
                HStack {
                    Text("Theme, font & tint")
                    Spacer()
                    Text(appearance.visualTheme.titleKey)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Appearance")
        }
    }

    private var refreshSection: some View {
        Section {
            Picker("Source refresh", selection: $settingsStore.refreshPolicy) {
                Text("Manual only").tag(StoreConfiguration.RefreshPolicy.manual)
                Text("When the app opens").tag(StoreConfiguration.RefreshPolicy.automatic)
                Text("Keep them always fresh").tag(StoreConfiguration.RefreshPolicy.aggressive)
            }
            Button("Refresh sources now") {
                Task { await sourceStore.refreshAll() }
            }
            if sourceStore.isRefreshing {
                LabeledContent("Refreshing…") {
                    ProgressView()
                }
            } else if let newest = sourceStore.records.compactMap(\.lastRefreshed).max() {
                LabeledContent("Last refresh", value: Theme.shortDate(newest))
            }
        } header: {
            Text("Sources")
        } footer: {
            Text(
                "Automatic checks enabled sources when the app is active: daily for ‘When the app opens’, or every 15 minutes for ‘Keep them always fresh’. Manual only disables automatic checks. iOS background refresh is not guaranteed."
            )
        }
    }

    private var downloadsSection: some View {
        Section {
            Toggle(
                "Allow cellular downloads",
                isOn: $settingsStore.allowsCellularDownloads)
            Toggle(
                "Verify SHA-256 checksums",
                isOn: $settingsStore.verifiesDownloads)
            Toggle(
                "Keep signed packages",
                isOn: $settingsStore.retainsSignedPackages)
            Toggle(isOn: $settingsStore.useNovaDNSDynamic) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("NovaDNS Dynamic PPQ")
                    Text(
                        "Requests PPQ activation every 10 seconds during tunnel or OTA installs. If NovaDNS is unavailable, installation continues normally."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: $settingsStore.automaticallySignPackages) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Auto-sign imported and downloaded apps")
                    Text(
                        "Queues the existing signing pipeline and exports the signed IPA. It never installs automatically; check Activity for failures."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            Toggle(
                isOn: Binding(
                    get: { settingsStore.configuration.enforcesDownloadLimit },
                    set: { settingsStore.configuration.enforcesDownloadLimit = $0 })
            ) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Size guard")
                    Text(
                        "Refuse downloads larger than \(ByteCountFormatter.string(fromByteCount: DownloadManager.defaultByteLimit, countStyle: .file))."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .onChange(of: settingsStore.configuration.enforcesDownloadLimit) { _, enabled in
                let limit: Int64? = enabled ? DownloadManager.defaultByteLimit : nil
                Task { await environment.downloadManager.setByteLimit(limit) }
            }
            Toggle(
                isOn: Binding(
                    get: { environment.clipboardWatcher.isEnabled },
                    set: { environment.clipboardWatcher.setEnabled($0) })
            ) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Clipboard IPA imports")
                    Text("Offer a one-time import when a direct IPA link is copied.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Downloads")
        }
    }

    private var signingSection: some View {
        Section {
            Picker(
                "Signing Mode",
                selection: Binding(
                    get: { settingsStore.configuration.signingMode },
                    set: { settingsStore.setSigningMode($0) })
            ) {
                ForEach(SigningBackendSelection.allCases, id: \.self) { selection in
                    Text(selection.displayName).tag(selection)
                }
            }

            Button {
                showAnisetteSheet = true
            } label: {
                HStack {
                    Text("Anisette server")
                    Spacer()
                    Text(settingsStore.anisetteServerURL?.host ?? "Not configured")
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .sheet(isPresented: $showAnisetteSheet) {
                AnisetteServerSheet(
                    serverURLString: Binding(
                        get: { settingsStore.anisetteServerURL?.absoluteString ?? "" },
                        set: { settingsStore.anisetteServerURL = URL(string: $0) }
                    ))
            }

            LabeledContent(
                "Native Apple accounts",
                value: "\(signingStore.nativeAppleSessions.count)")
            Text(
                "Sign in and manage native Apple sessions from Profile Hub → Accounts. "
                    + "Apple ID credentials are not sent to a relay. Full session refresh and remote revocation remain unavailable until their authenticated contracts are verified."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            NavigationLink("App Store Connect API key") {
                AppStoreConnectAPIKeyView(vault: environment.credentialVault)
            }
            Toggle(
                "Recheck Library signing readiness when the app becomes active",
                isOn: Binding(
                    get: { settingsStore.configuration.expiryRecheckOnActive },
                    set: { settingsStore.configuration.expiryRecheckOnActive = $0 })
            )
            .accessibilityHint("Recomputes local certificate and profile readiness; it does not contact Apple or a device.")

            LabeledContent(
                "Certificates",
                value: "\(signingStore.identities.count)")
            LabeledContent(
                "Profiles",
                value: "\(signingStore.profiles.count)")
        } header: {
            Text("Signing")
        } footer: {
            Text(
                "Imported .p12 certificates and profiles support local signing without an Apple Account. Native Apple ID sessions are managed separately in Accounts."
            )
        }
    }

    private var installSection: some View {
        Section {
            Picker("Default channel", selection: $settingsStore.preferredChannel) {
                Text("Tunnel")
                    .tag(InstallRequest.Channel.tunnel)
                    .disabled(directInstallAvailability != .available)
                Text("OTA").tag(InstallRequest.Channel.ota)
                Text("Export").tag(InstallRequest.Channel.export)
            }
            LabeledContent("Direct device transport", value: "Unavailable")
            Text("This build has no WireGuard responder or authenticated RemotePairing/RSD installation adapter. KagiStore will not generate a VPN profile with an unbacked responder key. Use OTA handoff or signed IPA export until an authenticated transport is available.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("settings.install.transportUnavailable")
            Toggle(
                "Local install server",
                isOn: Binding(
                    get: { localServerRunning },
                    set: { running in
                        if running {
                            startLocalServer()
                        } else {
                            environment.installServer.stop()
                            localServerRunning = false
                        }
                    }
                ))
            Button("Export trust profile…") {
                exportTrustProfile()
            }
            LabeledContent(
                "Certificate trust",
                value: localInstallTrust.isTrusted ? "Trusted" : "Not trusted yet")
        } header: {
            Text("Install")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text(
                    "The local server supports the on-device OTA handoff after its trust profile is installed. It does not provide an authenticated RemotePairing/RSD device transport; direct device installation remains unavailable."
                )
                Text("Certificate trust: \(localInstallTrust.message)")
                Text("Tunnel unavailable: \(directInstallAvailability.message)")
            }
        }
    }

    private var directInstallAvailability: DirectDeviceInstallAvailability {
        DeviceRuntimeCapabilities.current.directDeviceInstallAvailability(
            transportConfigured: false)
    }

    /// Evaluation is cheap and local, but it touches the keychain, so it is read
    /// once per body evaluation rather than on every row.
    private var localInstallTrust: LocalInstallTrust.Status {
        LocalInstallTrust.evaluate()
    }

    private func startLocalServer() {
        do {
            let identity = try LocalInstallCA.serverIdentity()
            try environment.installServer.start(identity: identity.identity)
            localServerRunning = true
        } catch {
            localServerRunning = false
            statusMessage = "The local install server could not start: \(error.localizedDescription)"
        }
    }

    private func exportTrustProfile() {
        do {
            let profile = try LocalInstallCA.trustProfile()
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("KagiStore-Local-Install-CA.mobileconfig")
            try profile.write(to: url, options: .atomic)
            shareItems = [url]
        } catch {
            statusMessage = "The trust profile could not be created: \(error.localizedDescription)"
        }
    }

    private var backupSection: some View {
        Section {
            NavigationLink {
                AnyView(BackupView())
            } label: {
                Label("Backup & Restore", systemImage: "lock.doc")
            }
        } header: {
            Text("Backup")
        } footer: {
            Text("Backups are encrypted with a passphrase before export. The passphrase is never saved by KagiStore.")
        }
    }

    private var storageSection: some View {
        Section {
            ForEach(Self.storageSlices(), id: \.label) { slice in
                LabeledContent(slice.label) {
                    Text(
                        ByteCountFormatter.string(
                            fromByteCount: slice.size,
                            countStyle: .file)
                    )
                    .font(.subheadline)
                }
            }
            Button("Clear exports") {
                Self.clear(
                    directory: AppEnvironment.workspaceDirectory
                        .appendingPathComponent("Exports", isDirectory: true))
                statusMessage = "Exports cleared."
            }
            Button("Clear source cache") {
                Self.clear(
                    directory: AppEnvironment.workspaceDirectory
                        .appendingPathComponent("Sources", isDirectory: true))
                statusMessage = "Source cache cleared; feeds refresh on next fetch."
            }
            Button("Clear finished downloads") {
                Self.clear(
                    directory: AppEnvironment.workspaceDirectory
                        .appendingPathComponent("Downloads", isDirectory: true))
                statusMessage = "Finished downloads cleared."
            }
            Button("Remove unused packages") {
                let removed = removeUnusedPackages()
                statusMessage =
                    removed == 0
                    ? "No unused packages found."
                    : "Removed \(removed) unused package(s)."
            }
        } header: {
            Text("Storage")
        } footer: {
            Text(
                "Exports, cached feeds, and finished downloads can always be fetched again. Unused packages are files no library entry points at."
            )
        }
    }

    /// One top-level bucket of the workspace with its byte total.
    private struct StorageSlice {
        let label: String
        let size: Int64
    }

    private static func directorySize(_ url: URL) -> Int64 {
        guard
            let enumerator = FileManager.default.enumerator(
                at: url, includingPropertiesForKeys: [.fileSizeKey])
        else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey])
            total += Int64(values?.fileSize ?? 0)
        }
        return total
    }

    private static func storageSlices() -> [StorageSlice] {
        let workspace = AppEnvironment.workspaceDirectory
        let named = [
            ("Exports", "Exports"),
            ("Downloads", "Downloads"),
            ("Sources", "Source cache"),
        ]
        var slices: [StorageSlice] = named.map { folder, label in
            StorageSlice(
                label: label,
                size: directorySize(
                    workspace
                        .appendingPathComponent(folder, isDirectory: true)))
        }
        // Loose files at the workspace root are kept packages.
        let root =
            (try? FileManager.default.contentsOfDirectory(
                at: workspace, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        var packages: Int64 = 0
        for url in root
        where
            (try? url.resourceValues(
                forKeys: [.isDirectoryKey]))?.isDirectory != true
        {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey])
            packages += Int64(values?.fileSize ?? 0)
        }
        slices.append(StorageSlice(label: "Kept packages", size: packages))
        return slices
    }

    private static func clear(directory: URL) {
        let contents =
            (try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil)) ?? []
        for item in contents {
            try? FileManager.default.removeItem(at: item)
        }
    }

    /// Deletes workspace files no library entry still points at.
    private func removeUnusedPackages() -> Int {
        let workspace = AppEnvironment.workspaceDirectory
        let referenced = Set(
            libraryStore.entries.compactMap(\.packageURL)
                .map { $0.standardizedFileURL.path })
        let root =
            (try? FileManager.default.contentsOfDirectory(
                at: workspace, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        var removed = 0
        for url in root {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
            guard values?.isDirectory != true,
                !referenced.contains(url.standardizedFileURL.path)
            else { continue }
            // Leave the operational folders alone; their contents are
            // managed by the buttons above.
            if ["Exports", "Downloads", "Sources"].contains(url.lastPathComponent) {
                continue
            }
            if (try? FileManager.default.removeItem(at: url)) != nil {
                removed += 1
            }
        }
        return removed
    }

    private var githubSection: some View {
        GitHubSettingsView(
            tokenDraft: $githubTokenDraft,
            isSaved: githubTokenSaved,
            onSave: saveGitHubToken,
            onRemove: removeGitHubToken)
    }

    /// Persists the token in the credential vault and attaches it to the
    /// shared source client immediately.
    private func saveGitHubToken() {
        let token = githubTokenDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return }
        do {
            try environment.credentialVault.store(
                string: token,
                forKey: AppEnvironment.githubTokenKey)
            environment.sourceClient.githubToken = token
            githubTokenSaved = true
            githubTokenDraft = ""
        } catch {
            statusMessage = "Could not save the token: \(error.localizedDescription)"
        }
    }

    private func removeGitHubToken() {
        try? environment.credentialVault.delete(forKey: AppEnvironment.githubTokenKey)
        environment.sourceClient.githubToken = nil
        githubTokenSaved = false
        githubTokenDraft = ""
    }

    private var infoSection: some View {
        AboutView(
            updateNotice: updateNotice,
            updateURL: updateURL,
            onOpenUpdate: {
                if let updateURL { UIApplication.shared.open(updateURL) }
            },
            onExportDiagnostics: { shareItems = [diagnosticsText()] },
            onReset: { showResetConfirm = true })
    }

    // MARK: - Diagnostics and updates

    private func diagnosticsText() -> String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        var lines: [String] = [
            "KagiStore diagnostics",
            "Version \(version) (\(build))",
            "System \(UIDevice.current.systemName) \(UIDevice.current.systemVersion)",
            "Sources \(sourceStore.records.count) (\(sourceStore.records.filter(\.isEnabled).count) enabled)",
            "Library entries \(libraryStore.entries.count)",
            "Certificates \(signingStore.identities.count), profiles \(signingStore.profiles.count)",
            "Downloads \(downloadStore.items.count)",
            "Local install server \(environment.installServer.isRunning ? "running" : "stopped")",
        ]
        for event in environment.installServer.recentEvents {
            lines.append("  server \(event.status) \(event.path)")
        }
        lines.append("")
        lines.append("--- Log ---")
        lines.append(StoreLog.shared.exportText())
        return lines.joined(separator: "\n")
    }

    private func checkForUpdate() async {
        guard
            let feedString = Bundle.main.object(
                forInfoDictionaryKey: "KagiRepositoryFeedURL") as? String,
            let feedURL = URL(string: feedString),
            let (data, response) = try? await URLSessionHTTPClient().data(
                for: URLRequest(url: feedURL), maximumSize: 2 * 1_024 * 1_024),
            response.statusCode == 200,
            let feed = try? JSONDecoder().decode(RepositoryFeed.self, from: data),
            let latest = feed.apps.first?.version,
            let current = Bundle.main.object(
                forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
            VersionNumber(latest) > VersionNumber(current)
        else { return }
        updateNotice = "Version \(latest) is available"
        updateURL =
            feed.apps.first.flatMap { app in
                app.website.flatMap(URL.init(string:)) ?? app.downloadURL.flatMap(URL.init(string:))
            }
            ?? BrandingConfiguration.repositoryURL.flatMap {
                URL(string: $0)?.appendingPathComponent("releases")
            }
    }

    /// The repository feed this build checks for its own updates.
    private struct RepositoryFeed: Decodable {
        struct App: Decodable {
            let version: String?
            let downloadURL: String?
            let website: String?
        }
        let apps: [App]
    }
}
