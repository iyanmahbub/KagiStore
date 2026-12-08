// Copyright (c) KagiStore. All rights reserved.

import SwiftData
import SwiftUI

/// Root four-tab shell with app-wide Search, Settings, and transfer controls.
struct NavigationShell: View {
    let container: AppContainer

    @AppStorage(AppTheme.presetStorageKey) private var themePresetRawValue = ""
    @AppStorage("appearanceStyle") private var appearance = "system"

    private var accentColor: Color {
        AppTheme.Preset(rawValue: themePresetRawValue)?.accent ?? AppTheme.accent
    }
    @Environment(\.scenePhase) private var scenePhase
    @State private var showingDebug = false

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
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                circleAction("magnifyingglass", label: "Search") {
                                    router.searchPresented = true
                                }
                            }
                            ToolbarItem(placement: .topBarTrailing) {
                                circleAction("gearshape", label: "Settings") {
                                    router.settingsPresented = true
                                }
                            }
                        }
                }
                .tabItem { Label(tab.title, systemImage: tab.symbol) }
                .tag(tab)
            }
        }
        .tint(accentColor)
        .preferredColorScheme(preferredColorScheme)
        // Keep transfer status above the tab bar while preserving the selected feature.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            DownloadProgressOverlay(manager: container.downloads) {
                router.downloadsPresented = true
            }
            .animation(.snappy, value: container.downloads.activeCount)
        }
        .sheet(isPresented: $router.searchPresented) {
            NavigationStack {
                SearchView(container: container)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Done") { router.searchPresented = false }
                        }
                    }
            }
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $router.settingsPresented) {
            NavigationStack {
                SettingsFeatureView(container: container)
            }
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $router.downloadsPresented) {
            NavigationStack {
                DownloadsView(container: container)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Done") { router.downloadsPresented = false }
                        }
                    }
            }
            .presentationDragIndicator(.visible)
        }
        .task {
            container.refreshCertificateHealthWidget()
            container.autoRefreshScheduler.checkForegroundSchedule()
            await container.indexLibraryForSpotlight()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                container.autoRefreshScheduler.checkForegroundSchedule()
                Task { await container.indexLibraryForSpotlight() }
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
    private func circleAction(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 36, height: 36)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .background {
            if #available(iOS 26.0, *) {
                Circle().fill(.clear).glassEffect(.regular, in: Circle())
            } else {
                Circle().fill(.regularMaterial)
            }
        }
        .overlay { Circle().strokeBorder(Color.primary.opacity(0.08)) }
        .accessibilityLabel(label)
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
