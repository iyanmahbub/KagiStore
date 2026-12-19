import SwiftUI
import KagiStoreKit

/// The five-tab shell every screen hangs off.
struct RootTabView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var sourceStore: SourceStore
    @EnvironmentObject private var downloadStore: DownloadStore

    var body: some View {
        TabView {
            DiscoverView()
                .tabItem { Label("Discover", systemImage: "sparkles") }

            LibraryView()
                .tabItem { Label("Library", systemImage: "square.stack") }
                .badge(downloadStore.activeCount)

            CertificatesView()
                .tabItem { Label("Certificates", systemImage: "lock.shield") }

            ToolsView()
                .tabItem { Label("Tools", systemImage: "wrench.and.screwdriver") }

            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
        .tint(Theme.accent)
        .onAppear {
            applyPendingRoute()
        }
        .onChange(of: environment.pendingRoute) { _ in
            applyPendingRoute()
        }
    }

    /// Deep links land as a pending route; the shell shows a banner-style
    /// prompt for state-changing actions and navigates for pure routes.
    private func applyPendingRoute() {
        guard let route = environment.pendingRoute else { return }
        environment.pendingRoute = nil
        // Routes that matter to the shell are handled by the destination
        // views observing `pendingRoute`; state-changing links are applied
        // in `AppEnvironment.handleDeepLink` before this runs.
        switch route {
        case .discover, .library, .downloads, .certificates, .tools,
             .pairing, .jit, .location, .settings, .loopback, .sources,
             .appDetail:
            // The tab views push these through their own navigation paths
            // when they observe the route; nothing to do at the shell.
            break
        }
    }
}

/// Shared navigation destinations used by more than one tab.
enum AppNavigation {
    /// Applies a deep-link action that changes state instead of navigating.
    @MainActor
    static func apply(_ action: DeepLinkRouter.Action,
                      environment: AppEnvironment) async {
        switch action {
        case .installRemote(let url):
            let custom = environment.packageOptionsStore
            let request = InstallRequest(
                source: .remote(url),
                channel: environment.settingsStore.preferredChannel,
                workspaceDirectory: AppEnvironment.workspaceDirectory,
                edits: custom.installEdits,
                injections: custom.injections,
                injectionOptions: custom.injectionOptions,
                appGroups: custom.installAppGroups)
            await environment.downloadStore.startInstall(request,
                                                         title: url.lastPathComponent)
        case .addSource(let url):
            await environment.sourceStore.addSource(url: url)
        case .refresh:
            await environment.sourceStore.refreshAll()
        case .certificate(let data, let password):
            environment.signingStore.importP12(data: data, password: password)
        case .openApp, .route:
            break
        case .importStaged:
            // Claimed and applied by the environment itself; navigation
            // already points at the library.
            break
        }
    }
}
