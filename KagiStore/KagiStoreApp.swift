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
    // The shared instance keeps Shortcuts and the UI on the same services.
    @StateObject private var environment = AppEnvironment.shared
    // Observing appearance re-renders the root when theme preferences change.
    @StateObject private var appearance = AppearanceStore.shared

    var body: some View {
        configuredTabs
            .onOpenURL { url in
                environment.handleDeepLink(url)
            }
            .task {
                await environment.bootstrap()
            }
    }

    /// Collapse the environment-injection modifier stack before adding
    /// scene lifecycle modifiers. This keeps the WindowGroup root's
    /// concrete SwiftUI metadata independent of the dependency list.
    private var configuredTabs: AnyView {
        AnyView(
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
                .preferredColorScheme(appearance.effectiveColorScheme)
        )
    }
}
