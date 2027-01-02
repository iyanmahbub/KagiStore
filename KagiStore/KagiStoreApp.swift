//
//  KagiStoreApp.swift
//  KagiStore
//
//  Copyright © 2026 KagiStore. All rights reserved.
//
import SwiftUI
import KagiStoreKit

@main
struct KagiStoreApp: App {
    var body: some Scene {
        WindowGroup {
            #if KAGISTORE_BOOT_ONLY
                // Explicit compile-time diagnostic build only. This bypasses
                // AppEnvironment, RootTabView, navigation, search, and startup
                // tasks without changing normal app behavior or security paths.
                Text("Boot OK")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("launch-diagnostic.boot-ok")
            #else
                KagiStoreRuntimeRoot()
            #endif
        }
    }
}

/// The normal app composition root is a separate view so the boot-only
/// diagnostic build does not instantiate stores, services, or bootstrap work.
private struct KagiStoreRuntimeRoot: View {
    @Environment(\.scenePhase) private var scenePhase
    // The shared instance keeps Shortcuts and the UI on the same services.
    @StateObject private var environment = AppEnvironment.shared
    // Observing appearance re-renders the root when theme preferences change.
    @StateObject private var appearance = AppearanceStore.shared

    var body: some View {
        configuredTabs
            .onOpenURL { url in
                environment.handleDeepLink(url)
            }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active, environment.isReadyForAutomation else { return }
                Task { @MainActor in
                    _ = await environment.automationCoordinator.run(trigger: .profileExpiry)
                    _ = await environment.automationCoordinator.run(trigger: .foreground)
                    if environment.sourceStore.hasDueSources(
                        policy: environment.settingsStore.refreshPolicy)
                    {
                        _ = await environment.automationCoordinator.run(trigger: .sourceRefreshDue)
                    }
                    _ = await environment.automationCoordinator.run(trigger: .scheduled)
                    try? BackgroundRefresh.schedule()
                }
            }
            .task {
                // Register before the first frame: the system only hands a
                // scheduled task to a handler that exists at launch.
                BackgroundRefresh.register()
                try? BackgroundRefresh.schedule()
                await environment.bootstrap()
            }
    }

    /// Collapse the environment-injection modifier stack before adding
    /// scene lifecycle modifiers. This keeps the WindowGroup root's
    /// concrete SwiftUI metadata independent of the dependency list.
    private var configuredTabs: AnyView {
        AnyView(
            // The lock sits outside the stores' subtree: a locked app must not
            // build the screens behind it, and unlocking must not rebuild them.
            AppLockGate {
                RootTabView()
                    .environmentObject(environment)
                    .environmentObject(environment.sourceStore)
                    .environmentObject(environment.libraryStore)
                    .environmentObject(environment.downloadStore)
                    .environmentObject(environment.signingStore)
                    .environmentObject(environment.firstInstallationStore)
                    .environmentObject(environment.signerHandoffStore)
                    .environmentObject(environment.settingsStore)
                    .environmentObject(environment.pairingStore)
                    .environmentObject(environment.packageOptionsStore)
                    .environmentObject(appearance)
            }
            .preferredColorScheme(appearance.effectiveColorScheme)
        )
    }
}
