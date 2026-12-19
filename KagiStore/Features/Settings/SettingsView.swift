import SwiftUI
import UIKit
import KagiStoreKit
import UniformTypeIdentifiers

/// Preferences: appearance, refresh, downloads, signing, and more.
struct SettingsView: View {
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var sourceStore: SourceStore
    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var signingStore: SigningStore
    @EnvironmentObject private var downloadStore: DownloadStore
    @EnvironmentObject private var environment: AppEnvironment

    @State private var showResetConfirm = false
    @State private var loopbackConfig: String?
    @State private var shareItems: [Any]?
    @State private var statusMessage: String?
    @State private var showBackupImporter = false
    @State private var githubTokenDraft = ""
    @State private var githubTokenSaved = false
    @State private var localServerRunning = false
    @State private var updateNotice: String?
    @State private var updateURL: URL?

    var body: some View {
        NavigationStack {
            Form {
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
            .sheet(isPresented: Binding(
                get: { loopbackConfig != nil },
                set: { if !$0 { loopbackConfig = nil } }
            )) {
                if let loopbackConfig {
                    LoopbackView(generatedConfiguration: loopbackConfig)
                }
            }
            .sheet(isPresented: Binding(
                get: { shareItems != nil },
                set: { if !$0 { shareItems = nil } }
            )) {
                if let shareItems {
                    ShareSheet(items: shareItems)
                }
            }
            .fileImporter(isPresented: $showBackupImporter,
                          allowedContentTypes: [.zip]) { result in
                guard case .success(let url) = result else { return }
                Task { await restoreBackup(from: url) }
            }
            .alert("Backup", isPresented: Binding(
                get: { statusMessage != nil },
                set: { if !$0 { statusMessage = nil } }
            )) {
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
            Picker("Appearance", selection: $settingsStore.appearance) {
                Text("System").tag(StoreConfiguration.Appearance.system)
                Text("Light").tag(StoreConfiguration.Appearance.light)
                Text("Dark").tag(StoreConfiguration.Appearance.dark)
            }
            Toggle("Show source news",
                   isOn: $settingsStore.showsSourceNews)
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
            Text("The repository feed URL is fixed at build time and always refreshed alongside your own sources.")
        }
    }

    private var downloadsSection: some View {
        Section {
            Toggle("Allow cellular downloads",
                   isOn: $settingsStore.allowsCellularDownloads)
            Toggle("Verify SHA-256 checksums",
                   isOn: $settingsStore.verifiesDownloads)
            Toggle("Keep signed packages",
                   isOn: $settingsStore.retainsSignedPackages)
            Toggle(isOn: Binding(get: { settingsStore.configuration.enforcesDownloadLimit },
                                 set: { settingsStore.configuration.enforcesDownloadLimit = $0 })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Size guard")
                    Text("Refuse downloads larger than \(ByteCountFormatter.string(fromByteCount: DownloadManager.defaultByteLimit, countStyle: .file)).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .onChange(of: settingsStore.configuration.enforcesDownloadLimit) { _, enabled in
                let limit: Int64? = enabled ? DownloadManager.defaultByteLimit : nil
                Task { await environment.downloadManager.setByteLimit(limit) }
            }
        } header: {
            Text("Downloads")
        }
    }

    private var signingSection: some View {
        Section {
            Picker("Signing Mode", selection: $settingsStore.configuration.signingMode) {
                Text("Automatic").tag(SigningBackendSelection.automatic)
                Text("Core").tag(SigningBackendSelection.core)
                Text("Standard").tag(SigningBackendSelection.standard)
                Text("Native").tag(SigningBackendSelection.native)
            }

            TextField("Anisette server", text: Binding(
                get: { settingsStore.anisetteServerURL?.absoluteString ?? "" },
                set: { settingsStore.anisetteServerURL = URL(string: $0) }
            ))
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()

            TextField("Account relay", text: Binding(
                get: { settingsStore.accountRelayURL?.absoluteString ?? "" },
                set: { settingsStore.accountRelayURL = URL(string: $0) }
            ))
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()

            LabeledContent("Certificates",
                           value: "\(signingStore.identities.count)")
            LabeledContent("Profiles",
                           value: "\(signingStore.profiles.count)")
        } header: {
            Text("Signing")
        } footer: {
            Text("Leave these empty to use only imported .p12 certificates and profiles — the fully local path.")
        }
    }

    private var installSection: some View {
        Section {
            Picker("Default channel", selection: $settingsStore.preferredChannel) {
                Text("Tunnel").tag(InstallRequest.Channel.tunnel)
                Text("OTA").tag(InstallRequest.Channel.ota)
                Text("Export").tag(InstallRequest.Channel.export)
            }
            Button("Generate loopback VPN configuration") {
                guard let keys = LoopbackTunnel.generateKeyPair() else {
                    loopbackConfig = nil
                    return
                }
                let tunnel = LoopbackTunnel(responderPublicKey: keys.publicKey)
                loopbackConfig = tunnel.wireGuardConfiguration()
            }
            Toggle("Local install server", isOn: Binding(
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
        } header: {
            Text("Install")
        } footer: {
            Text("The loopback configuration is generated on demand — KagiStore never runs a VPN in the background. The local server lets the OTA channel install from this device; export and install the trust profile once so the system accepts its certificate.")
        }
    }

    private func startLocalServer() {
        do {
            let identity = try LocalInstallCA.serverIdentity()
            try environment.installServer.start(identity: identity)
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
            Button("Export backup") {
                exportBackup()
            }
            Button("Restore backup…") {
                showBackupImporter = true
            }
        } header: {
            Text("Backup")
        } footer: {
            Text("A backup carries your sources, settings, and signing certificates — including private keys — so treat the file as sensitive. Restoring replaces what is stored now.")
        }
    }

    private var storageSection: some View {
        Section {
            ForEach(Self.storageSlices(), id: \.label) { slice in
                LabeledContent(slice.label) {
                    Text(ByteCountFormatter.string(fromByteCount: slice.size,
                                                   countStyle: .file))
                        .font(.subheadline)
                }
            }
            Button("Clear exports") {
                Self.clear(directory: AppEnvironment.workspaceDirectory
                    .appendingPathComponent("Exports", isDirectory: true))
                statusMessage = "Exports cleared."
            }
            Button("Clear source cache") {
                Self.clear(directory: AppEnvironment.workspaceDirectory
                    .appendingPathComponent("Sources", isDirectory: true))
                statusMessage = "Source cache cleared; feeds refresh on next fetch."
            }
            Button("Clear finished downloads") {
                Self.clear(directory: AppEnvironment.workspaceDirectory
                    .appendingPathComponent("Downloads", isDirectory: true))
                statusMessage = "Finished downloads cleared."
            }
            Button("Remove unused packages") {
                let removed = removeUnusedPackages()
                statusMessage = removed == 0
                    ? "No unused packages found."
                    : "Removed \(removed) unused package(s)."
            }
        } header: {
            Text("Storage")
        } footer: {
            Text("Exports, cached feeds, and finished downloads can always be fetched again. Unused packages are files no library entry points at.")
        }
    }

    /// One top-level bucket of the workspace with its byte total.
    private struct StorageSlice {
        let label: String
        let size: Int64
    }

    private static func directorySize(_ url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey])
            total += Int64(values?.fileSize ?? 0)
        }
        return total
    }

    private static func storageSlices() -> [StorageSlice] {
        let workspace = AppEnvironment.workspaceDirectory
        let named = [("Exports", "Exports"),
                     ("Downloads", "Downloads"),
                     ("Sources", "Source cache")]
        var slices: [StorageSlice] = named.map { folder, label in
            StorageSlice(label: label,
                         size: directorySize(workspace
                            .appendingPathComponent(folder, isDirectory: true)))
        }
        // Loose files at the workspace root are kept packages.
        let root = (try? FileManager.default.contentsOfDirectory(
            at: workspace, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        var packages: Int64 = 0
        for url in root where (try? url.resourceValues(
            forKeys: [.isDirectoryKey]))?.isDirectory != true {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey])
            packages += Int64(values?.fileSize ?? 0)
        }
        slices.append(StorageSlice(label: "Kept packages", size: packages))
        return slices
    }

    private static func clear(directory: URL) {
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil)) ?? []
        for item in contents {
            try? FileManager.default.removeItem(at: item)
        }
    }

