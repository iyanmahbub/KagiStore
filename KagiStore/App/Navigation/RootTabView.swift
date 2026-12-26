//
//  RootTabView.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import Foundation
import SwiftUI
import UIKit
import KagiStoreKit

/// The root tabs of the five-tab information architecture (M2):
/// Today · Games · Apps · Library · Search.
enum RootTab: String, CaseIterable, Hashable {
    case today
    case games
    case apps
    case library
    case search

    var title: String {
        switch self {
        case .today: NSLocalizedString("Today", comment: "Today tab")
        case .games: NSLocalizedString("Games", comment: "Games tab")
        case .apps: NSLocalizedString("Apps", comment: "Apps tab")
        case .library: NSLocalizedString("Library", comment: "Library tab")
        case .search: NSLocalizedString("Search", comment: "Search tab")
        }
    }

    var systemImage: String {
        switch self {
        case .today: "sun.max.fill"
        case .games: "gamecontroller.fill"
        case .apps: "square.grid.2x2.fill"
        case .library: "square.stack.fill"
        case .search: "magnifyingglass"
        }
    }
}

/// The five-tab shell every screen hangs off. Certificates, Tools,
/// and Settings retired their root tabs; their routes resolve through
/// the Profile Hub orbit, presented as a sheet from this shell.
struct RootTabView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var sourceStore: SourceStore
    @EnvironmentObject private var downloadStore: DownloadStore
    @EnvironmentObject private var appearance: AppearanceStore
    @Environment(\.scenePhase) private var scenePhase

    @State private var selectedTab: RootTab = .today

    /// Opt-in launch probe: preserves the root tab shell but replaces
    /// TodayView's catalog body with a plain label. Pass this argument to
    /// distinguish first-tab crashes
    /// from RootTabView/app-environment crashes. Normal launches are unchanged.
    private var isolatesTodayTab: Bool {
        ProcessInfo.processInfo.arguments.contains(
            "-kagistore-diagnostic-minimal-today")
    }

    var body: some View {
        tabHost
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
                schedulePendingRoute()
            }
            .onChange(of: environment.pendingRoute) { _, route in
                guard route != nil else { return }
                schedulePendingRoute()
            }
            .onChange(of: scenePhase) { _, newPhase in
                guard newPhase == .active else { return }
                environment.clipboardWatcher.start()
                Task { await environment.clipboardWatcher.inspectOnForeground() }
                Task { await refreshSourcesIfDue() }
            }
    }

    /// UIKit owns tab selection and retains one isolated SwiftUI host per
    /// tab. A tab switch no longer rebuilds a shared SwiftUI TabView graph
    /// or swaps placeholder and navigation roots during preference updates.
    private var tabHost: some View {
        RootTabController(
            selection: $selectedTab,
            activeDownloadCount: downloadStore.activeCount,
            isolateToday: isolatesTodayTab,
            environment: environment,
            sourceStore: sourceStore,
            libraryStore: environment.libraryStore,
            downloadStore: downloadStore,
            signingStore: environment.signingStore,
            settingsStore: environment.settingsStore,
            pairingStore: environment.pairingStore,
            packageOptionsStore: environment.packageOptionsStore,
            appearance: appearance
        )
    }

    @MainActor
    private func refreshSourcesIfDue() async {
        await sourceStore.refreshIfDue(
            policy: environment.settingsStore.refreshPolicy)
    }

    /// Deep links land as a pending route; the shell selects the tab
    /// the route resolves to and presents the Profile Hub orbit for
    /// routes whose root tab retired. App-detail and sources flags are
    /// consumed by the Apps tab when it appears.
    private func schedulePendingRoute() {
        guard let route = environment.pendingRoute else { return }
        Task { @MainActor in
            // Route delivery can happen while the shell is reconciling a
            // tab selection or a scene update. Consume it on the next turn
            // so published route changes do not re-enter that graph pass.
            await Task.yield()
            guard environment.pendingRoute == route else { return }
            applyPendingRoute(route)
        }
    }

    private func applyPendingRoute(_ route: AppRoute) {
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

/// UIKit owns tab selection and retains a separate SwiftUI host per tab.
/// Root screens use explicit in-view headers and sheet actions rather than
/// NavigationStack readers nested beneath the UIKit tab controller.
@MainActor
private struct RootTabController: UIViewControllerRepresentable {
    @Binding var selection: RootTab
    let activeDownloadCount: Int
    let isolateToday: Bool
    let environment: AppEnvironment
    let sourceStore: SourceStore
    let libraryStore: LibraryStore
    let downloadStore: DownloadStore
    let signingStore: SigningStore
    let settingsStore: SettingsStore
    let pairingStore: PairingStore
    let packageOptionsStore: PackageOptionsStore
    let appearance: AppearanceStore

    func makeCoordinator() -> Coordinator {
        Coordinator(selection: $selection)
    }

    func makeUIViewController(context: Context) -> UITabBarController {
        let controller = UITabBarController()
        controller.delegate = context.coordinator
        // Keep inactive tabs as UIKit placeholders. Creating five SwiftUI
        // roots at launch eagerly builds every catalog and its layout graph,
        // even though only Today is visible. A root is hosted on first select
        // and then retained by the tab controller.
        controller.viewControllers = RootTab.allCases.enumerated().map { index, tab in
            let placeholder = LazyTabPlaceholderController()
            placeholder.tabBarItem = tabBarItem(for: tab, index: index)
            return placeholder
        }
        controller.selectedIndex = selectedIndex
        installHostIfNeeded(in: controller, at: selectedIndex)
        updateTabBar(controller)
        configureTabBarMinimization(controller)
        context.coordinator.selection = $selection
        return controller
    }

    func updateUIViewController(_ controller: UITabBarController, context: Context) {
        context.coordinator.selection = $selection
        if controller.selectedIndex != selectedIndex {
            controller.selectedIndex = selectedIndex
        }
        installHostIfNeeded(in: controller, at: selectedIndex)
        updateTabBar(controller)
        configureTabBarMinimization(controller)
    }

    private func tabBarItem(for tab: RootTab, index: Int) -> UITabBarItem {
        UITabBarItem(
            title: tab.title,
            image: UIImage(systemName: tab.systemImage),
            tag: index)
    }

    private func installHostIfNeeded(in controller: UITabBarController, at index: Int) {
        guard RootTab.allCases.indices.contains(index),
            let existing = controller.viewControllers,
            existing[index] is LazyTabPlaceholderController
        else {
            return
        }
        let tab = RootTab.allCases[index]
        let host = UIHostingController(rootView: hostedRoot(for: tab))
        host.tabBarItem = tabBarItem(for: tab, index: index)
        host.view.backgroundColor = .clear
        var controllers = existing
        controllers[index] = host
        controller.setViewControllers(controllers, animated: false)
        controller.selectedIndex = index
    }

    private var selectedIndex: Int {
        RootTab.allCases.firstIndex(of: selection) ?? 0
    }

    private func updateTabBar(_ controller: UITabBarController) {
        let tint = UIColor(Theme.accent)
        controller.tabBar.tintColor = tint
        controller.view.tintColor = tint
        controller.tabBar.unselectedItemTintColor = .secondaryLabel
        if let libraryIndex = RootTab.allCases.firstIndex(of: .library),
            let item = controller.tabBar.items?[libraryIndex]
        {
            item.badgeValue = activeDownloadCount > 0 ? String(activeDownloadCount) : nil
        }
    }

    /// Use UIKit's native scroll-driven tab-bar minimization on current OS
    /// releases. Earlier releases (including the iOS 17 deployment floor)
    /// keep the standard, always-visible system tab bar; the five destinations
    /// and their independently retained hosting controllers are unchanged.
    private func configureTabBarMinimization(_ controller: UITabBarController) {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            controller.tabBarMinimizeBehavior = .onScrollDown
        }
        #endif
    }

    private func hostedRoot(for tab: RootTab) -> AnyView {
        let screen: AnyView
        switch tab {
        case .today:
            if isolateToday {
                screen = AnyView(
                    Text("KagiStore diagnostic: Today tab body isolated")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityIdentifier("launch-diagnostic.minimal-today"))
            } else {
                screen = AnyView(TodayView())
            }
        case .games:
            screen = AnyView(GamesCatalogView())
        case .apps:
            screen = AnyView(AppsCatalogView())
        case .library:
            screen = AnyView(LibraryView())
        case .search:
            screen = AnyView(SearchView())
        }

        return AnyView(
            HostedTabRoot(content: screen)
                .environmentObject(environment)
                .environmentObject(sourceStore)
                .environmentObject(libraryStore)
                .environmentObject(downloadStore)
                .environmentObject(signingStore)
                .environmentObject(settingsStore)
                .environmentObject(pairingStore)
                .environmentObject(packageOptionsStore)
                .environmentObject(appearance)
        )
    }

    @MainActor
    final class Coordinator: NSObject, UITabBarControllerDelegate {
        var selection: Binding<RootTab>
        private var pendingSelectionTask: Task<Void, Never>?

        init(selection: Binding<RootTab>) {
            self.selection = selection
        }

        func tabBarController(
            _ tabBarController: UITabBarController,
            didSelect viewController: UIViewController
        ) {
            let index = tabBarController.selectedIndex
            guard RootTab.allCases.indices.contains(index) else { return }
            let tab = RootTab.allCases[index]
            guard selection.wrappedValue != tab else { return }
            pendingSelectionTask?.cancel()
            pendingSelectionTask = Task { @MainActor [weak self] in
                await Task.yield()
                guard let self, !Task.isCancelled else { return }
                self.selection.wrappedValue = tab
                self.pendingSelectionTask = nil
            }
        }
    }
}

/// Lightweight tabs remain in UIKit until selected. They carry no SwiftUI
/// content or observable dependencies, keeping launch layout bounded.
@MainActor
private final class LazyTabPlaceholderController: UIViewController {}

/// Applies live theme settings inside each isolated hosting controller.
@MainActor
private struct HostedTabRoot: View {
    let content: AnyView
    @EnvironmentObject private var appearance: AppearanceStore

    var body: some View {
        content
            .appBaseTypography()
            .tint(Theme.accent)
            .preferredColorScheme(appearance.effectiveColorScheme)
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
                entitlementOverrides: custom.installEntitlementOverrides,
                workspaceDirectory: AppEnvironment.workspaceDirectory,
                deviceUDID: InstallTargetResolver.deviceUDID(environment: environment),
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
