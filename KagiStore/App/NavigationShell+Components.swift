// Copyright (c) KagiStore. All rights reserved.

import Foundation
import LocalAuthentication
import SwiftUI
import UIKit

extension NavigationShell {
    var isUITesting: Bool {
        ProcessInfo.processInfo.arguments.contains("--uitesting")
    }

    var usesNativeSearchTab: Bool {
        if #available(iOS 26.0, *), !isUITesting { return true }
        return false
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
        if #available(iOS 26.0, *), !reduceTransparency, colorSchemeContrast != .increased {
            GlassEffectContainer(spacing: 8) { floatingTabBarContent }
                .fixedSize(horizontal: false, vertical: true)
        } else {
            floatingTabBarContent
                .fixedSize(horizontal: false, vertical: true)
        }
        #else
        floatingTabBarContent
            .fixedSize(horizontal: false, vertical: true)
        #endif
    }

    var primaryNavigationControls: some View {
        HStack(spacing: 8) {
            floatingTabBar
            Button {
                container.tabs.openSearch()
            } label: {
                Label("Search", systemImage: "magnifyingglass")
                    .font(.subheadline.weight(.semibold))
                    .labelStyle(.titleAndIcon)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(.primary)
                    .frame(height: 50)
                    .padding(.horizontal, 14)
                    .background {
                        Capsule().fill(.clear).crystalGlass(in: Capsule())
                    }
                    .overlay {
                        Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
                    }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("universal-search-button")
            .accessibilityHint("Opens app-wide search.")
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: 620)
        .frame(maxWidth: .infinity)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var visiblePrimaryTabs: [AppTab] {
        container.tabs.visibleTabs.filter { TabRouter.defaultVisible.contains($0) }
    }

    private var additionalVisibleTabs: [AppTab] {
        container.tabs.visibleTabs.filter {
            !TabRouter.defaultVisible.contains($0) && $0 != .search
        }
    }

    private var floatingTabBarContent: some View {
        HStack(spacing: 4) {
            ForEach(visiblePrimaryTabs) { tab in
                primaryTabButton(for: tab)
            }
            if !additionalVisibleTabs.isEmpty {
                Menu {
                    ForEach(additionalVisibleTabs) { tab in
                        Button {
                            container.tabs.select(tab)
                        } label: {
                            Label(tab.title, systemImage: tab.symbol)
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Color.secondary)
                        .frame(width: 44, height: 48)
                        .contentShape(Capsule())
                }
                .accessibilityLabel("More destinations")
                .accessibilityIdentifier("primary-tab.more")
            }
        }
        .padding(6)
        .frame(minWidth: 0, maxWidth: .infinity)
        .layoutPriority(1)
        .animation(
            effectiveReduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.82),
            value: container.tabs.selection
        )
        .background(floatingTabBarBackground)
        .padding(.top, 6)
    }

    private func primaryTabButton(for tab: AppTab) -> some View {
        let isSelected = container.tabs.selection == tab
        let foreground: Color = isSelected ? accentColor : .secondary
        let background = isSelected ? accentColor.opacity(0.14) : .clear
        return Button {
            container.tabs.select(tab)
        } label: {
            VStack(spacing: 3) {
                Image(systemName: tab.symbol)
                    .symbolVariant(isSelected ? .fill : .none)
                    .font(.system(size: 17, weight: .semibold))
                Text(tab.title)
                    .font(.caption.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(foreground)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(Capsule().fill(background))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("primary-tab.\(tab.rawValue)")
    }

    @ViewBuilder
    private var floatingTabBarBackground: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), !reduceTransparency, colorSchemeContrast != .increased {
            Capsule()
                .fill(.ultraThickMaterial)
                .overlay(Capsule().fill(Color(uiColor: .secondarySystemBackground).opacity(0.78)))
                .glassEffect(.regular.interactive(), in: Capsule())
        } else if reduceTransparency || colorSchemeContrast == .increased {
            Capsule().fill(Color(uiColor: .secondarySystemBackground))
        } else {
            Capsule()
                .fill(.ultraThickMaterial)
                .overlay(Capsule().fill(Color(uiColor: .secondarySystemBackground).opacity(0.78)))
        }
        #else
        if reduceTransparency {
            Capsule().fill(Color(uiColor: .secondarySystemBackground))
        } else {
            Capsule()
                .fill(.ultraThickMaterial)
                .overlay(Capsule().fill(Color(uiColor: .secondarySystemBackground).opacity(0.78)))
        }
        #endif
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
