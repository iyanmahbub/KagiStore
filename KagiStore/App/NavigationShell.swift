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
    @AppStorage("floatingActionDestination")
    var floatingActionRawValue = FloatingActionDestination.search.rawValue
    @AppStorage("appLockEnabled") var appLockEnabled = false

    var accentColor: Color {
        if useCustomAccent, let custom = AppTheme.color(hex: customAccentHex) {
            return custom
        }
        return AppTheme.Preset(rawValue: themePresetRawValue)?.accent ?? AppTheme.accent
    }
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Namespace var tabSelection
    @State private var showingDebug = false
    @State private var showLaunchTransition = true
    @State var searchBounce = 0
    @State var isAppUnlocked = false
    @State var isAppLockAuthenticating = false
    @State var appLockMessage: String?

    var floatingAction: FloatingActionDestination {
        FloatingActionDestination(rawValue: floatingActionRawValue) ?? .search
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
                        .toolbar {
                            if tab != .discover && tab != .library && floatingAction != .settings {
                                ToolbarItem(placement: .topBarTrailing) {
                                    ProfileAvatarButton {
                                        router.settingsPresented = true
                                    }
                                }
                            }
                        }
                }
                .toolbar(.hidden, for: .tabBar)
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
            // The tab capsule, top spacing, and bottom breathing room reserve at least 96 pt.
            .padding(.bottom, 32)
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
        .sheet(isPresented: $router.studioPresented) {
            NavigationStack {
                StudioView(container: container)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Done") { router.studioPresented = false }
                        }
                    }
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
            if appLockEnabled {
                await authenticateForUnlock()
            }
            container.refreshCertificateHealthWidget()
            container.autoRefreshScheduler.checkForegroundSchedule()
            await container.indexLibraryForSpotlight()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                container.autoRefreshScheduler.checkForegroundSchedule()
                Task { await container.indexLibraryForSpotlight() }
                if appLockEnabled {
                    isAppUnlocked = false
                    Task { await authenticateForUnlock() }
                }
            } else if newPhase == .background && appLockEnabled {
                isAppUnlocked = false
            }
        }
        .onChange(of: appLockEnabled) { _, enabled in
            if enabled {
                isAppUnlocked = false
                Task { await authenticateForUnlock() }
            } else {
                isAppUnlocked = true
                appLockMessage = nil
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
        .overlay {
            if appLockEnabled && !isAppUnlocked {
                AppLockGateView(
                    isAuthenticating: isAppLockAuthenticating,
                    message: appLockMessage,
                    onUnlock: { Task { await authenticateForUnlock() } }
                )
                .zIndex(2)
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
}
