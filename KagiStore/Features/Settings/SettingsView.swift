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

    @State private var searchText = ""
    @State private var showResetConfirm = false
    @State private var shareItems: [Any]?
    @State private var statusMessage: String?
    @State private var githubTokenDraft = ""
    @State private var githubTokenSaved = false
    @State private var localServerRunning = false
    @State private var updateNotice: String?
    @State private var updateURL: URL?
    @State private var showAnisetteSheet = false
    /// Spotlight indexing is opt-in; the default is off, and turning it off
    /// removes what was indexed rather than leaving a stale index behind.
    @AppStorage("kagi.spotlight.libraryIndexing") private var spotlightIndexing = false
    @State private var spotlightSummary: String?

    @State private var pendingStorageAction: StorageAction?

    private enum StorageAction: String, Identifiable {
        case exports
        case sourceCache
        case finishedDownloads
        case unusedPackages

        var id: String { rawValue }

        var title: String {
            switch self {
            case .exports: "Clear exports?"
            case .sourceCache: "Clear source cache?"
            case .finishedDownloads: "Clear finished download history?"
            case .unusedPackages: "Remove unused packages?"
            }
        }

        var message: String {
            switch self {
            case .exports: "Exported files in the KagiStore workspace will be deleted. This cannot be undone."
            case .sourceCache: "Cached source data will be deleted and fetched again on the next refresh."
            case .finishedDownloads:
                "Finished, failed, and cancelled download records will be removed. Downloaded package files remain available; active transfers are not affected."
            case .unusedPackages: "Only package files not referenced by any Library entry will be removed."
            }
        }

        var actionTitle: String {
            switch self {
            case .exports: "Clear exports"
            case .sourceCache: "Clear source cache"
            case .finishedDownloads: "Clear finished download history"
            case .unusedPackages: "Remove unused packages"
            }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                if let persistenceError = settingsStore.persistenceError {
                    Section {
                        Label(persistenceError, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(Theme.danger)
                    }
                }

                if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    SettingsHomeView()

                    Section("Preferences") {
                        settingsCategoryLink(
                            "Appearance",
                            subtitle: "Theme, font and tint",
                            icon: "paintpalette"
                        ) {
                            Form { appearanceSection }
                        }
                        settingsCategoryLink(
                            "Store & Sources",
                            subtitle: "Refresh policy and source updates",
                            icon: "rectangle.stack"
                        ) {
                            Form { refreshSection }
                        }
                    }

                    Section("App Management") {
                        settingsCategoryLink(
                            "Downloads & Queue",
                            subtitle: "Network, verification and automatic signing",
                            icon: "arrow.down.circle"
                        ) {
                            Form { downloadsSection }
                        }
                    }

                    Section("Signing & Accounts") {
                        settingsCategoryLink(
                            "Signing Preferences",
                            subtitle: "Signing engine, Anisette and credentials",
                            icon: "signature"
                        ) {
                            Form { signingSection }
                        }
                    }

                    Section("Installation & Devices") {
                        settingsCategoryLink(
                            "Installation Methods",
                            subtitle: "Tunnel availability, OTA and export",
                            icon: "iphone.and.arrow.down"
                        ) {
                            Form {
                                installSection
                                LoopbackResponderSection()
                                Section {
                                    FixConnectionEntryRow()
                                } header: {
                                    Text("Connection")
                                } footer: {
                                    Text(
                                        "Checks the network, pairing record, loopback tunnel and Anisette server, then identifies the failing component."
                                    )
                                }
                            }
                        }
                    }

                    Section("Data & Security") {
                        settingsCategoryLink(
                            "Backup & Restore",
                            subtitle: "Encrypted backups and recovery",
                            icon: "lock.doc"
                        ) {
                            Form { backupSection }
                        }
                        settingsCategoryLink(
                            "Storage",
                            subtitle: "Workspace usage and cleanup",
                            icon: "externaldrive"
                        ) {
                            Form { storageSection }
                        }
                    }

                    Section("Support & Advanced") {
                        settingsCategoryLink(
                            "Guides",
                            subtitle: "Setup and troubleshooting",
                            icon: "book"
                        ) {
                            Form { guidesSection }
                        }
                        settingsCategoryLink(
                            "Developer & GitHub",
                            subtitle: "Repository credentials",
                            icon: "chevron.left.forwardslash.chevron.right"
                        ) {
                            Form { githubSection }
                        }
                        settingsCategoryLink(
                            "Diagnostics & Logs",
                            subtitle: "Export app state and diagnostic logs",
                            icon: "waveform.path"
                        ) {
                            Form { diagnosticsSection }
                        }
                        settingsCategoryLink(
                            "About KagiStore",
                            subtitle: "Version, updates and reset",
                            icon: "info.circle"
                        ) {
                            Form { infoSection }
                        }
                    }
                } else {
                    if matchesSettingsSearch("home quick actions devices build version feature flags") {
                        SettingsHomeView()
                    }
                    if matchesSettingsSearch("appearance theme font tint oled haptics") {
                        appearanceSection
                    }
                    if matchesSettingsSearch("sources refresh automatic manual news repository") {
                        refreshSection
                    }
                    if matchesSettingsSearch("downloads cellular sha-256 checksum signed packages auto sign size guard clipboard") {
                        downloadsSection
                    }
                    if matchesSettingsSearch("signing mode certificates profiles anisette apple account api key") {
                        signingSection
                    }
                    if matchesSettingsSearch("install installation tunnel ota export local server trust profile") {
                        installSection
                    }
                    if matchesSettingsSearch("connectivity loopback responder server") {
                        LoopbackResponderSection()
                    }
                    if matchesSettingsSearch("guides help documentation instructions") {
                        guidesSection
                    }
                    if matchesSettingsSearch("connection network pairing tunnel anisette fix") {
                        Section {
                            FixConnectionEntryRow()
                        } header: {
                            Text("Connection")
                        } footer: {
                            Text(
                                "Checks the network, the pairing record, the loopback tunnel and the Anisette server, and fixes whichever one is failing."
                            )
                        }
                    }
                    if matchesSettingsSearch("backup restore encrypted passphrase files") {
                        backupSection
                    }
                    if matchesSettingsSearch("storage exports cache downloads packages cleanup") {
                        storageSection
                    }
                    if matchesSettingsSearch("github token credential repository") {
                        githubSection
                    }
                    if matchesSettingsSearch("diagnostics logs self test errors report") {
                        diagnosticsSection
                    }
                    if matchesSettingsSearch("about version update reset app information") {
                        infoSection
                    }
                }
            }
            .navigationTitle("Settings")
            .searchable(
                text: $searchText,
                placement: .navigationBarDrawer(displayMode: .automatic),
                prompt: "Search Settings"
            )
            .onAppear {
                if updateNotice == nil {
                    Task { await checkForUpdate() }
                }
                Task { await measureStorage() }
            }
            .task { await refreshStoredGitHubToken() }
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
                Text(
                    "All preferences return to their defaults. Sources, libraries, and certificates are untouched."
                )
            }
            .confirmationDialog(
                pendingStorageAction?.title ?? "Remove stored data?",
                isPresented: Binding(
                    get: { pendingStorageAction != nil },
                    set: { if !$0 { pendingStorageAction = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let action = pendingStorageAction {
                    Button(action.actionTitle, role: .destructive) {
                        clearStorage(action)
                    }
                }
                Button("Cancel", role: .cancel) {
                    pendingStorageAction = nil
                }
            } message: {
                Text(pendingStorageAction?.message ?? "")
            }
            .sheet(isPresented: $showAnisetteSheet) {
                AnisetteServerSheet(
                    serverURLString: Binding(
                        get: { settingsStore.anisetteServerURL?.absoluteString ?? "" },
                        set: { settingsStore.anisetteServerURL = URL(string: $0) }
                    )
                )
                .kagiEnvironment()
            }
        }
        .kagiEnvironment()
    }

    private func settingsCategoryLink<Destination: View>(
        _ title: String,
        subtitle: String,
        icon: String,
        @ViewBuilder destination: () -> Destination
    ) -> some View {
        NavigationLink {
            destination()
                .kagiEnvironment()
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 36, height: 36)
                    .background(
                        Theme.cardBackground,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.body)
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("settings.category.\(title)")
        .simultaneousGesture(
            TapGesture().onEnded { AppHaptics.selection() }
        )
    }

    private func matchesSettingsSearch(_ keywords: String) -> Bool {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || keywords.localizedStandardContains(query)
    }

    private var appearanceSection: some View {
        Section {
            NavigationLink {
                AnyView(AppearanceView())
                    .kagiEnvironment()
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
                    set: { environment.clipboardWatcher.setAutoDetect($0) })
            ) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Auto-Detect Copied Links")
                    Text(
                        "Offer an import when an IPA, a source repository, or a KagiStore link is copied. "
                            + "Off by default: leaving it off keeps iOS from showing a paste prompt when the app launches. "
                            + "You can always paste on demand from the + menu or a link field."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("settings.clipboardAutoDetect")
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
                    VStack(alignment: .leading, spacing: 2) {
                        Text(selection.displayName)
                        Text(selection.summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .tag(selection)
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
            LabeledContent(
                "Native Apple accounts",
                value: "\(signingStore.nativeAppleSessions.count)")
            Text(
                "Sign in and manage native Apple sessions from Profile Hub → Accounts. "
                    + "The sign-in runs on this device through the native GrandSlam exchange and Anisette headers; credentials are stored in the Keychain, never sent to a relay."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            NavigationLink("App Store Connect API key") {
                AppStoreConnectAPIKeyView(vault: environment.credentialVault)
                    .kagiEnvironment()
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
                    .disabled(!RemotePairingPacketTunnelController.providerExtensionIsEmbedded)
                Text("OTA").tag(InstallRequest.Channel.ota)
                Text("Export").tag(InstallRequest.Channel.export)
            }
            LabeledContent(
                "Direct device transport",
                value: RemotePairingPacketTunnelController.providerExtensionIsEmbedded
                    ? "Packet Tunnel Provider embedded"
                    : "Provider extension missing")
            Text(
                "Direct installation requires a saved RemotePairing device record, a user-confirmed peer fingerprint, a nearby device advertisement, and a live authenticated provider session. The provider and Apple entitlement must be accepted by the signed build before connection can succeed."
            )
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
                    "The local server supports the on-device OTA handoff after its trust profile is installed. Direct device installation uses the embedded Packet Tunnel Provider and remains gated by peer authentication and the signed Network Extension entitlement."
                )
                Text("Certificate trust: \(localInstallTrust.message)")
                Text("Tunnel unavailable: \(directInstallAvailability.message)")
            }
        }
    }

    private var directInstallAvailability: DirectDeviceInstallAvailability {
        DeviceRuntimeCapabilities.current.directDeviceInstallAvailability(
            transportConfigured: RemotePairingPacketTunnelController.providerExtensionIsEmbedded)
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

    /// The pages that explain what the previous sections do. Each row opens the
    /// published page for that subject, so the instructions in Settings are the
    /// same ones on the site — nobody has to reconcile two copies of a command.
    private var guidesSection: some View {
        Section {
            ForEach(PublishedGuides.settingsRows, id: \.self) { guide in
                if let url = PublishedGuides.url(for: guide) {
                    Link(destination: url) {
                        GuideRow(guide: guide)
                    }
                    .accessibilityIdentifier("settings.guide.\(guide.rawValue)")
                }
            }
        } header: {
            Text("Guides")
        } footer: {
            Text("These open the KagiStore site in your browser. The app works offline; the guides need a connection the first time.")
        }
    }

    /// One guide row: title, what the page covers, and the address it opens.
    private struct GuideRow: View {
        let guide: PublishedGuide

        var body: some View {
            VStack(alignment: .leading, spacing: 3) {
                Label(guide.title, systemImage: "book")
                    .font(.subheadline.weight(.medium))
                Text(guide.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var backupSection: some View {
        Section {
            NavigationLink {
                AnyView(BackupView())
                    .kagiEnvironment()
            } label: {
                Label("Backup & Restore", systemImage: "lock.doc")
            }
        } header: {
            Text("Backup")
        } footer: {
            Text("Backups are encrypted with a passphrase before export. The passphrase is never saved by KagiStore.")
        }
    }

    /// Filled by `measureStorage`, never by the body: the section used to
    /// enumerate five workspace folders on every render.
    @State private var storageSlices: [StorageSlice] = []

    private func measureStorage() async {
        // The workspace URL is read on the main actor and handed to the detached
        // measurement, because `AppEnvironment` is main-actor isolated and the
        // enumeration itself must not run there.
        let workspace = AppEnvironment.workspaceDirectory
        storageSlices = await Task.detached(priority: .utility) {
            Self.storageSlices(workspace: workspace)
        }.value
    }

    private var storageSection: some View {
        Section {
            Toggle("Index library in Spotlight", isOn: $spotlightIndexing)
                .onChange(of: spotlightIndexing) { _, enabled in
                    Task { await syncSpotlight(enabled: enabled) }
                }
                .accessibilityIdentifier("settings.spotlightIndexing")
            if let spotlightSummary {
                Text(spotlightSummary)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            ForEach(storageSlices, id: \.label) { slice in
                LabeledContent(slice.label) {
                    Text(
                        ByteCountFormatter.string(
                            fromByteCount: slice.size,
                            countStyle: .file)
                    )
                    .font(.subheadline)
                }
            }
            Button("Clear exports", role: .destructive) {
                pendingStorageAction = .exports
            }
            Button("Clear source cache", role: .destructive) {
                pendingStorageAction = .sourceCache
            }
            Button("Clear finished download history", role: .destructive) {
                pendingStorageAction = .finishedDownloads
            }
            Button("Remove unused packages", role: .destructive) {
                pendingStorageAction = .unusedPackages
            }
        } header: {
            Text("Storage")
        } footer: {
            Text(
                "Exports, cached feeds, and finished downloads can always be fetched again. Unused packages are files no library entry points at."
            )
        }
    }

    private func clearStorage(_ action: StorageAction) {
        pendingStorageAction = nil
        switch action {
        case .exports:
            Self.clear(
                directory: AppEnvironment.workspaceDirectory
                    .appendingPathComponent("Exports", isDirectory: true))
            statusMessage = "Exports cleared."
        case .sourceCache:
            Self.clear(
                directory: AppEnvironment.workspaceDirectory
                    .appendingPathComponent("Sources", isDirectory: true))
            statusMessage = "Source cache cleared; feeds refresh on next fetch."
        case .finishedDownloads:
            // The Downloads directory also contains destinations reserved by
            // active transfers. Clear through the queue owner so only terminal
            // rows and their completed files are removed.
            downloadStore.clearFinished()
            statusMessage = "Finished download history cleared. Downloaded package files were kept."
        case .unusedPackages:
            let removed = removeUnusedPackages()
            statusMessage =
                removed == 0
                ? "No unused packages found."
                : "Removed \(removed) unused package(s)."
        }
        Task { await measureStorage() }
    }

    /// One top-level bucket of the workspace with its byte total.
    private struct StorageSlice: Sendable {
        let label: String
        let size: Int64
    }

    nonisolated private static func directorySize(_ url: URL) -> Int64 {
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

    nonisolated private static func storageSlices(workspace: URL) -> [StorageSlice] {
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

    /// True when a token is in the vault, read defensively.
    ///
    /// `contains` is the cheap question — it does not hand back the secret — and
    /// any failure is treated as "not saved" rather than propagating, so the row
    /// renders instead of the screen failing.
    private func refreshStoredGitHubToken() async {
        let vault = environment.credentialVault
        let key = AppEnvironment.githubTokenKey
        let saved = vault.contains(key)
        githubTokenSaved = saved
        guard saved, environment.sourceClient.githubToken == nil else { return }
        environment.sourceClient.githubToken = (try? vault.readString(forKey: key)).flatMap { token in
            token.isEmpty ? nil : token
        }
    }

    private func removeGitHubToken() {
        try? environment.credentialVault.delete(forKey: AppEnvironment.githubTokenKey)
        environment.sourceClient.githubToken = nil
        githubTokenSaved = false
        githubTokenDraft = ""
    }

    /// Where a recognised failure's fix lives, in this app's own navigation.
    ///
    /// Every mapping lands on a screen that can actually change the thing the
    /// remedy describes — an Apple ID session, a machine identity, a certificate,
    /// the signing mode, storage, or the connection checks.
    private func openDiagnosticFix(_ remedy: DiagnosticErrorTranslator.Remedy) {
        switch remedy {
        case .reauthenticateAppleID:
            environment.profileRequest = ProfileSheetRequest(target: .accounts)
        case .rotateAnisette:
            showAnisetteSheet = true
        case .refreshDevelopmentProfile, .dropBundleExtensions, .reviewSigningMode:
            environment.profileRequest = ProfileSheetRequest(target: .signing)
        case .replaceCertificate:
            environment.profileRequest = ProfileSheetRequest(target: .certificates)
        case .openConnectionChecks, .reimportPairingRecord:
            environment.profileRequest = ProfileSheetRequest(target: .installation)
        case .waitForCooldown, .inspectLogs:
            // Nothing to open: the cooldown ends on its own and the log is
            // already on screen.
            break
        case .freeStorage:
            environment.profileRequest = ProfileSheetRequest(target: .settings)
        }
    }

    /// The log screen, one tap from where a person looks when something failed.
    /// A NavigationLink destination still needs the stores injected: it is a new
    /// subtree, and a destination that reads an unregistered store traps on the
    /// first frame rather than showing an empty log.
    private var diagnosticsSection: some View {
        Section {
            NavigationLink {
                SelfTestRunnerView()
                    .kagiEnvironment()
            } label: {
                Label("Self-Test", systemImage: "checkmark.seal")
            }
            .accessibilityIdentifier("settings.selfTest")
            NavigationLink {
                // The host knows how to route, so each recognised failure gets a
                // button that opens the screen which fixes it.
                DiagnosticLogsView(onFix: openDiagnosticFix)
                    .kagiEnvironment()
            } label: {
                Label("Diagnostic Logs", systemImage: "text.alignleft")
            }
            .accessibilityIdentifier("settings.diagnosticLogs")
        } header: {
            Text("Diagnostics")
        } footer: {
            Text(
                "Runtime steps, Apple ID and portal answers, imports, signing and network lines — with passwords, tokens and emails redacted. Copy the whole log or share it as a .txt file."
            )
        }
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

    /// Mirrors the library into Spotlight, off the main actor.
    @MainActor
    private func syncSpotlight(enabled: Bool) async {
        let items = libraryStore.entries.map { entry in
            LibrarySpotlightIndexer.Item(
                bundleIdentifier: entry.bundleIdentifier,
                name: entry.name,
                version: entry.versionString,
                keywords: [entry.origin == .file ? "imported" : "source"])
        }
        let summary = await LibrarySpotlightIndexer.sync(items, enabled: enabled)
        if let reason = summary.skippedReason {
            spotlightSummary = reason
        } else {
            spotlightSummary =
                summary.indexed == 0
                ? "No library apps are indexed."
                : "Indexed \(summary.indexed) app(s) for Spotlight."
        }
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
