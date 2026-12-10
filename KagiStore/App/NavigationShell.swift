// Copyright (c) KagiStore. All rights reserved.
// This shell centralizes the adaptive tab experience and shared navigation presentations.

import Storage
import SwiftData
import SwiftUI
import UIKit

/// Adaptive primary navigation with a native tab experience on iOS 18 and later.
struct NavigationShell: View { // swiftlint:disable:this type_body_length
    let container: AppContainer

    @AppStorage(AppTheme.presetStorageKey) private var themePresetRawValue = ""
    @AppStorage("useCustomAccent") private var useCustomAccent = false
    @AppStorage("customAccentHex") private var customAccentHex = ""
    @AppStorage("appearanceStyle") private var appearance = "system"
    @AppStorage("floatingActionDestination")
    var floatingActionRawValue = FloatingActionDestination.search.rawValue
    @AppStorage("appLockEnabled") var appLockEnabled = false
    @AppStorage("appLockTimeoutSeconds") var appLockTimeoutSeconds = 0
    @AppStorage("privacyBlurWhenInactive") var privacyBlurWhenInactive = false
    @AppStorage("useIPadSidebarLayout") private var useIPadSidebarLayout = true
    @AppStorage("appLanguage") private var appLanguageRawValue = SettingsLanguage.system.rawValue
    @AppStorage("reduceMotionInApp") private var reduceMotionInApp = false

