// Copyright (c) KagiStore. All rights reserved.

import Foundation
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
    @Environment(\.modelContext) private var modelContext
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.accessibilityReduceTransparency) var reduceTransparency
    @Environment(\.colorSchemeContrast) var colorSchemeContrast
    @State private var uiTestFixtureStatus: String?
    @Environment(\.layoutDirection) private var systemLayoutDirection
    @Namespace var tabSelection
    @State private var showingDebug = false
    @State private var showLaunchTransition = true
    @State private var tabBarScrollState = TabBarScrollState()
    @State private var pendingCommandPaletteAction: CommandPaletteAction?
    @State private var latestDiagnosticEvent: DiagnosticEvent?
    @State private var dismissedDiagnosticEventID: UUID?
    @State private var showingDiagnosticLog = false
    @State var isAppUnlocked = false
    @State var isAppLockAuthenticating = false
    @State var lastBackgroundedAt: Date?
    @State var appLockMessage: String?

    private var selectedLanguage: SettingsLanguage {
        SettingsLanguage(rawValue: appLanguageRawValue) ?? .system
    }

    private var effectiveLayoutDirection: LayoutDirection {
        selectedLanguage == .system ? systemLayoutDirection : selectedLanguage.layoutDirection
    }

    var effectiveReduceMotion: Bool {
        reduceMotion || reduceMotionInApp
    }

    private var usesIPadSidebar: Bool {
        if #available(iOS 18.0, *) {
            return useIPadSidebarLayout && horizontalSizeClass == .regular
        }
        return false
    }

    private var preferredColorScheme: ColorScheme? {
        switch appearance {
        case "light": .light
        case "dark": .dark
        default: nil
        }
    }

    var body: some View {
        overlayShell
            .environment(\.appReduceMotionEnabled, effectiveReduceMotion)
            .environment(\.accessibilityReduceMotion, effectiveReduceMotion)
            .overlay(alignment: .topLeading) {
                if let uiTestFixtureStatus {
                    Text(uiTestFixtureStatus)
                        .font(.system(size: 1))
                        .accessibilityIdentifier("ui-test-fixtures-ready")
                }
            }
            .task {
                guard isUITesting else { return }
                do {
                    try UITestFixtures.seed(modelContext)
                    uiTestFixtureStatus = UITestFixtures.status(in: modelContext)
                } catch {
                    uiTestFixtureStatus = "UI Test Fixtures Failed: \(error.localizedDescription)"
                }
            }
    }

    @ViewBuilder
    private var baseShell: some View {
        @Bindable var router = container.tabs
        rootTabView
            .accessibilityHidden(router.searchPresented)
            .toolbar(usesIPadSidebar || usesNativeSearchTab ? .visible : .hidden, for: .tabBar)
            .toolbar {
                if usesIPadSidebar && !usesNativeSearchTab {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(action: container.tabs.openSearch) {
                            Label("Search", systemImage: "magnifyingglass")
                        }
                        .labelStyle(.iconOnly)
                        .accessibilityLabel("Search")
                    }
                }
            }
            .tint(accentColor)
            .preferredColorScheme(preferredColorScheme)
            .environment(\.locale, Locale(identifier: selectedLanguage.localeIdentifier))
            .environment(\.layoutDirection, effectiveLayoutDirection)
            .environment(\.tabBarScrollState, tabBarScrollState)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if usesIPadSidebar {
                    if container.downloads.activeCount > 0 {
                        DownloadProgressOverlay(manager: container.downloads, activities: container.signingTasks) {
                            router.downloadsPresented = true
                        }
                        .padding(.bottom, 8)
                    }
                } else if isUITesting {
                    EmptyView()
                } else if #available(iOS 18.0, *) {
                    EmptyView()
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
            .overlay {
                if router.searchPresented {
                    KagiSearchOverlay(container: container, reduceMotion: effectiveReduceMotion)
                        .zIndex(10)
                }
            }
            .animation(
                effectiveReduceMotion ? .easeInOut(duration: 0.12) : .snappy(duration: 0.22, extraBounce: 0.03),
                value: router.searchPresented
            )
    }

    @ViewBuilder
    private var sheetShell: some View {
        @Bindable var router = container.tabs
        baseShell
            .sheet(isPresented: $router.accountPresented, onDismiss: { router.accountShowsCertificates = false }) {
                AccountHubSheet(
                    container: container,
                    showCertificatesInitially: router.accountShowsCertificates
                ) { router.accountPresented = false }
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(
                isPresented: $router.commandPalettePresented,
                onDismiss: performPendingCommandPaletteAction
            ) {
                CommandPaletteView { action in
                    pendingCommandPaletteAction = action
                }
                .modifier(AppScrollEdgeFade())
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $router.settingsPresented) {
                NavigationStack {
                    SettingsFeatureView(container: container)
                }
                .modifier(AppScrollEdgeFade())
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(30)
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
                .modifier(AppScrollEdgeFade())
                .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $router.updatesPresented) {
                NavigationStack {
                    UpdatesView(container: container)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("Done") { router.updatesPresented = false }
                            }
                        }
                }
                .modifier(AppScrollEdgeFade())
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
                .modifier(AppScrollEdgeFade())
                .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $router.filesPresented) {
                NavigationStack {
                    FilesView(container: container)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("Done") { router.filesPresented = false }
                            }
                        }
                }
                .modifier(AppScrollEdgeFade())
                .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $router.sourcesPresented) {
                NavigationStack {
                    SourcesRootView(container: container)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("Done") { router.sourcesPresented = false }
                            }
                        }
                }
                .modifier(AppScrollEdgeFade())
                .presentationDragIndicator(.visible)
            }
    }

    @ViewBuilder
    private var lifecycleShell: some View {
        @Bindable var router = container.tabs
        sheetShell
            .task {
                guard !isUITesting else { return }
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
                handleScenePhaseChange(newPhase)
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
                if isUITesting && ProcessInfo.processInfo.arguments.contains("--uitesting-settings") {
                    container.tabs.settingsPresented = true
                }
            }
            .onChange(of: reduceMotion) { _, enabled in
                if enabled { showLaunchTransition = false }
            }
            .onChange(of: reduceMotionInApp) { _, enabled in
                if enabled { showLaunchTransition = false }
            }
    }

    @ViewBuilder
    private var overlayShell: some View {
        lifecycleShell
            .overlay {
                if showLaunchTransition && !effectiveReduceMotion && !isUITesting {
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
                VStack(spacing: 8) {
                    if scenePhase == .active,
                       !appLockEnabled || isAppUnlocked,
                       let suggestion = container.clipboardWatcher.suggestion {
                        ClipboardImportPrompt(
                            suggestion: suggestion,
                            watcher: container.clipboardWatcher,
                            downloads: container.downloads
                        )
                        .transition(effectiveReduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                    }
                    DiagnosticNoticeBanner(
                        event: latestDiagnosticEvent,
                        dismissedEventID: $dismissedDiagnosticEventID,
                        isActive: scenePhase == .active,
                        appLockEnabled: appLockEnabled,
                        isAppUnlocked: isAppUnlocked,
                        reduceMotion: effectiveReduceMotion,
                        onViewDiagnosticLog: { showingDiagnosticLog = true }
                    )
                }
                .padding(.top, 8)
                .animation(effectiveReduceMotion ? nil : .snappy(duration: 0.24), value: container.clipboardWatcher.suggestion?.id)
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
                Text(verbatim: container.automationMessage ?? "")
            }
            #if DEBUG || STAGING
            .background(ShakeDetector { showingDebug = true })
            .sheet(isPresented: $showingDebug) { DebugMenuView(logger: container.logger) }
            #endif
    }

    @ViewBuilder
    private var rootTabView: some View {
        if isUITesting {
            @Bindable var router = container.tabs
            VStack(spacing: 0) {
                primaryNavigationControls
                    .padding(.horizontal, 8)
                    .padding(.vertical, 8)
                primaryTabRoot(for: router.selection)
            }
        } else if #available(iOS 18.0, *) {
            modernTabView
        } else {
            legacyTabView
        }
    }

    @available(iOS 18.0, *)
    private var modernTabView: some View {
        Group {
            if usesIPadSidebar {
                if #available(iOS 26.0, *), !isUITesting {
                    TabView(selection: navigationSelection) {
                        modernTabContent
                    }
                    .tabViewStyle(.sidebarAdaptable)
                    .minimizeTabBarOnScroll()
                } else {
                    TabView(selection: navigationSelection) {
                        modernTabContent
                    }
                    .tabViewStyle(.sidebarAdaptable)
                }
            } else if #available(iOS 26.0, *), !isUITesting {
                TabView(selection: navigationSelection) {
                    modernTabContent
                }
                .minimizeTabBarOnScroll()
                .overlay(alignment: .bottomTrailing) {
                    if container.downloads.activeCount > 0 {
                        DownloadProgressOverlay(manager: container.downloads, activities: container.signingTasks) {
                            container.tabs.downloadsPresented = true
                        }
                        .padding(.trailing, 18)
                        .padding(.bottom, 86)
                        .transition(.scale.combined(with: .opacity))
                    }
                }
            } else {
                TabView(selection: navigationSelection) {
                    modernTabContent
                }
                .overlay(alignment: .bottomTrailing) {
                    if container.downloads.activeCount > 0 {
                        DownloadProgressOverlay(manager: container.downloads, activities: container.signingTasks) {
                            container.tabs.downloadsPresented = true
                        }
                        .padding(.trailing, 18)
                        .padding(.bottom, 86)
                        .transition(.scale.combined(with: .opacity))
                    }
                }
            }
        }
    }

    private var navigationSelection: Binding<AppTab> {
        Binding(
            get: { container.tabs.selection },
            set: { tab in
                container.tabs.select(tab)
            }
        )
    }

    private var nativeNavigationTabs: [AppTab] { TabRouter.defaultVisible }

    @available(iOS 18.0, *)
    private var modernTabContent: some TabContent<AppTab> {
        ForEach(nativeNavigationTabs) { tab in
            let symbol = primaryTabSymbol(for: tab, selected: container.tabs.selection == tab)
            if tab == .search {
                Tab(tab.title, systemImage: symbol, value: tab, role: .search) {
                    primaryTabRoot(for: tab)
                }
            } else {
                Tab(tab.title, systemImage: symbol, value: tab) {
                    primaryTabRoot(for: tab)
                }
            }
        }
    }

    private var legacyTabView: some View {
        @Bindable var router = container.tabs
        return TabView(selection: $router.selection) {
            ForEach(TabRouter.defaultVisible) { tab in
                primaryTabRoot(for: tab)
                    .tabItem {
                        Label(tab.title, systemImage: primaryTabSymbol(for: tab, selected: router.selection == tab))
                    }
                    .tag(tab)
            }
        }
    }

    private func legacyBottomBar(router: TabRouter) -> some View {
        VStack(spacing: tabBarScrollState.isVisible ? 8 : 0) {
            if container.downloads.activeCount > 0 {
                DownloadProgressOverlay(manager: container.downloads, activities: container.signingTasks) {
                    router.downloadsPresented = true
                }
                .animation(effectiveReduceMotion ? nil : .snappy, value: container.downloads.activeCount)
            }
            if tabBarScrollState.isVisible {
                primaryNavigationControls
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
                .modifier(KagiTabRootLayoutModifier(tab: tab, container: container))
        }
        .background(AppTheme.canvasBackground.ignoresSafeArea())
        .modifier(AppScrollEdgeFade())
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
