//
//  RootTabView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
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
    /// Keep inactive root stacks out of the initial toolbar/search
    /// preference graph. Mount each tab only when first selected, then
    /// retain it so that tab-local navigation and search state survive.
    @State private var mountedTabs: Set<RootTab> = [.today]

    /// Opt-in launch probe: preserves the root tab shell but replaces
    /// TodayView (NavigationStack, toolbar, and inline search) with a
    /// plain label. Pass this argument to distinguish first-tab crashes
    /// from RootTabView/app-environment crashes. Normal launches are unchanged.
    private var isolatesTodayTab: Bool {
        ProcessInfo.processInfo.arguments.contains(
            "-kagistore-diagnostic-minimal-today")
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            mountedTab(.today) {
                if isolatesTodayTab {
                    Text("KagiStore diagnostic: Today tab body isolated")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityIdentifier("launch-diagnostic.minimal-today")
                } else {
                    TodayView()
                }
            }
            .tabItem { Label("Today", systemImage: "sun.max") }
            .tag(RootTab.today)

            mountedTab(.games) { GamesCatalogView() }
                .tabItem { Label("Games", systemImage: "gamecontroller") }
                .tag(RootTab.games)

            mountedTab(.apps) { AppsCatalogView() }
                .tabItem { Label("Apps", systemImage: "square.grid.2x2") }
                .tag(RootTab.apps)

            mountedTab(.library) { LibraryView() }
                .tabItem { Label("Library", systemImage: "square.stack") }
                .badge(downloadStore.activeCount)
                .tag(RootTab.library)

            mountedTab(.search) {
                NavigationStack { SearchView() }
            }
            .tabItem { Label("Search", systemImage: "magnifyingglass") }
            .tag(RootTab.search)
        }
        .tint(Theme.accent)
        .overlay(alignment: .bottom) {
            if let suggestion = environment.clipboardWatcher.suggestion {
                ClipboardImportPrompt(
                    suggestion: suggestion,
                    watcher: environment.clipboardWatcher,
                    downloads: downloadStore
                )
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
            guard !mountedTabs.contains(tab) else { return }
            mountedTabs.insert(tab)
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

    /// Leaves inactive tabs as a lightweight placeholder so their
    /// NavigationStacks, toolbars, and search fields are not constructed
    /// while SwiftUI resolves the first selected tab's toolbar graph.
    /// Erases each tab's concrete view type before it enters `TabView`.
    /// The root screens carry deep navigation, toolbar, refresh, and
    /// presentation modifier trees; keeping those concrete types in the
    /// tab container makes SwiftUI's launch-time generic metadata and
    /// preference graph unnecessarily recursive. Inactive tabs remain
    /// lightweight until selected, then their erased root is retained.
    private func mountedTab<Content: View>(
        _ tab: RootTab,
        @ViewBuilder content: () -> Content
    ) -> AnyView {
        if mountedTabs.contains(tab) {
            AnyView(content())
        } else {
            AnyView(Color.clear.accessibilityHidden(true))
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
    static func apply(
        _ action: DeepLinkRouter.Action,
        environment: AppEnvironment
    ) async {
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
            await environment.downloadStore.startInstall(
                request,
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