    var accentColor: Color {
        if useCustomAccent, let custom = AppTheme.color(hex: customAccentHex) {
            return custom
        }
        return AppTheme.Preset(rawValue: themePresetRawValue)?.accent ?? AppTheme.accent
    }

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.layoutDirection) private var systemLayoutDirection
    @Namespace var tabSelection
    @State private var showingDebug = false
    @State private var showLaunchTransition = true
    @State private var tabBarScrollState = TabBarScrollState()
    @State private var pendingCommandPaletteAction: CommandPaletteAction?
    @State private var latestDiagnosticEvent: DiagnosticEvent?
    @State private var dismissedDiagnosticEventID: UUID?
    @State private var showingDiagnosticLog = false
    @State var searchBounce = 0
    @State var isAppUnlocked = false
    @State var isAppLockAuthenticating = false
    @State private var lastBackgroundedAt: Date?
    @State var appLockMessage: String?

    private var selectedLanguage: SettingsLanguage {
        SettingsLanguage(rawValue: appLanguageRawValue) ?? .system
    }

    private var effectiveLayoutDirection: LayoutDirection {
        selectedLanguage == .system ? systemLayoutDirection : selectedLanguage.layoutDirection
    }

    private var effectiveReduceMotion: Bool {
        reduceMotion || reduceMotionInApp
    }

    private var usesIPadSidebar: Bool {
        useIPadSidebarLayout && UIDevice.current.userInterfaceIdiom == .pad
    }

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
        rootTabView
            .tint(accentColor)
            .preferredColorScheme(preferredColorScheme)
            .environment(\.locale, Locale(identifier: selectedLanguage.localeIdentifier))
            .environment(\.layoutDirection, effectiveLayoutDirection)
            .environment(\.accessibilityReduceMotion, effectiveReduceMotion)
            .environment(\.tabBarScrollState, tabBarScrollState)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if #available(iOS 18.0, *) {
                    DownloadProgressOverlay(manager: container.downloads) {
                        router.downloadsPresented = true
                    }
                    .padding(.bottom, container.downloads.activeCount > 0 ? 6 : 0)
                } else {
                    legacyBottomBar(router: router)
                }
            }
            .onChange(of: router.selection) { _, selectedTab in
                tabBarScrollState.select(selectedTab)
                AppHaptics.navigationSelection()
                Task {
                    await container.diagnostics.record(
                        domain: DiagnosticDomain(rawValue: selectedTab.rawValue) ?? .appLifecycle,
                        operation: "tab-navigation",
                        stage: "selected",
                        severity: .trace,
                        humanSummary: "Application section was selected."
                    )
                }
            }
            .sheet(
                isPresented: $router.commandPalettePresented,
                onDismiss: performPendingCommandPaletteAction
            ) {
                CommandPaletteView { action in
                    pendingCommandPaletteAction = action
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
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
                container.consumeControlCenterNavigationRequest()
                if appLockEnabled {
                    await authenticateForUnlock()
                }
                container.refreshCertificateHealthWidget()
                container.autoRefreshScheduler.checkForegroundSchedule()
                await container.scheduleExpiryReminders()
                await container.indexLibraryForSpotlight()
            }
            .task {
                let stream = await container.diagnostics.stream(replayExisting: false)
                for await event in stream {
                    guard !Task.isCancelled else { break }
                    if event.severity >= .error {
                        latestDiagnosticEvent = event
                        dismissedDiagnosticEventID = nil
                    }
                }
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    container.consumeControlCenterNavigationRequest()
                    container.autoRefreshScheduler.checkForegroundSchedule()
                    Task {
                        await container.scheduleExpiryReminders()
                        await container.indexLibraryForSpotlight()
                    }
                    if appLockEnabled {
                        let canReuseUnlock = appLockTimeoutSeconds > 0
                            && lastBackgroundedAt.map {
                                Date.now.timeIntervalSince($0) < TimeInterval(appLockTimeoutSeconds)
                            } == true
                        if canReuseUnlock {
                            isAppUnlocked = true
                            appLockMessage = nil
                        } else {
                            isAppUnlocked = false
                            Task { await authenticateForUnlock() }
                        }
                    }
                    lastBackgroundedAt = nil
                } else if newPhase == .background && appLockEnabled {
                    lastBackgroundedAt = .now
                    if appLockTimeoutSeconds == 0 {
                        isAppUnlocked = false
                    }
                }
            }
            .onChange(of: appLockEnabled) { _, enabled in
                lastBackgroundedAt = nil
                if enabled {
                    isAppUnlocked = false
                    Task { await authenticateForUnlock() }
                } else {
                    isAppUnlocked = true
                    appLockMessage = nil
                }
            }
            .onAppear {
                tabBarScrollState.select(router.selection)
                if effectiveReduceMotion { showLaunchTransition = false }
            }
            .onChange(of: reduceMotion) { _, enabled in
                if enabled { showLaunchTransition = false }
            }
            .onChange(of: reduceMotionInApp) { _, enabled in
                if enabled { showLaunchTransition = false }
            }
            .overlay {
                if showLaunchTransition && !effectiveReduceMotion {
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
            .overlay {
                if (privacyBlurWhenInactive || appLockEnabled) && scenePhase != .active {
                    ZStack {
                        Rectangle()
                            .fill(.ultraThinMaterial)
                            .ignoresSafeArea()
                        Label("KagiStore is hidden while inactive", systemImage: "lock.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .transition(.opacity)
                    .zIndex(3)
                }
            }
            .overlay(alignment: .top) {
                if let latestDiagnosticEvent,
                   latestDiagnosticEvent.id != dismissedDiagnosticEventID,
                   scenePhase == .active,
                   !appLockEnabled || isAppUnlocked {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text("A diagnostic error was recorded.")
                            .font(.caption.weight(.medium))
                        Spacer(minLength: 0)
                        Button("View Diagnostic Log") { showingDiagnosticLog = true }
                            .font(.caption.weight(.semibold))
                        Button {
                            dismissedDiagnosticEventID = latestDiagnosticEvent.id
                        } label: {
                            Image(systemName: "xmark")
                        }
                        .accessibilityLabel("Dismiss diagnostic notice")
                    }
                    .padding(12)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                    .transition(
                        effectiveReduceMotion ? .identity : .move(edge: .top).combined(with: .opacity)
                    )
                }
            }
            .animation(effectiveReduceMotion ? nil : .easeInOut(duration: 0.2), value: latestDiagnosticEvent?.id)
            .sheet(isPresented: $showingDiagnosticLog) {
                ActivityLogsView(
                    logger: container.diagnostics,
                    initialEventID: latestDiagnosticEvent?.id
                ) {
                    showingDiagnosticLog = false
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
    private var rootTabView: some View {
        if #available(iOS 18.0, *) {
            modernTabView
        } else {
            legacyTabView
        }
    }

    @available(iOS 18.0, *)
    private var modernTabView: some View {
        @Bindable var router = container.tabs
        return Group {
            if usesIPadSidebar {
                if #available(iOS 26.0, *) {
                    TabView(selection: $router.selection) {
                        modernTabContent
                    }
                    .tabViewStyle(.sidebarAdaptable)
                    .tabBarMinimizeBehavior(.onScrollDown)
                } else {
                    TabView(selection: $router.selection) {
                        modernTabContent
                    }
                    .tabViewStyle(.sidebarAdaptable)
                }
            } else if #available(iOS 26.0, *) {
                TabView(selection: $router.selection) {
                    modernTabContent
                }
                .tabBarMinimizeBehavior(.onScrollDown)
            } else {
                TabView(selection: $router.selection) {
                    modernTabContent
                }
            }
        }
    }

    @available(iOS 18.0, *)
    private var modernTabContent: some TabContent<AppTab> {
        ForEach(container.tabs.visibleTabs) { tab in
            if #available(iOS 26.0, *), tab == .search {
                Tab(tab.title, systemImage: tab.symbol, value: tab, role: .search) {
                    primaryTabRoot(for: tab)
                }
            } else {
                Tab(tab.title, systemImage: tab.symbol, value: tab) {
                    primaryTabRoot(for: tab)
                }
            }
        }
    }

    private var legacyTabView: some View {
        @Bindable var router = container.tabs
        return TabView(selection: $router.selection) {
            ForEach(router.visibleTabs) { tab in
                primaryTabRoot(for: tab)
                    .toolbar(.hidden, for: .tabBar)
                    .tabItem { Label(tab.title, systemImage: tab.symbol) }
                    .tag(tab)
            }
        }
        .toolbar(.hidden, for: .tabBar)
    }

    private func legacyBottomBar(router: TabRouter) -> some View {
        VStack(spacing: tabBarScrollState.isVisible ? 8 : 0) {
            DownloadProgressOverlay(manager: container.downloads) {
                router.downloadsPresented = true
            }
            .animation(effectiveReduceMotion ? nil : .snappy, value: container.downloads.activeCount)
            if tabBarScrollState.isVisible {
                floatingTabBar
                    .transition(effectiveReduceMotion ? .identity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.bottom, tabBarScrollState.isVisible ? 32 : (container.downloads.activeCount > 0 ? 8 : 0))
        .background {
            VariableBlurOverlay(edge: .top, intensity: 0.55, style: .systemUltraThinMaterial)
                .allowsHitTesting(false)
        }
        .animation(effectiveReduceMotion ? nil : .snappy(duration: 0.24), value: tabBarScrollState.isVisible)
    }

    @ViewBuilder
    private func primaryTabRoot(for tab: AppTab) -> some View {
        NavigationStack {
            destination(for: tab)
                .toolbar {
                    if tab != .discover && tab != .library && tab != .search && floatingAction != .settings {
                        ToolbarItem(placement: .topBarTrailing) {
                            ProfileAvatarButton {
                                container.tabs.settingsPresented = true
                            }
                        }
                    }
                }
        }
    }

    private func performPendingCommandPaletteAction() {
        guard let action = pendingCommandPaletteAction else { return }
        pendingCommandPaletteAction = nil

        switch action {
        case .discover:
            container.tabs.select(.discover)
        case .library:
            container.tabs.select(.library)
        case .home:
            container.tabs.select(.home)
        case .certificates:
            container.tabs.select(.certificates)
        case .search:
            container.tabs.openSearch()
        case .settings:
            container.tabs.settingsPresented = true
        case .studio:
            container.tabs.studioPresented = true
        case .downloads:
            container.tabs.downloadsPresented = true
        case .importIPA:
            container.tabs.requestLibraryImport()
        }
    }
}
