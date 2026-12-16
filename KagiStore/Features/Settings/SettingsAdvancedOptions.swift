// Copyright (c) KagiStore. All rights reserved.

import SwiftUI

/// Advanced destinations compose the app's existing controls and persisted preferences.
/// No second preference namespace is introduced for these workflows.
struct AdvancedTrustControls: View {
    let container: AppContainer

    var body: some View {
        Group {
            SigningSettingsSection()
            SecuritySettingsSection(container: container)
        }
    }
}

struct AdvancedBundleControls: View {
    let container: AppContainer

    var body: some View {
        Group {
            SigningAccountPreferencesSection()
            SigningAutomationSettingsSection()
        }
    }
}

struct AdvancedCatalogControls: View {
    let container: AppContainer

    var body: some View {
        Group {
            GeneralPreferencesSection(container: container)
            Section {
                NavigationLink {
                    SourcesRootView(container: container)
                } label: {
                    Label("Sources & Discover Order", systemImage: "antenna.radiowaves.left.and.right")
                }
                NavigationLink {
                    DownloadsView(container: container)
                } label: {
                    Label("Downloads & Queue", systemImage: "arrow.down.circle")
                }
            } header: { Text("Catalog & Ingest") }
        }
    }
}

struct AdvancedPairingControls: View {
    let container: AppContainer

    var body: some View {
        Group {
            LoopbackTunnelSettingsSection(container: container)
            InstallationSettingsSection(container: container)
            ConnectivitySettingsSection(container: container)
        }
    }
}

struct AdvancedStudioControls: View {
    let container: AppContainer

    var body: some View {
        Group {
            MoreToolsSettingsSection(container: container)
            NavigationLink {
                ShortcutsCatalogView()
            } label: {
                Label("Keyboard Commands & Shortcuts", systemImage: "keyboard")
            }
        }
    }
}

struct AdvancedUpdateControls: View {
    let container: AppContainer

    var body: some View {
        Group {
            SelfUpdateSection()
            GitHubTokenSettingsSection(container: container)
            SelfTestRunnerView(container: container)
        }
    }
}
