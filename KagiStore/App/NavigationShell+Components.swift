// Copyright (c) KagiStore. All rights reserved.

import LocalAuthentication
import SwiftUI

extension NavigationShell {
    var isUITesting: Bool {
        ProcessInfo.processInfo.arguments.contains("--uitesting")
    }

    func handleScenePhaseChange(_ newPhase: ScenePhase) {
        guard !isUITesting else { return }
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

    @MainActor
    func authenticateForUnlock() async {
        guard appLockEnabled, !isAppLockAuthenticating else { return }
        isAppLockAuthenticating = true
        defer { isAppLockAuthenticating = false }

        let context = LAContext()
        var evaluationError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &evaluationError) else {
            appLockMessage = evaluationError?.localizedDescription
                ?? "Set a device passcode before enabling App Lock."
            return
        }
        do {
            let didUnlock = try await context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: "Unlock KagiStore"
            )
            isAppUnlocked = didUnlock || !appLockEnabled
            appLockMessage = didUnlock ? nil : "Authentication was not completed."
        } catch {
            appLockMessage = error.localizedDescription
        }
    }

    @ViewBuilder
    var floatingTabBar: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: 12) {
                floatingTabBarContent
            }
        } else {
            floatingTabBarContent
        }
        #else
        floatingTabBarContent
        #endif
    }

    private var floatingTabBarContent: some View {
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
                                .minimumScaleFactor(0.72)
                        }
                        .foregroundStyle(container.tabs.selection == tab ? accentColor : Color.secondary)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background {
                            if container.tabs.selection == tab {
                                if #available(iOS 26.0, *) {
                                    Capsule()
                                        .fill(accentColor.opacity(0.14))
.crystalGlass(in: Capsule())
                                        .crystalGlassID("primary-selected-glass", in: tabSelection)
                                        .matchedGeometryEffect(id: "primary-selected-tab", in: tabSelection)
                                } else {
                                    Capsule()
                                        .fill(accentColor.opacity(0.14))
                                        .matchedGeometryEffect(id: "primary-selected-tab", in: tabSelection)
                                }
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tab.title)
                    .accessibilityIdentifier("primary-tab.\(tab.rawValue)")
                }
            }
            .padding(6)
            .animation(
                reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.82),
                value: container.tabs.selection
            )
            .background {
                if #available(iOS 26.0, *) {
                    Capsule().fill(.clear).crystalGlass(in: Capsule())
                } else {
                    Capsule().fill(.regularMaterial)
                }
            }
            .overlay { Capsule().strokeBorder(Color.primary.opacity(0.08)) }

            if floatingAction != .search {
                circleAction(floatingAction.symbol, label: floatingAction.title, size: 52, bounceToken: searchBounce) {
                    performFloatingAction()
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
    }

    func performFloatingAction() {
        let open: () -> Void = {
            switch floatingAction {
            case .search:
                searchBounce += 1
                container.tabs.openSearch()
            case .settings:
                container.tabs.settingsPresented = true
            case .studio:
                container.tabs.studioPresented = true
            }
        }
        if reduceMotion {
            open()
        } else {
            withAnimation(.spring(response: 0.36, dampingFraction: 0.72)) {
                open()
            }
        }
    }

    @ViewBuilder
    func circleAction(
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
                Circle().fill(.clear).crystalGlass(in: Circle())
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
    func destination(for tab: AppTab) -> some View {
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

extension View {
    @ViewBuilder
    func minimizeTabBarOnScroll() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.tabBarMinimizeBehavior(.onScrollDown)
        } else {
            self
        }
        #else
        self
        #endif
    }
}
