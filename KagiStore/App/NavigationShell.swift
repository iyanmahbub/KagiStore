// Copyright (c) KagiStore. All rights reserved.

import SwiftData
import SwiftUI

/// Root tab shell that maps each feature domain to its entry view.
struct NavigationShell: View {
    let container: AppContainer
    @AppStorage("accentColor") private var accent = "blue"
    @AppStorage("appearanceStyle") private var appearance = "system"
    @Environment(\.scenePhase) private var scenePhase
    @State private var showingDebug = false

    private var accentColor: Color {
        switch accent {
        case "purple": .purple
        case "green": .green
        case "orange": .orange
        case "red": .red
        default: .blue
        }
    }

    private var preferredColorScheme: ColorScheme? {
        switch appearance {
        case "light": .light
        case "dark": .dark
        default: nil
        }
    }

    var body: some View {
        @Bindable var router = container.tabs
        TabView(selection: $router.selection) {
            ForEach(router.visibleTabs) { tab in
                NavigationStack {
                    destination(for: tab)
                }
                .tabItem { Label(tab.title, systemImage: tab.symbol) }
                .tag(tab)
            }
        }
        .tint(accentColor)
        .preferredColorScheme(preferredColorScheme)
        // The queue lives above every tab so a transfer stays visible while browsing.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            DownloadProgressOverlay(manager: container.downloads) {
                router.selection = .downloads
            }
            .animation(.snappy, value: container.downloads.activeCount)
        }
        .task {
            container.refreshCertificateHealthWidget()
            container.autoRefreshScheduler.checkForegroundSchedule()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                container.autoRefreshScheduler.checkForegroundSchedule()
            }
        }
        .alert("Automation", isPresented: Binding(
            get: { container.automationMessage != nil },
            set: { if !$0 { container.clearAutomationMessage() } }
        )) {
            Button("OK", role: .cancel) { container.clearAutomationMessage() }
        } message: {
            Text(container.automationMessage ?? "")
        }
        #if DEBUG || STAGING
        .background(ShakeDetector { showingDebug = true })
        .sheet(isPresented: $showingDebug) { DebugMenuView(logger: container.logger) }
        #endif
    }

    @ViewBuilder
    private func destination(for tab: AppTab) -> some View {
        switch tab {
        case .home: HomeView(container: container)
        case .discover: DiscoverView(container: container)
        case .search: SearchView(container: container)
        case .library: LibraryView(container: container)
        case .games: GamesView(container: container)
        case .studio: StudioView(container: container)
        case .certificates: CertificatesView(container: container)
        case .files: FilesView(container: container)
        case .downloads: DownloadsView(container: container)
        case .updates: UpdatesView(container: container)
        case .sources: SourcesRootView(container: container)
        case .settings: SettingsFeatureView(container: container)
        }
    }
}