    /// Deletes workspace files no library entry still points at.
    private func removeUnusedPackages() -> Int {
        let workspace = AppEnvironment.workspaceDirectory
        let referenced = Set(libraryStore.entries.compactMap(\.packageURL)
            .map { $0.standardizedFileURL.path })
        let root = (try? FileManager.default.contentsOfDirectory(
            at: workspace, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        var removed = 0
        for url in root {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
            guard values?.isDirectory != true,
                  !referenced.contains(url.standardizedFileURL.path) else { continue }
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
        Section("GitHub") {
            SecureField("Personal access token", text: $githubTokenDraft)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            HStack(spacing: 12) {
                Button("Save token") {
                    saveGitHubToken()
                }
                if githubTokenSaved {
                    Label("Saved", systemImage: "checkmark")
                        .font(.caption)
                        .foregroundStyle(Theme.success)
                }
                Spacer()
                if !githubTokenSaved || !githubTokenDraft.isEmpty {
                    Button("Remove", role: .destructive) {
                        removeGitHubToken()
                    }
                    .disabled(!githubTokenSaved && githubTokenDraft.isEmpty)
                }
            }
            .font(.subheadline)
            Text("Optional. Attached only to requests for GitHub hosts so private release feeds and higher rate limits work.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// Persists the token in the credential vault and attaches it to the
    /// shared source client immediately.
    private func saveGitHubToken() {
        let token = githubTokenDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return }
        do {
            try environment.credentialVault.store(string: token,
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
        Section("About") {
            LabeledContent("Version",
                           value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")
            LabeledContent("Build",
                           value: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1")
            if let updateNotice {
                Button {
                    if let updateURL {
                        UIApplication.shared.open(updateURL)
                    }
                } label: {
                    Label(updateNotice, systemImage: "arrow.down.circle.fill")
                        .font(.subheadline)
                }
                .tint(Theme.accent)
            }
            LabeledContent("Storage used") {
                Text(Self.storageSize())
                    .font(.subheadline)
            }
            Button("Export diagnostics") {
                shareItems = [diagnosticsText()]
            }
            Button("Reset settings", role: .destructive) {
                showResetConfirm = true
            }
        }
    }

    // MARK: - Backup

    private func exportBackup() {
        let sources = sourceStore.backupRecordsJSON()
        let settings = (try? JSONEncoder().encode(settingsStore.configuration)) ?? Data()
        let certificates = signingStore.exportableCertificates()
        do {
            let contents = BackupBundle.Contents(sourcesJSON: sources,
                                                 settingsJSON: settings,
                                                 certificates: certificates)
            let data = try BackupBundle.encode(contents)
            let stamp = ISO8601DateFormatter().string(from: Date())
                .replacingOccurrences(of: ":", with: "")
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("KagiStore-backup-\(stamp).zip")
            try data.write(to: url, options: .atomic)
            shareItems = [url]
        } catch {
            statusMessage = "The backup could not be created: \(error.localizedDescription)"
        }
    }

    private func restoreBackup(from url: URL) async {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            statusMessage = "That file could not be read."
            return
        }
        do {
            let contents = try BackupBundle.decode(data)
            if !contents.sourcesJSON.isEmpty {
                try sourceStore.restoreRecords(from: contents.sourcesJSON)
            }
            if !contents.settingsJSON.isEmpty,
               let configuration = try? JSONDecoder().decode(StoreConfiguration.self,
                                                             from: contents.settingsJSON) {
                settingsStore.configuration = configuration
            }
            for certificate in contents.certificates {
                signingStore.importP12(data: certificate.p12,
                                       password: certificate.password,
                                       profileData: certificate.profile)
            }
            statusMessage = "Restored \(contents.certificates.count) certificates."
        } catch {
            statusMessage = "The backup could not be restored: \(error.localizedDescription)"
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
        guard let feedString = Bundle.main.object(
            forInfoDictionaryKey: "KagiRepositoryFeedURL") as? String,
              let feedURL = URL(string: feedString),
              let (data, _) = try? await URLSession.shared.data(from: feedURL),
              let feed = try? JSONDecoder().decode(RepositoryFeed.self, from: data),
              let latest = feed.apps.first?.version,
              let current = Bundle.main.object(
                forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              VersionNumber(latest) > VersionNumber(current) else { return }
        updateNotice = "Version \(latest) is available"
        updateURL = feed.apps.first.flatMap { app in
            app.website.flatMap(URL.init(string:)) ?? app.downloadURL.flatMap(URL.init(string:))
        } ?? URL(string: "https://github.com/iyanmahbub/KagiStore/releases")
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

    private static func storageSize() -> String {
        let url = AppEnvironment.workspaceDirectory
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey]
        guard let enumerator = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: keys) else { return "—" }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: Set(keys))
            total += Int64(values?.totalFileAllocatedSize ?? 0)
        }
        return ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
    }
}
