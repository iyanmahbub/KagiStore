import SwiftUI
import KagiStoreKit

/// The root tabs of the five-tab information architecture (M2):
/// Today · Games · Apps · Library · Search.
enum RootTab: String, CaseIterable, Hashable {
    case today
    case games
    case apps
    case library
    case search
}

/// The five-tab shell every screen hangs off. Certificates, Tools,
/// and Settings retired their root tabs; their routes resolve through
/// the Profile Hub orbit, presented as a sheet from this shell.
struct RootTabView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var sourceStore: SourceStore
    @EnvironmentObject private var downloadStore: DownloadStore
    @Environment(\.scenePhase) private var scenePhase

    @State private var selectedTab: RootTab = .today
    /// Search owns the only search field in the root tab graph. Keep its
    /// navigation/search environment out of initial toolbar resolution;
    /// materialize it only after the user first selects Search.
    @State private var hasOpenedSearch = false

    var body: some View {
        TabView(selection: $selectedTab) {
            TodayView()
                .tabItem { Label("Today", systemImage: "sun.max") }
                .tag(RootTab.today)

            GamesCatalogView()
                .tabItem { Label("Games", systemImage: "gamecontroller") }
                .tag(RootTab.games)

            AppsCatalogView()
                .tabItem { Label("Apps", systemImage: "square.grid.2x2") }
                .tag(RootTab.apps)

            LibraryView()
                .tabItem { Label("Library", systemImage: "square.stack") }
                .badge(downloadStore.activeCount)
                .tag(RootTab.library)

            NavigationStack {
                if hasOpenedSearch {
                    SearchView()
                } else {
                    EmptyView()
                }
            }
            .tabItem { Label("Search", systemImage: "magnifyingglass") }
            .tag(RootTab.search)
        }
        .tint(Theme.accent)
        .overlay(alignment: .bottom) {
            if let suggestion = environment.clipboardWatcher.suggestion {
                ClipboardImportPrompt(suggestion: suggestion,
                                      watcher: environment.clipboardWatcher,
                                      downloads: downloadStore)
                    .padding(.bottom, 12)
            }
        }
        .sheet(item: $environment.profileRequest) { request in
            profileDestination(request.target, tool: request.tool)
        }
        .onAppear {
            applyPendingRoute()
        }
        .onChange(of: selectedTab) { _, tab in
            guard tab == .search, !hasOpenedSearch else { return }
            hasOpenedSearch = true
        }
        .onChange(of: environment.pendingRoute) { _ in
            applyPendingRoute()
        }
        .onChange(of: scenePhase) { _, newPhase in
            guard newPhase == .active else { return }
            environment.clipboardWatcher.start()
            Task { await environment.clipboardWatcher.inspectOnForeground() }
        }
    }

    /// Deep links land as a pending route; the shell selects the tab
    /// the route resolves to and presents the Profile Hub orbit for
    /// routes whose root tab retired. App-detail and sources flags are
    /// consumed by the Apps tab when it appears.
    private func applyPendingRoute() {
        guard let route = environment.pendingRoute else { return }
        environment.pendingRoute = nil
        selectedTab = route.rootTab
        if route == .sources {
            // The Apps tab presents source management when it appears.
            environment.pendingSourcesOpen = true
        }
        if let target = route.profileTarget {
            environment.profileRequest = ProfileSheetRequest(
                target: target,
                tool: route.initialToolDestination)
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
                deviceUDID: UserDefaults.standard.string(forKey: "deviceUDID"),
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
