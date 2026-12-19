import SwiftUI
import KagiStoreKit

/// Preferences: appearance, refresh, downloads, signing, and more.
struct SettingsView: View {
    @EnvironmentObject private var settingsStore: SettingsStore
    @EnvironmentObject private var sourceStore: SourceStore
    @EnvironmentObject private var libraryStore: LibraryStore
    @EnvironmentObject private var signingStore: SigningStore

    @State private var showResetConfirm = false
    @State private var loopbackConfig: String?

    var body: some View {
        NavigationStack {
            Form {
                appearanceSection
                refreshSection
                downloadsSection
                signingSection
                installSection
                infoSection
            }
            .navigationTitle("Settings")
            .sheet(isPresented: Binding(
                get: { loopbackConfig != nil },
                set: { if !$0 { loopbackConfig = nil } }
            )) {
                if let loopbackConfig {
                    LoopbackView(generatedConfiguration: loopbackConfig)
                }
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
        } header: {
            Text("Downloads")
        }
    }

    private var signingSection: some View {
        Section {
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
        } header: {
            Text("Install")
        } footer: {
            Text("The loopback configuration is generated on demand — KagiStore never runs a VPN in the background.")
        }
    }

    private var infoSection: some View {
        Section("About") {
            LabeledContent("Version",
                           value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")
            LabeledContent("Build",
                           value: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1")
            LabeledContent("Storage used") {
                Text(Self.storageSize())
                    .font(.subheadline)
            }
            Button("Reset settings", role: .destructive) {
                showResetConfirm = true
            }
        }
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
