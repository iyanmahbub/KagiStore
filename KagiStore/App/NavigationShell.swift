// Copyright (c) KagiStore. All rights reserved.

import SwiftData
import SwiftUI

/// Root four-tab shell with app-wide Search, Settings, and transfer controls.
struct NavigationShell: View {
    let container: AppContainer

    @AppStorage(AppTheme.presetStorageKey) private var themePresetRawValue = ""
    @AppStorage("useCustomAccent") private var useCustomAccent = false
    @AppStorage("customAccentHex") private var customAccentHex = ""
    @AppStorage("appearanceStyle") private var appearance = "system"

    private var accentColor: Color {
        if useCustomAccent, let custom = AppTheme.color(hex: customAccentHex) {
            return custom
        }
        return AppTheme.Preset(rawValue: themePresetRawValue)?.accent ?? AppTheme.accent
    }
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var tabSelection
    @State private var showingDebug = false
    @State private var showLaunchTransition = true
    @State private var searchBounce = 0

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
        .toolbar(.hidden, for: .tabBar)
        .tint(accentColor)
        .preferredColorScheme(preferredColorScheme)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                DownloadProgressOverlay(manager: container.downloads) {
                    router.downloadsPresented = true
                }
                .animation(reduceMotion ? nil : .snappy, value: container.downloads.activeCount)
                floatingTabBar
            }
            .padding(.bottom, 8)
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
        .onAppear {
            if reduceMotion { showLaunchTransition = false }
        }
        .onChange(of: reduceMotion) { _, enabled in
            if enabled { showLaunchTransition = false }
        }
        .overlay {
            if showLaunchTransition && !reduceMotion {
                LaunchTransitionView {
                    withAnimation(.easeOut(duration: 0.1)) {
                        showLaunchTransition = false
                    }
                }
                .transition(.opacity)
                .zIndex(1)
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

    private var floatingTabBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                ForEach(container.tabs.visibleTabs) { tab in
                    Button {
                        container.tabs.select(tab)
                    } label: {
                        VStack(spacing: 3) {
                            Image(systemName: tab.symbol)
                                .symbolVariant(container.tabs.selection == tab ? .fill : .none)
                                .font(.system(size: 17, weight: .semibold))
                            Text(tab.title)
                                .font(.system(size: 10, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(container.tabs.selection == tab ? accentColor : Color.secondary)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background {
                            if container.tabs.selection == tab {
                                Capsule()
                                    .fill(accentColor.opacity(0.14))
                                    .matchedGeometryEffect(id: "selected-tab-capsule", in: tabSelection)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tab.title)
                }
            }
            .padding(6)
            .animation(
                reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.82),
                value: container.tabs.selection
            )
            .background {
                if #available(iOS 26.0, *) {
                    Capsule().fill(.clear).glassEffect(.regular, in: Capsule())
                } else {
                    Capsule().fill(.regularMaterial)
                }
            }
            .overlay { Capsule().strokeBorder(Color.primary.opacity(0.08)) }

            circleAction("magnifyingglass", label: "Search", size: 52, bounceToken: searchBounce) {
                if reduceMotion {
                    container.tabs.searchPresented = true
                } else {
                    withAnimation(.spring(response: 0.36, dampingFraction: 0.72)) {
                        searchBounce += 1
                        container.tabs.searchPresented = true
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
    }

    @ViewBuilder
    private func circleAction(
        _ symbol: String,
        label: String,
        size: CGFloat = 36,
        bounceToken: Int? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .symbolEffect(.bounce, value: reduceMotion ? 0 : (bounceToken ?? 0))
                .foregroundStyle(.primary)
                .frame(width: size, height: size)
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

    // This exhaustive enum-to-view mapping is the tab router's navigation table.
    // swiftlint:disable cyclomatic_complexity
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
    // swiftlint:enable cyclomatic_complexity
}
